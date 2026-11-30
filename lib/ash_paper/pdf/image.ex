defmodule AshPaper.Pdf.Image do
  @moduledoc """
  The pixels of an image XObject, as `AshPaper.Raster` hashes them.

  It reads what Typst writes for a PNG figure: 8-bit samples in `DeviceRGB` or a three-component
  `ICCBased` space, Flate-compressed without a predictor (or not compressed), and an optional
  8-bit `DeviceGray` soft mask of the same size holding the alpha. It fails closed: any other
  image, a declared size past the bound, or a stream that does not decode to exactly its
  declared size is an error, never pixels.
  """

  alias AshPaper.Pdf.Reader
  alias AshPaper.Raster

  @flate [{:name, "FlateDecode"}, [{:name, "FlateDecode"}]]

  @doc """
  The raster hash (`AshPaper.Raster.hash/1`'s definition) of the image XObject `ref` in `doc`,
  decoding at most `max_pixels` pixels.
  """
  @spec raster_hash(Reader.doc(), term(), pos_integer()) :: {:ok, String.t()} | {:error, term()}
  def raster_hash(doc, ref, max_pixels) do
    with {:ok, dict, data} <- stream(doc, ref),
         {:ok, {w, h}} <- size(dict, max_pixels),
         :ok <- rgb(doc, dict),
         {:ok, samples} <- samples(dict, data, w * h * 3),
         {:ok, alpha} <- alpha(doc, dict, {w, h}) do
      {:ok, Raster.rgba_hash(w, h, Raster.rgba(samples, alpha))}
    end
  end

  defp stream(doc, {:ref, n, g}) do
    case doc.objects do
      %{{^n, ^g} => {%{"Subtype" => {:name, "Image"}} = dict, data}} when is_binary(data) ->
        {:ok, dict, data}

      _other ->
        {:error, :not_an_image}
    end
  end

  defp stream(_doc, _other), do: {:error, :not_an_image}

  # 8-bit samples, the default decode, no colour-key or stencil mask, within the bound.
  defp size(%{"Width" => w, "Height" => h, "BitsPerComponent" => 8} = dict, max)
       when is_integer(w) and is_integer(h) and w > 0 and h > 0 do
    cond do
      Enum.any?(["Decode", "Mask", "ImageMask", "Matte"], &Map.has_key?(dict, &1)) ->
        {:error, :unsupported_image}

      w * h > max ->
        {:error, {:too_large, w * h, max}}

      true ->
        {:ok, {w, h}}
    end
  end

  defp size(_dict, _max), do: {:error, :unsupported_image}

  defp rgb(doc, dict) do
    case Reader.resolve(doc, dict["ColorSpace"]) do
      {:name, "DeviceRGB"} ->
        :ok

      [{:name, "ICCBased"}, profile] ->
        if match?(%{"N" => 3}, Reader.dict_of(doc, profile)),
          do: :ok,
          else: {:error, :unsupported_colour_space}

      _other ->
        {:error, :unsupported_colour_space}
    end
  end

  defp alpha(doc, %{"SMask" => ref}, {w, h}) do
    with {:ok, mask, data} <- stream(doc, ref),
         {:ok, {^w, ^h}} <- size(mask, w * h),
         {:name, "DeviceGray"} <- Reader.resolve(doc, mask["ColorSpace"]) do
      samples(mask, data, w * h)
    else
      {:error, _} = error -> error
      _other -> {:error, :unsupported_soft_mask}
    end
  end

  defp alpha(_doc, _dict, _size), do: {:ok, nil}

  defp samples(dict, data, size) do
    case {Map.get(dict, "Filter"), Map.get(dict, "DecodeParms")} do
      {nil, nil} when byte_size(data) == size -> {:ok, data}
      {nil, nil} -> {:error, :wrong_size}
      {filter, nil} when filter in @flate -> Raster.inflate_exactly(data, size)
      _other -> {:error, :unsupported_filter}
    end
  end
end
