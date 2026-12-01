defmodule AshPaper.Pdf.Text do
  @moduledoc """
  Text runs from a Typst PDF: composite (Type0, Identity-H) fonts with a two-byte `/ToUnicode`.

  It fails closed. A font it cannot decode, a code the CMap does not map, a text operator it
  does not implement, or a form XObject (which could hold text it would not see) is an error,
  never missing text.
  """

  alias AshPaper.Pdf.Reader

  @identity {1, 0, 0, 1, 0, 0}
  @unimplemented ~w(' " T* TD TL)

  @typedoc """
  One shown string: its page, its baseline from the top of the page, its start, where its last
  glyph's advance ends (`right`: from the font's `/W` widths and the string's own adjustments,
  as a viewer places it), its text, and its font's PostScript name without a subset tag
  (`"Carlito-Bold"`).
  """
  @type run :: %{
          page: pos_integer(),
          top: float(),
          x: float(),
          right: float(),
          text: String.t(),
          font: String.t() | nil
        }

  @typedoc """
  One image drawn: its page, the top and bottom of where it lands (from the top of the page),
  and the reference of its image XObject.
  """
  @type image :: %{page: pos_integer(), top: float(), bottom: float(), ref: term()}

  @spec runs(binary()) :: {:ok, [run()], %{pos_integer() => number()}} | {:error, term()}
  def runs(bytes) do
    with {:ok, scanned} <- scan(bytes), do: {:ok, scanned.runs, scanned.heights}
  end

  @doc false
  # Every page's runs and the images it draws, with the parsed document they reference, and
  # each page's height and width.
  @spec scan(binary()) ::
          {:ok,
           %{doc: Reader.doc(), runs: [run()], images: [image()], heights: map(), widths: map()}}
          | {:error, term()}
  def scan(bytes) do
    with {:ok, doc} <- Reader.read(bytes),
         {:ok, pages} <- Reader.pages(doc) do
      numbered = Enum.with_index(pages, 1)
      heights = Map.new(numbered, fn {page, n} -> {n, height(page)} end)
      drawn = Enum.map(numbered, &page_runs(doc, &1, heights))

      {:ok,
       %{
         doc: doc,
         runs: Enum.flat_map(drawn, &elem(&1, 0)),
         images: Enum.flat_map(drawn, &elem(&1, 1)),
         heights: heights,
         widths: Map.new(numbered, fn {page, n} -> {n, width(page)} end)
       }}
    end
  catch
    {:unreadable, why} -> {:error, {:unreadable, why}}
  end

  @max_bookmarks 10_000

  @doc """
  The titles of the document's bookmarks (its outline), depth first. A document without an
  outline has none. It fails closed: a title it cannot decode, an outline item that is not a
  dictionary, an item reached twice or more than #{@max_bookmarks} items is an error, never a
  missing title.
  """
  @spec outline(binary()) :: {:ok, [String.t()]} | {:error, term()}
  def outline(bytes) do
    with {:ok, doc} <- Reader.read(bytes) do
      case Reader.resolve(doc, doc.trailer["Root"]) do
        %{"Outlines" => outlines} -> {:ok, outline_titles(doc, Reader.resolve(doc, outlines))}
        %{} -> {:ok, []}
        _no_root -> {:error, {:unreadable, :no_catalog}}
      end
    end
  catch
    {:unreadable, why} -> {:error, {:unreadable, why}}
  end

  defp outline_titles(doc, %{"First" => first}),
    do: doc |> bookmarks(first, {[], MapSet.new()}) |> elem(0) |> Enum.reverse()

  defp outline_titles(_doc, %{}), do: []
  defp outline_titles(_doc, _other), do: throw({:unreadable, :malformed_outline})

  # Depth first: an item, its children, then its next sibling.
  defp bookmarks(_doc, nil, acc), do: acc

  defp bookmarks(doc, ref, {titles, seen}) do
    if MapSet.member?(seen, ref) or MapSet.size(seen) >= @max_bookmarks,
      do: throw({:unreadable, :malformed_outline})

    case Reader.resolve(doc, ref) do
      %{"Title" => {:string, title}} = item ->
        acc = bookmarks(doc, item["First"], {[title(title) | titles], MapSet.put(seen, ref)})
        bookmarks(doc, item["Next"], acc)

      _other ->
        throw({:unreadable, :malformed_outline})
    end
  end

  # A text string: UTF-16BE behind its byte order mark, or printable ASCII (where
  # PDFDocEncoding and ASCII agree). Anything else is not guessed at.
  defp title(<<0xFE, 0xFF, utf16::binary>>) do
    case :unicode.characters_to_binary(utf16, {:utf16, :big}, :utf8) do
      title when is_binary(title) -> title
      _invalid -> throw({:unreadable, :undecoded_title})
    end
  end

  defp title(bytes) do
    if bytes =~ ~r/\A[\x20-\x7E]*\z/,
      do: bytes,
      else: throw({:unreadable, :undecoded_title})
  end

  @doc "The decoded content streams of every page, in order."
  @spec page_streams(binary()) :: {:ok, [binary()]} | {:error, term()}
  def page_streams(bytes) do
    with {:ok, doc} <- Reader.read(bytes),
         {:ok, pages} <- Reader.pages(doc) do
      {:ok, for(page <- pages, ref <- page.contents, do: stream!(doc, ref))}
    end
  catch
    {:unreadable, why} -> {:error, {:unreadable, why}}
  end

  defp height(%{media_box: [_, _, _, top]}), do: top
  defp width(%{media_box: [_, _, right, _]}), do: right

  defp stream!(doc, ref) do
    case Reader.stream_data(doc, ref) do
      {:ok, data} -> data
      {:error, reason} -> throw({:unreadable, reason})
    end
  end

  defp page_runs(doc, {page, number}, heights) do
    context = %{doc: doc, fonts: fonts(doc, page), xobjects: xobjects(doc, page)}

    start = %{
      ctm: @identity,
      tm: @identity,
      tlm: @identity,
      stack: [],
      font: nil,
      size: 0,
      ops: [],
      runs: [],
      images: []
    }

    height = heights[number]

    state =
      Enum.reduce(page.contents, start, fn ref, state ->
        interpret(stream!(doc, ref), state, context)
      end)

    runs =
      state.runs
      |> Enum.reverse()
      |> Enum.map(
        &%{
          page: number,
          x: &1.x,
          right: &1.right,
          top: height - &1.y,
          text: &1.text,
          font: &1.font
        }
      )

    images =
      state.images
      |> Enum.reverse()
      |> Enum.map(&%{page: number, top: height - &1.high, bottom: height - &1.low, ref: &1.ref})

    {runs, images}
  end

  defp interpret(stream, state, context) do
    case Reader.tokens(stream) do
      {:ok, tokens} -> Enum.reduce(tokens, state, &step(&1, &2, context))
      {:error, reason} -> throw({:unreadable, reason})
    end
  end

  defp fonts(doc, page) do
    case Reader.resolve(doc, page.resources["Font"]) do
      %{} = fonts -> Map.new(fonts, fn {name, ref} -> {name, decoder(doc, name, ref)} end)
      _none -> %{}
    end
  end

  defp decoder(doc, name, ref) do
    case Reader.resolve(doc, ref) do
      %{"Subtype" => {:name, "Type0"}, "ToUnicode" => to_unicode} = font ->
        %{
          cmap: doc |> stream!(to_unicode) |> cmap() |> nonempty(name),
          name: base_name(font),
          widths: widths(doc, font, name)
        }

      _other ->
        throw({:unreadable, {:unsupported_font, name}})
    end
  end

  # A composite font's glyph widths, in thousandths of the font size: `{default, %{cid => width}}`
  # from its descendant's `/DW` (1000 when absent) and `/W`. Identity-H makes a code its CID.
  defp widths(doc, %{"DescendantFonts" => descendants}, name) do
    with [descendant | _] <- Reader.resolve(doc, descendants),
         %{} = cid_font <- Reader.resolve(doc, descendant) do
      default =
        case Reader.resolve(doc, cid_font["DW"]) do
          nil -> 1000
          dw when is_number(dw) -> dw
          _other -> throw({:unreadable, {:malformed_widths, name}})
        end

      {default, w_array(doc, Reader.resolve(doc, cid_font["W"]), name)}
    else
      _other -> throw({:unreadable, {:malformed_widths, name}})
    end
  end

  defp widths(_doc, _font, name), do: throw({:unreadable, {:malformed_widths, name}})

  @max_cids 65_536

  defp w_array(_doc, nil, _name), do: %{}

  defp w_array(doc, list, name) when is_list(list),
    do: list |> Enum.map(&Reader.resolve(doc, &1)) |> w_entries(doc, %{}, name)

  defp w_array(_doc, _other, name), do: throw({:unreadable, {:malformed_widths, name}})

  # `c [w1 w2 ...]` gives widths from c on; `first last w` gives one width to a range.
  defp w_entries([], _doc, acc, _name), do: acc

  defp w_entries([first, list | rest], doc, acc, name) when is_integer(first) and is_list(list) do
    each = Enum.map(list, &number!(Reader.resolve(doc, &1), name))

    acc =
      each |> Enum.with_index(first) |> Enum.reduce(acc, fn {w, cid}, a -> Map.put(a, cid, w) end)

    w_entries(rest, doc, acc, name)
  end

  defp w_entries([first, last, w | rest], doc, acc, name)
       when is_integer(first) and is_integer(last) and last >= first and
              last - first < @max_cids and is_number(w) do
    w_entries(rest, doc, Enum.reduce(first..last, acc, &Map.put(&2, &1, w)), name)
  end

  defp w_entries(_malformed, _doc, _acc, name),
    do: throw({:unreadable, {:malformed_widths, name}})

  defp number!(n, _name) when is_number(n), do: n
  defp number!(_other, name), do: throw({:unreadable, {:malformed_widths, name}})

  defp base_name(%{"BaseFont" => {:name, base}}), do: String.replace(base, ~r/^[A-Z]{6}\+/, "")
  defp base_name(_font), do: nil

  defp nonempty(map, name) when map_size(map) == 0, do: throw({:unreadable, {:empty_cmap, name}})
  defp nonempty(map, _name), do: map

  defp xobjects(doc, page) do
    case Reader.resolve(doc, page.resources["XObject"]) do
      %{} = xobjects -> xobjects
      _none -> %{}
    end
  end

  @doc false
  def cmap(source) do
    chars =
      for [_, block] <- Regex.scan(~r/beginbfchar(.*?)endbfchar/s, source),
          [_, code, target] <- Regex.scan(~r/<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>/, block),
          into: %{},
          do: {String.to_integer(code, 16), utf16(target)}

    ranges =
      for [_, block] <- Regex.scan(~r/beginbfrange(.*?)endbfrange/s, source),
          [_, low, high, target] <-
            Regex.scan(
              ~r/<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*(<[0-9A-Fa-f]+>|\[[^\]]*\])/,
              block
            ),
          pair <- range(String.to_integer(low, 16), String.to_integer(high, 16), target),
          into: %{},
          do: pair

    Map.merge(chars, ranges)
  end

  defp range(low, high, "[" <> _ = targets) do
    mapped = for [_, hex] <- Regex.scan(~r/<([0-9A-Fa-f]+)>/, targets), do: utf16(hex)
    Enum.zip(low..high//1, mapped)
  end

  defp range(low, high, "<" <> _ = target) do
    hex = target |> String.trim_leading("<") |> String.trim_trailing(">")
    bytes = Base.decode16!(hex, case: :mixed)
    prefix = binary_part(bytes, 0, byte_size(bytes) - 2)
    <<last::16>> = binary_part(bytes, byte_size(bytes) - 2, 2)
    for code <- low..high//1, do: {code, text(<<prefix::binary, last + code - low::16>>)}
  end

  defp utf16(hex), do: hex |> Base.decode16!(case: :mixed) |> text()

  defp text(bytes) do
    case :unicode.characters_to_binary(bytes, {:utf16, :big}, :utf8) do
      value when is_binary(value) -> value
      _invalid -> throw({:unreadable, :invalid_cmap_target})
    end
  end

  defp step({:op, op}, state, context),
    do: exec(op, Enum.reverse(state.ops), %{state | ops: []}, context)

  defp step(operand, state, _context), do: %{state | ops: [operand | state.ops]}

  defp exec(op, _args, _state, _context) when op in @unimplemented,
    do: throw({:unreadable, {:unimplemented_operator, op}})

  defp exec("q", _args, state, _context),
    do: %{state | stack: [{state.ctm, state.font, state.size} | state.stack]}

  defp exec("Q", _args, %{stack: [{ctm, font, size} | rest]} = state, _context),
    do: %{state | ctm: ctm, font: font, size: size, stack: rest}

  defp exec("cm", matrix, state, _context),
    do: %{state | ctm: concat(List.to_tuple(matrix), state.ctm)}

  defp exec("BT", _args, state, _context), do: %{state | tm: @identity, tlm: @identity}
  defp exec("Tf", [{:name, font}, size], state, _context), do: %{state | font: font, size: size}

  defp exec("Tm", matrix, state, _context) do
    tuple = List.to_tuple(matrix)
    %{state | tm: tuple, tlm: tuple}
  end

  defp exec("Td", [x, y], state, _context) do
    moved = concat({1, 0, 0, 1, x, y}, state.tlm)
    %{state | tm: moved, tlm: moved}
  end

  defp exec("Tj", [{:string, bytes}], state, context), do: show(state, bytes, 0, context)

  # A number between a TJ's strings moves the next glyph left by thousandths of the font size.
  defp exec("TJ", [list], state, context) when is_list(list) do
    shifts = for n <- list, is_number(n), reduce: 0, do: (sum -> sum + n)
    show(state, for({:string, part} <- list, into: "", do: part), shifts, context)
  end

  # An image fills the unit square under the current matrix; record its vertical extent.
  defp exec("Do", [{:name, name}], state, context) do
    case Reader.dict_of(context.doc, context.xobjects[name]) do
      %{"Subtype" => {:name, "Image"}} ->
        {_a, b, _c, d, _e, f} = state.ctm
        ys = [f, b + f, d + f, b + d + f]
        image = %{low: Enum.min(ys), high: Enum.max(ys), ref: context.xobjects[name]}
        %{state | images: [image | state.images]}

      _other ->
        throw({:unreadable, {:form_xobject, name}})
    end
  end

  defp exec(_other, _args, state, _context), do: state

  defp show(_state, bytes, _shifts, _context) when rem(byte_size(bytes), 2) != 0,
    do: throw({:unreadable, :odd_length_string})

  defp show(state, bytes, shifts, context) do
    font = Map.get(context.fonts, state.font) || throw({:unreadable, {:unknown_font, state.font}})
    {default, widths} = font.widths

    text =
      for <<code::16 <- bytes>>, into: "" do
        Map.get(font.cmap, code) || throw({:unreadable, {:unmapped_code, code}})
      end

    glyphs =
      for <<code::16 <- bytes>>, reduce: 0, do: (sum -> sum + Map.get(widths, code, default))

    advance = (glyphs - shifts) / 1000 * state.size

    {a, _b, _c, _d, x, y} = concat(state.tm, state.ctm)
    run = %{x: x, right: x + advance * a, y: y, text: text, font: font.name}
    %{state | runs: [run | state.runs]}
  end

  defp concat({a1, b1, c1, d1, e1, f1}, {a2, b2, c2, d2, e2, f2}) do
    {a1 * a2 + b1 * c2, a1 * b2 + b1 * d2, c1 * a2 + d1 * c2, c1 * b2 + d1 * d2,
     e1 * a2 + f1 * c2 + e2, e1 * b2 + f1 * d2 + f2}
  end
end
