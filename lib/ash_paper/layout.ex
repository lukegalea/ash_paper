defmodule AshPaper.Layout do
  @moduledoc """
  A document's structure: Typst source a host owns, reviewed as code and locked by hash.

      defmodule MyApp.Paper.Letter do
        use AshPaper.Layout, key: :letter, version: 1, path: Path.expand("letter.typ", __DIR__)
      end

  The lint runs at compile time. It is a backstop for code review, not a sandbox: the compile
  also runs with no filesystem beyond the kernel's own library and no system fonts. A layout may
  import the kernel's `paper.typ` and its opt-in files, `paper-exact.typ` (exact tables),
  `paper-sections.typ` (sections, headings and contents) and `paper-figures.typ` (a section's
  figures; see `AshPaper.Verify`), and nothing else. A layout never reads a file or an image
  itself: a figure prints through `paper-section-figure`, which takes its bytes by digest.
  """

  @enforce_keys [:key, :version, :source, :hash]
  defstruct @enforce_keys

  @type t :: %__MODULE__{}

  @forbidden [
    {~r/\beval\s*\(/, "eval"},
    {~r/\bread\s*\(/, "read"},
    {~r/\bdatetime\.today\b/, "datetime.today"},
    {~r/\bsys\./, "sys"},
    {~r/\bplugin\s*\(/, "plugin"},
    {~r/\b(json|yaml|toml|csv|xml|cbor|image)\s*\(/, "file access"},
    {~r/\binclude\s+"/, "include"}
  ]

  # The kernel's own Typst library: `paper.typ`, and the opt-in files beside it.
  @library ["paper.typ", "paper-exact.typ", "paper-sections.typ", "paper-figures.typ"]

  defmacro __using__(opts) do
    quote bind_quoted: [opts: opts] do
      path = Keyword.fetch!(opts, :path)
      @external_resource path
      @paper_layout AshPaper.Layout.compile!(
                      Keyword.fetch!(opts, :key),
                      Keyword.fetch!(opts, :version),
                      File.read!(path)
                    )

      @doc false
      def __paper_layout__, do: @paper_layout
    end
  end

  @doc false
  def compile!(key, version, source) do
    case lint(source) do
      [] ->
        %__MODULE__{
          key: key,
          version: version,
          source: source,
          hash: AshPaper.Canonical.sha256(source)
        }

      problems ->
        raise CompileError, description: "layout #{key}: #{Enum.join(problems, "; ")}"
    end
  end

  @spec lint(String.t()) :: [String.t()]
  def lint(source) do
    forbidden =
      for {pattern, name} <- @forbidden, Regex.match?(pattern, source), do: "forbids #{name}"

    bad_imports = for name <- imports(source), name not in @library, do: "imports #{name}"

    finish =
      if Regex.match?(~r/paper-finish\(\)/, source), do: [], else: ["never calls paper-finish()"]

    forbidden ++ bad_imports ++ finish
  end

  # The opt-in library files a layout imports, and those they import in turn. A render pins each,
  # so a layout that imports none renders under exactly the pins it always had.
  @doc false
  @spec opt_in_files(t()) :: [String.t()]
  def opt_in_files(%__MODULE__{source: source}), do: source |> opt_ins([]) |> Enum.sort()

  defp opt_ins(source, seen) do
    Enum.reduce(imports(source), seen, fn file, seen ->
      if file in @library and file != "paper.typ" and file not in seen,
        do: opt_ins(library_source(file), [file | seen]),
        else: seen
    end)
  end

  defp library_source(file),
    do: File.read!(Application.app_dir(:ash_paper, Path.join("priv/typst", file)))

  defp imports(source),
    do: Regex.scan(~r/#?\bimport\s+"([^"]+)"/, source, capture: :all_but_first) |> List.flatten()

  @spec of(module() | t()) :: t()
  def of(%__MODULE__{} = layout), do: layout
  def of(module) when is_atom(module), do: module.__paper_layout__()
end
