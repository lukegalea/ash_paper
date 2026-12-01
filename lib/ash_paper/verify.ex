defmodule AshPaper.Verify do
  @moduledoc """
  Reads the issued bytes back and compares them to the payload, per labelled block.

  A text search alone proves presence, not position: swapped dates would pass it. Page
  furniture is outside the body region and is not compared. The outcome has three values on
  purpose: a check that could not run is `:unmeasured`, never a pass.

  What each block's check proves:

  - a **field** block contains the field's value;
  - a **clause** block's text equals the clause's text;
  - a **row** of a table rendered by `paper-table` contains its cells' values in column order.
    Text inserted between or around them still passes;
  - a **cell** of a table rendered by `paper-exact-table` (`paper-exact.typ`) equals its payload
    value: the runs inside the cell's own horizontal extent, from its row's start mark down to the
    next row (or the table's end), compared with the value's text. A value of runs compares as
    its runs' text joined. Such a table is read cell by cell, never by the row rule. Its rows do
    not split across pages; a cell whose last line is not where its end mark is (a row taller
    than a page overflows it) or whose marks are on different pages is `:unmeasured`, as is a
    value of runs in a table read by the row rule (only `paper-exact-table` renders runs).
    The page must show the cell as the payload holds it: a run that ends past the cell's right
    edge (the next cell's start, or for the last column the text area's edge) runs into its
    neighbour or off the paper (`{:overflow, :cell, key}`), each row must be printed below the
    row before it and each cell right of the cell before it (`{:mismatch, :order, key}`, naming
    the row or cell out of place), and a cell printed twice fails (`{:mismatch, :cell, key}`).

  A payload with sections (`paper-sections.typ`) is also read section by section, each
  section's blocks keyed under its own key (`"field:chapters/0/summary"`,
  `"cell:chapters/0/steps/1/action"`):

  - a section whose **heading** the document does not print fails (`{:mismatch, :section, key}`),
    and its blocks are not read;
  - a **heading** block's text equals the section's heading; a heading whose marks are on two
    pages is `:unmeasured`, since the page it is on is then not known;
  - the section's **fields** and **tables** are read by the rules above; a heading or field with
    a run that ends past the text area's edge (a word no line can break) fails
    (`{:overflow, :heading | :field, key}`), and so does a heading, field or contents entry
    printed twice;
  - when the document prints a contents list (`paper-outline()`), each printed section's
    **contents** entry reads exactly its heading, then the number of the page its heading's
    mark is on. The entry's text is what lies left of its `"page"` mark, and the number what
    lies from it on, so the two cannot run together. A printed section without an entry fails;
    an entry without a `"page"` mark, or whose marks are on two pages, is `:unmeasured`;
  - the PDF's **bookmarks**, depth first, equal the sections' headings in payload order, one for
    one (`{:mismatch, :bookmark, key}`, or `"outline/<n>"` for a bookmark past the last
    section). An outline the reader cannot decode is `:unmeasured`.

  A section's **figures** (`paper-figures.typ`) are compared by their pixels, never their file
  bytes, since Typst re-encodes a PNG when it writes the PDF. Each declared figure
  (`"figure:chapters/0/screen"`) must have its marks, once (a figure the document does not print,
  or prints twice, fails), exactly one image must be drawn between them (none, or an extra one,
  fails), and that image's
  decoded pixels, its samples and soft mask as RGBA, must hash to the figure's `raster`
  (`AshPaper.Raster.hash/1`), or it fails. An image the reader cannot decode, or one past the
  `max_figure_pixels:` bound, is `:unmeasured`; a payload with figures read back without that
  bound is `:unmeasured` too (`{:unmeasured, :max_figure_pixels, :not_given}`). Every image a
  document with sections draws must lie between some figure's marks; one that does not fails as
  `{:mismatch, :image, n}`, `n` its place among the images drawn.

  What a document without these opt-in blocks prints is read as it always was: its fields,
  clauses and `paper-table` rows are not checked for overflow, order or repeats.

  Every comparison is on squashed text (`squash/1`): spacing is not compared, words and their
  order are.
  """

  alias AshPaper.{Payload, Theme}
  alias AshPaper.Pdf.{Image, Text}

  @type outcome :: %{
          status: :passed | :failed | :unmeasured,
          problems: [term()],
          checked: non_neg_integer()
        }

  @typedoc """
  One document's labelled blocks, as read back from its bytes.

  Each block is under the id `"<kind>:<key>"` (`"field:vendor"`, `"clause:intro"`,
  `"row:lines/0"`, for a `paper-exact-table`, `"cell:steps/0/action"`, and for sections,
  `"heading:chapters/0"`, `"contents:chapters/0"` and `"figure:chapters/0/screen"`, whose
  text is what text lies between its marks, normally none) and holds the page
  its start mark is on and its text: the runs inside the body region from its start mark to its
  end mark (a table row: to the next row or the table's end; a cell: within the cell's
  horizontal extent, as `read_back/5` reads it), a line at a time, lines joined by one space.
  `text` is nil when the block's end cannot be located, or a cell's last line is not at its end
  mark.
  `order` lists the ids as the document reads. `furniture` is the text outside the body region
  (the page footer), read the same way. Compare two readings with `squash/1`, which is how
  `read_back/5` compares.
  """
  @type blocks :: %{
          pages: non_neg_integer(),
          order: [String.t()],
          blocks: %{
            String.t() => %{
              kind: String.t(),
              key: String.t(),
              page: pos_integer(),
              text: String.t() | nil
            }
          },
          furniture: String.t()
        }

  @kinds ["field", "clause", "row", "cell", "heading", "contents", "figure"]

  @doc """
  Reads `bytes` back against what rendered them. `opts`: `max_figure_pixels:`, the bound on the
  pixels decoded for each figure, which a payload with figures needs.
  """
  @spec read_back(binary(), [map()], Payload.t(), [map()], Theme.t(), keyword()) :: outcome()
  def read_back(bytes, marks, %Payload{} = payload, clauses, %Theme{} = theme, opts \\ []) do
    case Text.scan(bytes) do
      {:ok, scanned} ->
        {body, _furniture} = split_body(scanned.runs, scanned.heights, theme)
        found = located(body, marks, text_right(scanned.widths, theme))

        read = %{
          texts: Map.new(found, &{{&1.kind, &1.key}, &1.text}),
          over: for(b <- found, b.over?, into: MapSet.new(), do: {b.kind, b.key}),
          starts: marks |> Enum.filter(&(&1["value"]["edge"] == "start")) |> starts(),
          marks: Enum.with_index(marks),
          bytes: bytes,
          drawn: Map.put(scanned, :max_pixels, Keyword.get(opts, :max_figure_pixels))
        }

        compare(read, payload, clauses)

      {:error, reason} ->
        %{status: :unmeasured, problems: [{:unreadable, reason}], checked: 0}
    end
  end

  @doc """
  The text of each labelled block of `bytes`, located by `marks` inside `theme`'s body
  region: exactly what `read_back/5` compares against the payload, kept as text so that two
  renders can be compared block by block. A block whose key repeats is read at its first
  start mark (`read_back/5` fails a repeated cell, heading, contents entry or figure). `{:error, reason}` when the bytes cannot be read.
  """
  @spec blocks(binary(), [map()], Theme.t()) :: {:ok, blocks()} | {:error, term()}
  def blocks(bytes, marks, %Theme{} = theme) do
    case Text.scan(bytes) do
      {:ok, %{runs: runs, heights: heights, widths: widths}} ->
        {body, furniture} = split_body(runs, heights, theme)

        found =
          body
          |> located(marks, text_right(widths, theme))
          |> Enum.map(&{"#{&1.kind}:#{&1.key}", Map.take(&1, [:kind, :key, :page, :text])})

        {:ok,
         %{
           pages: map_size(heights),
           order: Enum.map(found, &elem(&1, 0)),
           blocks: Map.new(found),
           furniture: lines(furniture)
         }}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Text with every space removed, so two readings of one block compare equal."
  @spec squash(String.t()) :: String.t()
  def squash(text), do: String.replace(text, ~r/[\s\x{A0}]+/u, "")

  # Where each page's text area ends on the right: no line of the body is set past it.
  defp text_right(widths, theme),
    do: Map.new(widths, fn {page, w} -> {page, w - theme.margin_x} end)

  defp starts(marks), do: Enum.frequencies_by(marks, &{&1["value"]["kind"], &1["value"]["key"]})

  defp split_body(runs, heights, theme) do
    Enum.split_with(
      runs,
      &(&1.top >= theme.margin_y - 1 and &1.top <= heights[&1.page] - theme.margin_y + 1)
    )
  end

  # Every block that has a start mark, at its first start mark, in document order. `over?`: a run
  # of it ends past where it may be set (its cell's right edge, or the text area's), so the page
  # does not show it whole.
  defp located(body, marks, right) do
    indexed = Enum.with_index(marks)

    indexed
    |> Enum.filter(fn {m, _i} ->
      m["value"]["edge"] == "start" and m["value"]["kind"] in @kinds
    end)
    |> Enum.uniq_by(fn {m, _i} -> {m["value"]["kind"], m["value"]["key"]} end)
    |> Enum.map(fn {m, _i} = start ->
      {text, over?} =
        case block_text(start, body, indexed, right) do
          nil -> {nil, false}
          {_text, _over?} = read -> read
        end

      %{
        kind: m["value"]["kind"],
        key: m["value"]["key"],
        page: m["page"],
        text: text,
        over?: over?
      }
    end)
  end

  # A table row runs to the next mark that is not a cell's; a cell is read within its own
  # extent; a field or clause runs to its own end mark.
  defp block_text({%{"value" => %{"kind" => "row"}}, index} = start, body, indexed, _right) do
    case beyond_cells(indexed, index) do
      nil -> nil
      next -> {collect(body, position(start), position(next), -1), false}
    end
  end

  defp block_text(
         {%{"value" => %{"kind" => "cell", "key" => key}}, _index} = start,
         body,
         indexed,
         right
       ) do
    with {_mark, stop_index} = stop <- find(indexed, "cell", key, "end"),
         true <- page(start) == page(stop),
         {_next, _i} = next <- beyond_cells(indexed, stop_index) do
      edge = right_edge(indexed, stop_index, key)
      cell(body, start, stop, if(edge == :open, do: right[page(start)], else: edge), next)
    else
      _no_end_or_split -> nil
    end
  end

  defp block_text(
         {%{"value" => %{"kind" => "heading", "key" => key}}, _index} = start,
         body,
         indexed,
         right
       ) do
    case find(indexed, "heading", key, "end") do
      {_mark, _i} = stop ->
        if page(start) == page(stop),
          do: read(between(body, position(start), position(stop), 0.5), right)

      nil ->
        nil
    end
  end

  # A contents entry: its text, then its page number, told apart by the "page" mark's x.
  defp block_text(
         {%{"value" => %{"kind" => "contents", "key" => key}}, _index} = start,
         body,
         indexed,
         _right
       ) do
    with {_mark, _i} = stop <- find(indexed, "contents", key, "end"),
         {number, _j} <- find(indexed, "contents", key, "page"),
         true <- page(start) == page(stop) do
      {text, page} =
        body
        |> between(position(start), position(stop), 0.5)
        |> Enum.split_with(&(&1.x < number["x"] - 1))

      {String.trim(lines(text) <> " " <> lines(page)), false}
    else
      _no_end_or_page -> nil
    end
  end

  defp block_text(
         {%{"value" => %{"kind" => kind, "key" => key}}, _index} = start,
         body,
         indexed,
         right
       ) do
    case find(indexed, kind, key, "end") do
      nil -> nil
      stop -> read(between(body, position(start), position(stop), 0.5), right)
    end
  end

  # A block's text, and whether a run of it ends past its page's text area.
  defp read(runs, right), do: {lines(runs), Enum.any?(runs, &past?(&1, right[&1.page]))}

  defp past?(run, edge), do: run.right > edge + 0.5

  # The first mark after `index` that is not a cell's: the next row's start, or the table's end.
  defp beyond_cells(indexed, index),
    do: Enum.find(indexed, fn {m, i} -> i > index and m["value"]["kind"] != "cell" end)

  # A cell ends where the next cell of its row starts; the last cell of a row ends at the text
  # area's edge.
  defp right_edge(indexed, stop_index, key) do
    case Enum.find(indexed, fn {_m, i} -> i == stop_index + 1 end) do
      {%{"value" => %{"kind" => "cell", "edge" => "start", "key" => next}} = m, _i} ->
        if row_of(next) == row_of(key), do: m["x"], else: :open

      _other ->
        :open
    end
  end

  defp row_of(cell_key), do: cell_key |> String.split("/") |> Enum.drop(-1)

  # A cell's runs: on its start mark's page, from its row's top down to the next row (or, when
  # that is on a later page, the rest of the page), and starting inside its horizontal extent.
  # Its last line must be the line its end mark is on; when it is not (the cell overflowed the
  # body region), the cell's text is unknown. A run that ends past the cell's right edge runs
  # into the next cell or off the text area: the page does not show it whole.
  defp cell(runs, {start, _i}, {stop, _s}, right, {next, _j}) do
    {page, top, left, last_line} = {start["page"], start["y"], start["x"], stop["y"]}
    bottom = if next["page"] == page, do: next["y"] - 1, else: :open

    found =
      runs
      |> Enum.filter(fn run ->
        run.page == page and run.top >= top - 3 and below?(run.top, bottom) and
          run.x >= left - 1 and run.x < right - 1
      end)
      |> Enum.sort_by(&{&1.top, &1.x})

    case List.last(found) do
      %{top: last} when abs(last - last_line) <= 0.5 ->
        {lines(found), Enum.any?(found, &past?(&1, right))}

      _missing_end ->
        nil
    end
  end

  defp below?(_top, :open), do: true
  defp below?(top, bottom), do: top <= bottom

  defp page({mark, _index}), do: mark["page"]

  defp compare(read, payload, clauses) do
    results =
      Enum.map(payload.field_order, &field("", &1, payload, read.texts)) ++
        Enum.map(clauses, &clause(&1, read.texts)) ++
        Enum.flat_map(payload.table_order, &table("", &1, payload, read)) ++
        sections(payload.sections, read)

    summarise(results)
  end

  defp sections(nil, _read), do: []

  defp sections(sections, read) do
    contents? = Enum.any?(read.marks, fn {m, _i} -> m["value"]["kind"] == "contents" end)

    Enum.flat_map(sections, &section(&1, read, contents?)) ++
      bookmarks(sections, read.bytes) ++ figures(sections, read) ++ undeclared_images(read)
  end

  # Every declared figure, whether or not its section printed.
  defp figures(sections, read) do
    case for(
           s <- sections,
           f <- s["figures"] || [],
           do: {s["key"] <> "/" <> f["key"], f["raster"]}
         ) do
      [] ->
        []

      _declared when not is_integer(read.drawn.max_pixels) ->
        [{:unmeasured, :max_figure_pixels, :not_given}]

      declared ->
        Enum.map(declared, &figure(&1, read))
    end
  end

  # Printed once, its marks, exactly one image drawn between them, and that image's pixels.
  defp figure({key, raster}, read) do
    printed = Map.get(read.starts, {"figure", key}, 0)

    case {find(read.marks, "figure", key, "start"), find(read.marks, "figure", key, "end")} do
      {nil, _stop} ->
        {:mismatch, :figure, key}

      {_start, _stop} when printed > 1 ->
        {:mismatch, :figure, key}

      {_start, nil} ->
        {:unmeasured, "figure", key}

      {start, stop} ->
        case Enum.filter(read.drawn.images, &inside?(&1, position(start), position(stop))) do
          [image] -> pixels(key, raster, image, read.drawn)
          _none_or_more -> {:mismatch, :figure, key}
        end
    end
  end

  # Every image a document with sections draws is a figure's: one drawn outside every figure's
  # marks fails, named by its place among the images drawn.
  defp undeclared_images(read) do
    spans =
      for {%{"value" => %{"kind" => "figure", "edge" => "start", "key" => key}}, i} = start <-
            read.marks,
          {_mark, _j} = stop <- [Enum.find(read.marks, &end_after?(&1, key, i))],
          do: {position(start), position(stop)}

    for {image, n} <- Enum.with_index(read.drawn.images),
        not Enum.any?(spans, fn {first, last} -> inside?(image, first, last) end),
        do: {:mismatch, :image, Integer.to_string(n)}
  end

  defp end_after?({m, j}, key, i),
    do: j > i and m["value"] == %{"kind" => "figure", "key" => key, "edge" => "end"}

  defp pixels(key, raster, image, drawn) do
    case Image.raster_hash(drawn.doc, image.ref, drawn.max_pixels) do
      {:ok, ^raster} -> :ok
      {:ok, _other} -> {:mismatch, :figure, key}
      {:error, _reason} -> {:unmeasured, "figure", key}
    end
  end

  defp inside?(image, {first_page, first_y}, {last_page, last_y}) do
    after_start =
      image.page > first_page or (image.page == first_page and image.top >= first_y - 1)

    before_end =
      image.page < last_page or (image.page == last_page and image.bottom <= last_y + 1)

    after_start and before_end
  end

  defp section(%{"key" => key, "heading" => heading} = s, read, contents?) do
    case find(read.marks, "heading", key, "start") do
      nil ->
        [{:mismatch, :section, key}]

      {mark, _i} ->
        view = %{
          fields: s["fields"],
          field_order: s["field_order"],
          tables: s["tables"],
          table_order: s["table_order"],
          columns: s["columns"]
        }

        prefix = key <> "/"

        [heading(key, heading, read.texts) | shown("heading", key, read)] ++
          Enum.flat_map(
            view.field_order,
            &[field(prefix, &1, view, read.texts) | shown("field", prefix <> &1, read)]
          ) ++
          Enum.flat_map(view.table_order, &table(prefix, &1, view, read)) ++
          if(contents?,
            do: [contents(key, heading, mark["page"], read.texts) | once("contents", key, read)],
            else: []
          )
    end
  end

  # A block the page shows whole, printed once.
  defp shown(kind, key, read), do: overflow(kind, key, read) ++ once(kind, key, read)

  defp overflow(kind, key, read) do
    if MapSet.member?(read.over, {kind, key}),
      do: [{:overflow, String.to_existing_atom(kind), key}],
      else: []
  end

  defp once(kind, key, read) do
    if Map.get(read.starts, {kind, key}, 0) > 1,
      do: [{:mismatch, String.to_existing_atom(kind), key}],
      else: []
  end

  defp heading(key, expected, texts) do
    with {:ok, text} <- block("heading", key, texts) do
      if text == squash(expected), do: :ok, else: {:mismatch, :heading, key}
    end
  end

  # An entry reads its heading's text, then the page that heading is on.
  defp contents(key, heading, page, texts) do
    case Map.fetch(texts, {"contents", key}) do
      :error -> {:mismatch, :contents, key}
      {:ok, nil} -> {:unmeasured, "contents", key}
      {:ok, text} -> if entry?(text, heading, page), do: :ok, else: {:mismatch, :contents, key}
    end
  end

  defp entry?(text, heading, page) do
    number = " #{page}"
    size = byte_size(text) - byte_size(number)

    size >= 0 and binary_part(text, size, byte_size(number)) == number and
      squash(binary_part(text, 0, size)) == squash(heading)
  end

  defp bookmarks(sections, bytes) do
    case Text.outline(bytes) do
      {:ok, titles} ->
        expected = Enum.map(sections, &{&1["key"], &1["heading"]})

        for i <- 0..(max(length(expected), length(titles)) - 1)//1 do
          {key, heading} = Enum.at(expected, i, {"outline/#{i}", nil})
          title = Enum.at(titles, i)

          if heading && title && squash(title) == squash(heading),
            do: :ok,
            else: {:mismatch, :bookmark, key}
        end

      {:error, _reason} ->
        [{:unmeasured, "bookmark", "outline"}]
    end
  end

  defp summarise([]), do: %{status: :unmeasured, problems: [:nothing_to_check], checked: 0}

  defp summarise(results) do
    problems = Enum.reject(results, &(&1 == :ok))

    status =
      cond do
        Enum.any?(problems, &match?({:unmeasured, _, _}, &1)) -> :unmeasured
        problems != [] -> :failed
        true -> :passed
      end

    %{status: status, problems: problems, checked: length(results)}
  end

  defp field(prefix, key, payload, texts) do
    with {:ok, text} <- block("field", prefix <> key, texts) do
      if String.contains?(text, squash(payload.fields[key])),
        do: :ok,
        else: {:mismatch, :field, prefix <> key}
    end
  end

  defp clause(%{key: key, text: expected}, texts) do
    with {:ok, text} <- block("clause", key, texts) do
      if text == squash(expected), do: :ok, else: {:mismatch, :clause, key}
    end
  end

  # A table's blocks are keyed by its name, under its section's key when it is in one.
  defp table(prefix, name, payload, read) do
    rows = payload.tables[name]
    columns = payload.columns[name]
    keyed = prefix <> name

    found =
      Enum.count(read.marks, fn {m, _i} ->
        m["value"]["kind"] == "row" and String.starts_with?(m["value"]["key"], keyed <> "/")
      end)

    cond do
      found != length(rows) ->
        [{:unmeasured, :table, keyed}]

      exact?(keyed, read.marks) ->
        cells =
          for {values, i} <- Enum.with_index(rows), column <- columns do
            key = "#{keyed}/#{i}/#{column}"
            [exact_cell(key, values[column], read.texts) | shown("cell", key, read)]
          end

        List.flatten(cells) ++ order(keyed, length(rows), columns, read.marks)

      Enum.any?(rows, fn values -> Enum.any?(columns, &is_list(values[&1])) end) ->
        [{:unmeasured, :table, keyed}]

      true ->
        rows |> Enum.with_index() |> Enum.map(&row(&1, keyed, columns, read.texts))
    end
  end

  # An exact table prints its rows down the page, and each row's cells left to right, in the
  # payload's order. A row (or cell) placed before the one it follows is out of order.
  defp order(keyed, count, columns, marks) do
    rows =
      for i <- 1..(count - 1)//1,
          not later?(
            start_at(marks, "row", "#{keyed}/#{i - 1}"),
            start_at(marks, "row", "#{keyed}/#{i}"),
            :y
          ),
          do: {:mismatch, :order, "#{keyed}/#{i}"}

    cells =
      for i <- 0..(count - 1)//1,
          [previous, column] <- Enum.chunk_every(columns, 2, 1, :discard),
          not later?(
            start_at(marks, "cell", "#{keyed}/#{i}/#{previous}"),
            start_at(marks, "cell", "#{keyed}/#{i}/#{column}"),
            :x
          ),
          do: {:mismatch, :order, "#{keyed}/#{i}/#{column}"}

    rows ++ cells
  end

  defp start_at(marks, kind, key) do
    case find(marks, kind, key, "start") do
      {mark, _i} -> mark
      nil -> nil
    end
  end

  # A missing mark is reported by the cell it belongs to, not as order.
  defp later?(nil, _mark, _axis), do: true
  defp later?(_mark, nil, _axis), do: true

  defp later?(before, mark, :y),
    do:
      mark["page"] > before["page"] or
        (mark["page"] == before["page"] and mark["y"] > before["y"] + 0.5)

  defp later?(before, mark, :x),
    do: mark["page"] == before["page"] and mark["x"] > before["x"] + 0.5

  # A table rendered by paper-exact-table: it carries cell marks.
  defp exact?(name, marks) do
    Enum.any?(marks, fn {m, _i} ->
      m["value"]["kind"] == "cell" and String.starts_with?(m["value"]["key"], name <> "/")
    end)
  end

  defp exact_cell(key, value, texts) do
    with {:ok, text} <- block("cell", key, texts) do
      if text == squash(value_text(value)), do: :ok, else: {:mismatch, :cell, key}
    end
  end

  defp value_text(runs) when is_list(runs), do: Enum.map_join(runs, &run_text/1)
  defp value_text(text) when is_binary(text), do: text

  defp run_text(%{"text" => text}), do: text
  defp run_text(%{text: text}), do: text

  defp row({values, index}, name, columns, texts) do
    key = "#{name}/#{index}"

    with {:ok, text} <- block("row", key, texts) do
      expected = columns |> Enum.map(&squash(values[&1]))
      if in_order?(text, expected), do: :ok, else: {:mismatch, :row, key}
    end
  end

  defp in_order?(text, parts) do
    Enum.reduce_while(parts, text, fn part, rest ->
      case String.split(rest, part, parts: 2) do
        [_before, after_part] -> {:cont, after_part}
        [_no_match] -> {:halt, false}
      end
    end) != false
  end

  defp block(kind, key, texts) do
    case Map.get(texts, {kind, key}) do
      text when is_binary(text) -> {:ok, squash(text)}
      nil -> {:unmeasured, kind, key}
    end
  end

  defp find(marks, kind, key, edge) do
    Enum.find(marks, fn {m, _i} ->
      m["value"]["kind"] == kind and m["value"]["key"] == key and m["value"]["edge"] == edge
    end)
  end

  defp position({mark, _index}), do: {mark["page"], mark["y"]}

  # The runs between two marks, a line at a time: runs on one line join as they were set,
  # lines join with one space.
  defp collect(runs, first, last, tolerance),
    do: runs |> between(first, last, tolerance) |> lines()

  defp between(runs, {first_page, first_y}, {last_page, last_y}, tolerance) do
    Enum.filter(runs, fn run ->
      after_start = run.page > first_page or (run.page == first_page and run.top >= first_y - 3)

      before_end =
        run.page < last_page or (run.page == last_page and run.top <= last_y + tolerance)

      after_start and before_end
    end)
  end

  defp lines(runs) do
    runs
    |> Enum.chunk_by(&{&1.page, &1.top})
    |> Enum.map_join(" ", fn line -> Enum.map_join(line, "", & &1.text) end)
    |> String.replace(~r/[\s\x{A0}]+/u, " ")
    |> String.trim()
  end
end
