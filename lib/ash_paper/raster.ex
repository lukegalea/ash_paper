defmodule AshPaper.Raster do
  @moduledoc """
  A figure's pixels, and the hash read-back compares them by.

  Typst re-encodes a PNG when it writes the PDF, so the PDF never holds the figure's file bytes.
  What survives is the pixels: `hash/1` is the SHA-256 of the image's width, height and decoded
  pixels as 8-bit RGBA, the same definition read-back applies to the image it finds in the PDF
  (its samples and its soft mask). A caller computes a figure's expected hash from its PNG with
  `hash/1`.

  Only what Typst prints exactly is accepted: an 8-bit RGB or RGBA PNG that is not interlaced and
  carries no transparency key (`tRNS`), animation (`acTL`) or orientation (`eXIf`). Anything else
  is refused, never guessed at. Decoding is bounded: the size is read from the header first, and
  the pixel data must inflate to exactly the size the header declares.
  """

  @signature <<137, 80, 78, 71, 13, 10, 26, 10>>
  @refused_chunks ~w(tRNS acTL eXIf)
  @supported "only 8-bit RGB or RGBA PNG figures that are not interlaced are supported"

  @typedoc "Why bytes are not a figure ash_paper prints."
  @type problem ::
          {:unsupported, String.t()}
          | {:too_large, pos_integer(), pos_integer()}
          | {:invalid, atom()}

  @doc """
  The raster hash of a PNG: lowercase hex SHA-256 of `"ash_paper.raster.1"`, the width and
  height as 32-bit big-endian integers, and the pixels as 8-bit RGBA, row by row (an RGB PNG's
  alpha is 255). It decodes the whole image; bound untrusted input before calling it.
  """
  @spec hash(binary()) :: {:ok, String.t()} | {:error, problem()}
  def hash(png) do
    with {:ok, header} <- header(png),
         {:ok, rgba} <- pixels(png, header) do
      {:ok, rgba_hash(header.width, header.height, rgba)}
    end
  end

  @doc false
  # The bytes as a figure: refused unless a supported PNG whose header declares at most
  # `max_pixels` pixels (no decode is attempted past that) and whose pixel data inflates to
  # exactly the size it declares.
  @spec check(binary(), pos_integer()) :: :ok | {:error, problem()}
  def check(bytes, max_pixels) do
    with {:ok, %{width: w, height: h} = header} <- header(bytes),
         :ok <- within(w * h, max_pixels),
         {:ok, _rgba} <- pixels(bytes, header) do
      :ok
    end
  end

  defp within(pixels, max) when pixels <= max, do: :ok
  defp within(pixels, max), do: {:error, {:too_large, pixels, max}}

  @doc false
  # The hash of `width` x `height` pixels given as 8-bit RGBA.
  @spec rgba_hash(pos_integer(), pos_integer(), binary()) :: String.t()
  def rgba_hash(width, height, rgba),
    do: AshPaper.Canonical.sha256(["ash_paper.raster.1", <<width::32, height::32>>, rgba])

  @doc false
  # Colour samples (3 bytes a pixel) and an optional alpha plane (1 byte a pixel) as RGBA.
  @spec rgba(binary(), binary() | nil) :: binary()
  def rgba(rgb, nil), do: for(<<p::binary-size(3) <- rgb>>, into: <<>>, do: <<p::binary, 255>>)

  def rgba(rgb, alpha), do: interleave(rgb, alpha, <<>>)

  defp interleave(<<p::binary-size(3), rgb::binary>>, <<a, alpha::binary>>, acc),
    do: interleave(rgb, alpha, <<acc::binary, p::binary, a>>)

  defp interleave(<<>>, <<>>, acc), do: acc

  @doc false
  # Inflates zlib data that must come to exactly `size` bytes: more is refused as soon as it
  # appears, so a small stream cannot expand past what its header declares.
  @spec inflate_exactly(iodata(), non_neg_integer()) ::
          {:ok, binary()} | {:error, :decoded_too_large | :decoded_too_small | :inflate_failed}
  def inflate_exactly(data, size) do
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z)
      drain(z, :zlib.safeInflate(z, data), [], 0, size)
    rescue
      _ -> {:error, :inflate_failed}
    after
      :zlib.close(z)
    end
  end

  defp drain(z, {state, out}, acc, got, size) do
    got = got + IO.iodata_length(out)

    cond do
      got > size -> {:error, :decoded_too_large}
      state == :finished and got < size -> {:error, :decoded_too_small}
      state == :finished -> {:ok, IO.iodata_to_binary(Enum.reverse([out | acc]))}
      true -> drain(z, :zlib.safeInflate(z, []), [out | acc], got, size)
    end
  end

  # --- PNG ---------------------------------------------------------------------------------

  defp header(<<@signature, 13::32, "IHDR", ihdr::binary-size(13), crc::32, _rest::binary>>) do
    <<w::32, h::32, depth, colour, compression, filter, interlace>> = ihdr

    cond do
      :erlang.crc32(["IHDR", ihdr]) != crc -> {:error, {:invalid, :crc}}
      w == 0 or h == 0 -> {:error, {:invalid, :empty}}
      compression != 0 or filter != 0 -> {:error, {:invalid, :header}}
      depth != 8 or colour not in [2, 6] or interlace != 0 -> {:error, {:unsupported, @supported}}
      true -> {:ok, %{width: w, height: h, channels: if(colour == 6, do: 4, else: 3)}}
    end
  end

  defp header(<<@signature, _rest::binary>>), do: {:error, {:invalid, :header}}

  defp header(bytes) do
    if svg?(bytes),
      do: {:error, {:unsupported, "an SVG figure is not supported: rasterise it to PNG first"}},
      else: {:error, {:unsupported, "not a PNG: only PNG figures are supported"}}
  end

  defp svg?(bytes) do
    head = bytes |> binary_part(0, min(byte_size(bytes), 1024)) |> String.trim_leading()
    String.starts_with?(head, "<") and String.contains?(head, "<svg")
  end

  defp pixels(png, %{width: w, height: h, channels: n}) do
    with {:ok, idat} <- idat(png),
         {:ok, filtered} <- inflate_exactly(idat, h * (1 + w * n)),
         {:ok, raw} <- unfilter(filtered, w * n, n) do
      {:ok, if(n == 4, do: raw, else: rgba(raw, nil))}
    else
      {:error, {_kind, _why} = problem} -> {:error, problem}
      {:error, why} -> {:error, {:invalid, why}}
    end
  end

  # The concatenated IDAT data, every chunk's CRC checked, up to IEND.
  defp idat(<<@signature, chunks::binary>>), do: chunks(chunks, [])

  defp chunks(
         <<len::32, type::binary-size(4), data::binary-size(len), crc::32, rest::binary>>,
         acc
       ) do
    cond do
      :erlang.crc32([type, data]) != crc -> {:error, :crc}
      type == "IEND" -> if acc == [], do: {:error, :no_data}, else: {:ok, Enum.reverse(acc)}
      type == "IDAT" -> chunks(rest, [data | acc])
      type in @refused_chunks -> {:error, {:unsupported, "#{type} chunks are not supported"}}
      true -> chunks(rest, acc)
    end
  end

  defp chunks(_truncated, _acc), do: {:error, :truncated}

  # PNG scanline filters: each line is a filter byte, then `stride` bytes.
  defp unfilter(data, stride, bpp) do
    unfilter(data, stride, bpp, :binary.copy(<<0>>, stride), [])
  end

  defp unfilter(<<>>, _stride, _bpp, _prior, acc),
    do: {:ok, IO.iodata_to_binary(Enum.reverse(acc))}

  defp unfilter(<<type, line::binary>>, stride, bpp, prior, acc) when type in 0..4 do
    <<line::binary-size(^stride), rest::binary>> = line
    current = line(type, line, prior, bpp)
    unfilter(rest, stride, bpp, current, [current | acc])
  end

  defp unfilter(_data, _stride, _bpp, _prior, _acc), do: {:error, :bad_filter}

  # Each byte is predicted from a (the byte `bpp` to its left), b (above) and c (above a).
  defp line(type, line, prior, bpp), do: line(type, line, prior, bpp, 0, <<>>)

  defp line(_type, <<>>, _prior, _bpp, _i, out), do: out

  defp line(type, <<x, rest::binary>>, prior, bpp, i, out) do
    a = if i >= bpp, do: :binary.at(out, i - bpp), else: 0
    c = if i >= bpp, do: :binary.at(prior, i - bpp), else: 0
    value = x + predict(type, a, :binary.at(prior, i), c)
    line(type, rest, prior, bpp, i + 1, <<out::binary, value::8>>)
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
