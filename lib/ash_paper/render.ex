defmodule AshPaper.Render do
  @moduledoc """
  `render(layout, theme, payload, clauses ; engine, fonts) -> bytes`.

  Pure given its pins. Limits are required, and any compiler warning is a failure: Typst warns
  rather than errors on a missing font, which would change a document silently.

  A second compile collects where every labelled block landed. It must produce identical page
  content, and the issued bytes carry no trace of it.

  ## Figures

  A payload whose sections carry figures (`AshPaper.Payload`) renders only with their bytes,
  `figures: %{digest => png_bytes}`, and a `max_figure_pixels:` limit, which is then required.
  Each figure's bytes are refused, before Typst sees them, when:

    * their SHA-256 is not the digest they are given under (`{:figure_digest_mismatch, digest}`);
    * no figure declares them (`{:undeclared_figure, digest}`), so bytes that print nothing
      never change a document;
    * they are not a PNG Typst prints exactly (`{:unsupported_figure, digest, message}`): only
      8-bit RGB or RGBA PNG, not interlaced. An SVG is told to rasterise first;
    * their header declares more than `max_figure_pixels` pixels
      (`{:figure_too_large, digest, pixels, max}`), with nothing decoded;
    * they are malformed, or their pixel data inflates past the size their header declares
      (`{:invalid_figure, digest, reason}`).

  A declared figure without bytes is `{:missing_figure, key}`. The digests are in the payload,
  so the `document_id` already covers them; a document without figures renders, and is
  identified, exactly as before figures existed.
  """

  alias AshPaper.{Canonical, Fonts, Layout, Payload, Raster, Theme}
  alias AshPaper.Pdf.{Reader, Text}
  alias AshTypst.{Context, Isolated}

  defmodule Rendered do
    @moduledoc "A finished render: the bytes, where each block landed, and what produced it."
    @enforce_keys [
      :bytes,
      :digest,
      :page_count,
      :marks,
      :pins,
      :layout_hash,
      :theme_hash,
      :document_id
    ]
    defstruct @enforce_keys

    @typedoc """
    `bytes` are the issued PDF and `digest` their SHA-256. `marks` are where each labelled
    block landed (what `AshPaper.Verify` reads). `pins` are what the render is only
    reproducible within (`AshPaper.Render.pins/1`).
    """
    @type t :: %__MODULE__{
            bytes: binary(),
            digest: String.t(),
            page_count: pos_integer(),
            marks: [map()],
            pins: map(),
            layout_hash: String.t(),
            theme_hash: String.t(),
            document_id: String.t()
          }
  end

  @marks_file "paper-marks.json"

  @spec render(module() | Layout.t(), Theme.t(), Payload.t(), [map()], keyword()) ::
          {:ok, Rendered.t()} | {:error, term()}
  def render(layout, %Theme{} = theme, %Payload{} = payload, clauses, opts) do
    with {:ok, limits} <- limits(opts),
         {:ok, figures} <- figures(payload, opts) do
      layout = Layout.of(layout)
      fonts = Keyword.get(opts, :fonts, Fonts.dir())
      pins = Map.merge(pins(fonts), opt_in_pins(layout))
      document = Canonical.encode(Payload.document(payload, clauses))
      theme_json = Canonical.encode(Theme.tokens(theme))

      document_id =
        binary_part(
          Canonical.hash(%{
            layout: layout.hash,
            theme: Theme.hash(theme),
            document: Canonical.sha256(document),
            pins: pins
          }),
          0,
          32
        )

      job = %{
        layout: layout,
        theme_json: theme_json,
        document: document,
        document_id: document_id,
        figures: figures,
        limits: limits
      }

      context = [
        root: Application.app_dir(:ash_paper, "priv/typst"),
        font_paths: [fonts],
        ignore_system_fonts: true
      ]

      with {:ok, {bytes, page_count, marks}} <- bounded(job, context, opts) do
        {:ok,
         %Rendered{
           bytes: bytes,
           digest: Canonical.sha256(bytes),
           page_count: page_count,
           marks: marks,
           pins: pins,
           layout_hash: layout.hash,
           theme_hash: Theme.hash(theme),
           document_id: document_id
         }}
      end
    end
  end

  @doc """
  What a render is only reproducible within. A render under a layout that imports an opt-in
  library file (`paper-exact.typ`, say) also pins that file, as `"paper_lib:<file>"`.
  """
  @spec pins(String.t()) :: map()
  def pins(fonts \\ Fonts.dir()) do
    %{
      "typst" => AshTypst.NIF.typst_version(),
      "ash_typst" => to_string(Application.spec(:ash_typst, :vsn)),
      "fonts" => Fonts.pin(fonts),
      "paper_lib" =>
        Canonical.sha256(File.read!(Application.app_dir(:ash_paper, "priv/typst/paper.typ")))
    }
  end

  # Each opt-in library file the layout imports, pinned beside paper.typ.
  defp opt_in_pins(layout) do
    for file <- Layout.opt_in_files(layout), into: %{} do
      source = File.read!(Application.app_dir(:ash_paper, Path.join("priv/typst", file)))
      {"paper_lib:" <> file, Canonical.sha256(source)}
    end
  end

  defp limits(opts) do
    case {Keyword.get(opts, :max_pages), Keyword.get(opts, :timeout_ms)} do
      {pages, timeout}
      when is_integer(pages) and pages > 0 and is_integer(timeout) and timeout > 0 ->
        {:ok, %{max_pages: pages, timeout_ms: timeout}}

      _missing ->
        {:error, :limits_required}
    end
  end

  defp figures(payload, opts) do
    declared =
      for section <- payload.sections || [],
          figure <- section["figures"] || [],
          do: {section["key"] <> "/" <> figure["key"], figure["digest"]}

    case Keyword.get(opts, :figures, %{}) do
      supplied when declared == [] and supplied == %{} -> {:ok, %{}}
      supplied when is_map(supplied) -> checked_figures(declared, supplied, opts)
      _other -> {:error, {:invalid_figures, :not_a_map}}
    end
  end

  defp checked_figures(declared, supplied, opts) do
    digests = MapSet.new(declared, &elem(&1, 1))
    bytes = Enum.sort(supplied)

    with {:ok, max} <- figure_limit(opts),
         :ok <- each(bytes, &digest_matches/1),
         :ok <- each(bytes, &declared?(&1, digests)),
         :ok <- each(declared, &supplied?(&1, supplied)),
         :ok <- each(bytes, &figure_bytes(&1, max)) do
      {:ok, supplied}
    end
  end

  defp figure_limit(opts) do
    case Keyword.get(opts, :max_figure_pixels) do
      max when is_integer(max) and max > 0 -> {:ok, max}
      _missing -> {:error, {:limit_required, :max_figure_pixels}}
    end
  end

  defp each(items, check), do: Enum.find_value(items, :ok, &with(:ok <- check.(&1), do: nil))

  defp digest_matches({digest, bytes}) when is_binary(digest) and is_binary(bytes) do
    if Canonical.sha256(bytes) == digest,
      do: :ok,
      else: {:error, {:figure_digest_mismatch, digest}}
  end

  defp digest_matches({digest, _bytes}), do: {:error, {:figure_digest_mismatch, digest}}

  defp declared?({digest, _bytes}, digests) do
    if MapSet.member?(digests, digest), do: :ok, else: {:error, {:undeclared_figure, digest}}
  end

  defp supplied?({key, digest}, supplied) do
    if Map.has_key?(supplied, digest), do: :ok, else: {:error, {:missing_figure, key}}
  end

  defp figure_bytes({digest, bytes}, max) do
    case Raster.check(bytes, max) do
      :ok -> :ok
      {:error, {:unsupported, message}} -> {:error, {:unsupported_figure, digest, message}}
      {:error, {:too_large, pixels, max}} -> {:error, {:figure_too_large, digest, pixels, max}}
      {:error, {:invalid, reason}} -> {:error, {:invalid_figure, digest, reason}}
    end
  end

  # The render runs unlinked, so a crash inside it is `{:engine_crashed, reason}` and the
  # caller lives on. Linked, any exception other than `Isolated.Error` (or a NIF error with
  # `isolate?: false`) killed the caller before `Task.yield/2` returned.
  defp bounded(job, context, opts) do
    isolate? = Keyword.get(opts, :isolate?, true)

    task =
      Task.Supervisor.async_nolink(AshPaper.RenderSupervisor, fn ->
        run(job, context, isolate?)
      end)

    watch(self(), task.pid)

    case Task.yield(task, job.limits.timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      {:exit, reason} -> {:error, {:engine_crashed, reason}}
      nil -> {:error, :timeout}
    end
  end

  # Unlinked, the render would outlive a caller that dies first. This kills it then, as the
  # link did.
  defp watch(caller, task) do
    spawn(fn ->
      caller_ref = Process.monitor(caller)
      task_ref = Process.monitor(task)

      receive do
        {:DOWN, ^caller_ref, :process, _pid, _reason} -> Process.exit(task, :kill)
        {:DOWN, ^task_ref, :process, _pid, _reason} -> :ok
      end
    end)
  end

  defp run(job, context, true) do
    Isolated.with_context(context, &compile_both(&1, job))
  rescue
    error in Isolated.Error -> {:error, {:engine_crashed, error.reason}}
  end

  defp run(job, context, false) do
    {:ok, ctx} = Context.new(context)
    compile_both(ctx, job)
  end

  defp compile_both(ctx, job) do
    with :ok <- each(job.figures, &set_figure(ctx, &1)),
         :ok <- Context.set_virtual_file(ctx, "payload.json", job.document),
         :ok <- Context.set_virtual_file(ctx, "theme.json", job.theme_json),
         :ok <- Context.set_markup(ctx, job.layout.source),
         {:ok, issued, pages} <- pass(ctx, "0", job),
         {:ok, marked, _pages} <- pass(ctx, "1", job),
         :ok <- same_pages(issued, marked),
         {:ok, marks} <- marks(marked) do
      {:ok, {issued, pages, marks}}
    end
  end

  # A figure's bytes, where the kernel's paper-section-figure reads them by digest.
  defp set_figure(ctx, {digest, bytes}),
    do: Context.set_virtual_file_binary(ctx, "figure-" <> digest, bytes)

  defp pass(ctx, marks, job) do
    with :ok <- Context.set_inputs(ctx, %{"paper_marks" => marks}),
         {:ok, %{warnings: [], page_count: pages}} <- Context.compile(ctx),
         :ok <- within(pages, job.limits.max_pages),
         {:ok, bytes} <- Context.export_pdf(ctx, document_id: job.document_id) do
      {:ok, bytes, pages}
    else
      {:ok, %{warnings: warnings}} -> {:error, {:warnings, warnings}}
      {:error, _} = error -> error
      other -> {:error, {:compile_failed, other}}
    end
  end

  defp within(pages, max) when pages <= max, do: :ok
  defp within(pages, max), do: {:error, {:too_many_pages, pages, max}}

  defp same_pages(issued, marked) do
    with {:ok, a} <- Text.page_streams(issued),
         {:ok, b} <- Text.page_streams(marked) do
      if a == b, do: :ok, else: {:error, :marks_changed_the_layout}
    end
  end

  defp marks(bytes) do
    with {:ok, doc} <- Reader.read(bytes),
         root = Reader.resolve(doc, doc.trailer["Root"]),
         %{} = names <- Reader.resolve(doc, root["Names"]),
         %{"Names" => [{:string, @marks_file}, spec]} <-
           Reader.resolve(doc, names["EmbeddedFiles"]),
         %{"EF" => ef} <- Reader.resolve(doc, spec),
         %{"F" => file} <- Reader.resolve(doc, ef),
         {:ok, json} <- Reader.stream_data(doc, file) do
      {:ok, Jason.decode!(json)}
    else
      _other -> {:error, :marks_unavailable}
    end
  end
end
