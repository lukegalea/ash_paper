defmodule AshPaper.Test.Png do
  @moduledoc false
  # PNGs made in the test, so every fixture's pixels are known. Rows cycle through the five
  # scanline filters, so the decoder is checked on each.

  @signature <<137, 80, 78, 71, 13, 10, 26, 10>>

  @doc "An 8-bit PNG of `kind` (`:rgb` or `:rgba`) whose pixel at {x, y} is `pixel.(x, y)`."
  def encode(width, height, kind, pixel) do
    {colour, n} = if kind == :rgba, do: {6, 4}, else: {2, 3}
    raw = raw(width, height, n, pixel)
    file(header(width, height, 8, colour, 0), :zlib.compress(filter(raw, width * n, n)), [])
  end

  @doc "The pixels `encode/4` writes, as RGBA, row by row."
  def rgba(width, height, kind, pixel) do
    for y <- 0..(height - 1), x <- 0..(width - 1), into: <<>> do
      case pixel.(x, y) do
        {r, g, b} when kind == :rgb -> <<r, g, b, 255>>
        {r, g, b, a} -> <<r, g, b, a>>
      end
    end
  end

  @doc "A PNG file from its IHDR fields, IDAT data and any further chunks before the IDAT."
  def file(ihdr, idat, extra),
    do:
      IO.iodata_to_binary([
        @signature,
        chunk("IHDR", ihdr),
        extra,
        chunk("IDAT", idat),
        chunk("IEND", "")
      ])

  def header(width, height, depth, colour, interlace),
    do: <<width::32, height::32, depth, colour, 0, 0, interlace>>

  def chunk(type, data),
    do: [<<byte_size(data)::32>>, type, data, <<:erlang.crc32([type, data])::32>>]

  defp raw(width, height, n, pixel) do
    for y <- 0..(height - 1), into: <<>> do
      for x <- 0..(width - 1), into: <<>> do
        pixel.(x, y) |> Tuple.to_list() |> Enum.take(n) |> :binary.list_to_bin()
      end
    end
  end

  defp filter(raw, stride, bpp) do
    rows = for <<row::binary-size(^stride) <- raw>>, do: row
    prior = [:binary.copy(<<0>>, stride) | rows]

    rows
    |> Enum.zip(prior)
    |> Enum.with_index()
    |> Enum.map(fn {{row, above}, y} ->
      type = rem(y, 5)
      [type, filtered(type, row, above, bpp)]
    end)
    |> IO.iodata_to_binary()
  end

  defp filtered(type, row, above, bpp) do
    xs = :binary.bin_to_list(row)
    bs = :binary.bin_to_list(above)
    as = List.duplicate(0, bpp) ++ xs
    cs = List.duplicate(0, bpp) ++ bs

    [xs, as, bs, cs]
    |> Enum.zip()
    |> Enum.map(fn {x, a, b, c} -> rem(x - predict(type, a, b, c) + 256, 256) end)
  end

  defp predict(0, _a, _b, _c), do: 0
  defp predict(1, a, _b, _c), do: a
  defp predict(2, _a, b, _c), do: b
  defp predict(3, a, b, _c), do: div(a + b, 2)

  defp predict(4, a, b, c) do
    p = a + b - c
    {pa, pb, pc} = {abs(p - a), abs(p - b), abs(p - c)}

    cond do
      pa <= pb and pa <= pc -> a
      pb <= pc -> b
      true -> c
    end
  end
end
