defmodule AshPaper.FiguresTest do
  use ExUnit.Case, async: true

  import AshPaper.Test.Build, only: [theme: 0, theme: 2, payload: 0]

  alias AshPaper.{Canonical, Compare, Layout, Payload, Raster, Render, Schema, Snapshot, Verify}
  alias AshPaper.Pdf.Reader
  alias AshPaper.Test.{Figures, FiguresSchema, FiguresTwice, Letter, Manual, ManualSchema, Png}

  @max 100_000
  @limits [max_pages: 40, timeout_ms: 30_000, isolate?: false, max_figure_pixels: @max]

  @rgb File.read!(Path.expand("support/figure_rgb.png", __DIR__))
  @rgba File.read!(Path.expand("support/figure_rgba.png", __DIR__))

  defp pixel(seed, :rgb),
    do: fn x, y ->
      {rem(x * 7 + seed * 31, 256), rem(y * 13 + seed, 256), rem(x * y + seed * 5, 256)}
    end

  defp pixel(seed, :rgba) do
    fn x, y ->
      {r, g, b} = pixel(seed, :rgb).(x, y)
      {r, g, b, rem(x + y * 3 + seed * 11, 256)}
    end
  end

  defp generated(seed, w, h, kind), do: Png.encode(w, h, kind, pixel(seed, kind))

  # A figure item as a host builds it: the digest of its bytes and the hash of its pixels.
  defp shot(key, png, width \\ 40) do
    {:ok, raster} = Raster.hash(png)
    %{key: key, digest: Canonical.sha256(png), raster: raster, alt: "Figure #{key}", width: width}
  end

  defp build(chapters) do
    {:ok, payload} =
      Payload.build(FiguresSchema, %{chapters: chapters}, title: "Figures", locale: :en)

    payload
  end

  defp chapter(i, shots), do: %{title: "Chapter #{i}", goal: "Do thing #{i}.", shots: shots}

  defp bytes_of(pngs), do: Map.new(pngs, &{Canonical.sha256(&1), &1})

  defp render(payload, pngs, opts \\ []) do
    Render.render(
      Figures,
      theme(),
      payload,
      [],
      Keyword.merge(@limits, [figures: bytes_of(pngs)] ++ opts)
    )
  end

  defp read_back(rendered, payload, opts \\ [max_figure_pixels: @max]),
    do: Verify.read_back(rendered.bytes, rendered.marks, payload, [], theme(), opts)

  # Eight figures over two sections: two from an outside encoder, six made here, RGB and RGBA.
  defp eight do
    pngs = [
      @rgb,
      @rgba,
      generated(1, 40, 30, :rgb),
      generated(2, 33, 21, :rgba),
      generated(3, 17, 50, :rgb),
      generated(4, 64, 8, :rgba),
      generated(5, 9, 9, :rgb),
      generated(6, 50, 50, :rgba)
    ]

    {eight_of(pngs), pngs}
  end

  # The eight figures, a to e in the first section and f to h in the second, at varied widths.
  defp eight_of(pngs) do
    shots =
      ~w(a b c d e f g h)
      |> Enum.zip(pngs)
      |> Enum.with_index()
      |> Enum.map(fn {{key, png}, i} -> shot(key, png, 20 + i * 5) end)

    build([chapter(1, Enum.take(shots, 5)), chapter(2, Enum.drop(shots, 5))])
  end

  defp one do
    {build([chapter(1, [shot("screen", @rgb)])]), [@rgb]}
  end

  describe "figures read back passed" do
    test "one RGB figure" do
      {payload, pngs} = one()
      {:ok, rendered} = render(payload, pngs)
      assert %{status: :passed, problems: []} = read_back(rendered, payload)
    end

    test "eight figures, RGB and RGBA, each checked" do
      {payload, pngs} = eight()
      {:ok, rendered} = render(payload, pngs)
      assert %{status: :passed, problems: [], checked: checked} = read_back(rendered, payload)
      # two headings, two goals, two bookmarks and eight figures
      assert checked == 14
      assert Enum.count(rendered.marks, &(&1["value"]["kind"] == "figure")) == 16
    end

    test "full-width figures, each moved to the next page whole" do
      pngs = for seed <- 1..4, do: generated(seed, 60, 60, :rgba)
      shots = pngs |> Enum.with_index() |> Enum.map(fn {png, i} -> shot("s#{i}", png, 100) end)
      payload = build([chapter(1, shots)])
      {:ok, rendered} = render(payload, pngs)

      assert rendered.page_count >= 4
      assert %{status: :passed, problems: []} = read_back(rendered, payload)
    end

    test "renders are byte-identical twice in-VM, and in-VM against isolated" do
      for {payload, pngs} <- [one(), eight()] do
        {:ok, a} = render(payload, pngs)
        {:ok, b} = render(payload, pngs)
        {:ok, c} = render(payload, pngs, isolate?: true)
        assert a.bytes == b.bytes
        assert a.bytes == c.bytes
        assert a.document_id == c.document_id
      end
    end

    test "the PDF holds Typst's re-encoding, not the PNG's bytes, and the pixels still match" do
      {payload, pngs} = one()
      {:ok, rendered} = render(payload, pngs)
      refute :binary.match(rendered.bytes, binary_part(@rgb, 41, 64)) != :nomatch
      assert read_back(rendered, payload).status == :passed
    end

    test "a figure's block is read as a block, with no text" do
      {payload, pngs} = one()
      {:ok, rendered} = render(payload, pngs)
      {:ok, read} = Verify.blocks(rendered.bytes, rendered.marks, theme())

      assert %{kind: "figure", key: "chapters/0/screen", text: ""} =
               read.blocks["figure:chapters/0/screen"]
    end
  end

  describe "figures fail, naming the figure" do
    test "for a figure the document does not print" do
      {payload, pngs} = eight()

      {:ok, rendered} =
        Render.render(
          Manual,
          theme(),
          payload,
          [],
          Keyword.put(@limits, :figures, bytes_of(pngs))
        )

      outcome = read_back(rendered, payload)

      assert outcome.status == :failed

      assert outcome.problems ==
               for(k <- ~w(a b c d e), do: {:mismatch, :figure, "chapters/0/#{k}"}) ++
                 for(k <- ~w(f g h), do: {:mismatch, :figure, "chapters/1/#{k}"})
    end

    test "for an extra image between a figure's marks" do
      {payload, pngs} = eight()
      {:ok, rendered} = render(payload, pngs)

      next_end =
        Enum.find(
          rendered.marks,
          &(&1["value"] == %{"kind" => "figure", "key" => "chapters/0/b", "edge" => "end"})
        )

      marks =
        Enum.map(rendered.marks, fn
          %{"value" => %{"kind" => "figure", "key" => "chapters/0/a", "edge" => "end"} = v} ->
            %{next_end | "value" => v}

          mark ->
            mark
        end)

      outcome =
        Verify.read_back(rendered.bytes, marks, payload, [], theme(), max_figure_pixels: @max)

      assert outcome.status == :failed
      assert outcome.problems == [{:mismatch, :figure, "chapters/0/a"}]
    end

    test "for a figure whose pixels differ by one pixel" do
      changed =
        Png.encode(96, 96, :rgb, fn x, y ->
          if {x, y} == {40, 7}, do: {1, 2, 3}, else: {0, 0, 0}
        end)

      original = Png.encode(96, 96, :rgb, fn _x, _y -> {0, 0, 0} end)
      expected = build([chapter(1, [shot("screen", original)])])
      printed = build([chapter(1, [shot("screen", changed)])])

      {:ok, rendered} = render(printed, [changed])
      assert read_back(rendered, printed).status == :passed

      outcome = read_back(rendered, expected)
      assert outcome.status == :failed
      assert outcome.problems == [{:mismatch, :figure, "chapters/0/screen"}]
    end

    test "for two figures swapped" do
      {payload, [a, b | rest]} = eight()
      {:ok, rendered} = render(eight_of([b, a | rest]), [b, a | rest])
      outcome = read_back(rendered, payload)
      assert outcome.status == :failed

      assert outcome.problems == [
               {:mismatch, :figure, "chapters/0/a"},
               {:mismatch, :figure, "chapters/0/b"}
             ]
    end

    test "for a figure printed a second time, under another section" do
      {payload, pngs} = eight()

      {:ok, rendered} =
        Render.render(
          FiguresTwice,
          theme(),
          payload,
          [],
          Keyword.put(@limits, :figures, bytes_of(pngs))
        )

      assert length(Enum.filter(rendered.marks, &(&1["value"]["key"] == "chapters/0/a"))) == 4
      outcome = read_back(rendered, payload)
      assert outcome.status == :failed
      assert outcome.problems == [{:mismatch, :figure, "chapters/0/a"}]
    end

    test "for an image drawn outside every figure's marks" do
      {payload, pngs} = eight()

      {:ok, rendered} =
        Render.render(
          FiguresTwice,
          theme(),
          payload,
          [],
          Keyword.put(@limits, :figures, bytes_of(pngs))
        )

      # Without the second print's marks, its image is marked as no figure.
      [_first_start, _first_end, second_start, second_end] =
        Enum.filter(rendered.marks, &(&1["value"]["key"] == "chapters/0/a"))

      marks = rendered.marks -- [second_start, second_end]

      outcome =
        Verify.read_back(rendered.bytes, marks, payload, [], theme(), max_figure_pixels: @max)

      assert outcome.status == :failed
      assert outcome.problems == [{:mismatch, :image, "8"}]
    end
  end

  describe "what read-back cannot measure in a figure is unmeasured" do
    test "an image stream the reader cannot decode" do
      {payload, pngs} = one()
      {:ok, rendered} = render(payload, pngs)
      broken = corrupt_image(rendered.bytes)

      outcome =
        Verify.read_back(broken, rendered.marks, payload, [], theme(), max_figure_pixels: @max)

      assert outcome.status == :unmeasured
      assert outcome.problems == [{:unmeasured, "figure", "chapters/0/screen"}]
    end

    test "an image past the bound" do
      {payload, pngs} = one()
      {:ok, rendered} = render(payload, pngs)
      outcome = read_back(rendered, payload, max_figure_pixels: 96 * 96 - 1)
      assert outcome.status == :unmeasured
      assert outcome.problems == [{:unmeasured, "figure", "chapters/0/screen"}]
    end

    test "figures read back without a bound" do
      {payload, pngs} = one()
      {:ok, rendered} = render(payload, pngs)
      outcome = Verify.read_back(rendered.bytes, rendered.marks, payload, [], theme())
      assert outcome.status == :unmeasured
      assert outcome.problems == [{:unmeasured, :max_figure_pixels, :not_given}]
    end
  end

  # The first byte of the colour image's zlib stream, broken in place.
  defp corrupt_image(bytes) do
    {:ok, doc} = Reader.read(bytes)

    [{n, g}] =
      for {id, {%{"Subtype" => {:name, "Image"}} = dict, _data}} <- doc.objects,
          dict["ColorSpace"] != {:name, "DeviceGray"},
          do: id

    {at, _} = :binary.match(bytes, "\n#{n} #{g} obj")
    {stream, len} = :binary.match(bytes, "stream\n", scope: {at, byte_size(bytes) - at})
    start = stream + len
    <<head::binary-size(^start), _zlib, tail::binary>> = bytes
    <<head::binary, 0, tail::binary>>
  end

  describe "a render refuses" do
    setup do
      {payload, pngs} = one()
      %{payload: payload, png: hd(pngs), digest: Canonical.sha256(hd(pngs))}
    end

    test "figures without a pixel limit", %{payload: payload, png: png} do
      assert {:error, {:limit_required, :max_figure_pixels}} =
               Render.render(
                 Figures,
                 theme(),
                 payload,
                 [],
                 Keyword.drop(@limits, [:max_figure_pixels]) ++ [figures: bytes_of([png])]
               )
    end

    test "bytes whose digest is not their key", %{payload: payload, png: png, digest: digest} do
      assert {:error, {:figure_digest_mismatch, ^digest}} =
               Render.render(
                 Figures,
                 theme(),
                 payload,
                 [],
                 Keyword.put(@limits, :figures, %{digest => png <> "x"})
               )
    end

    test "bytes no figure declares", %{payload: payload, png: png} do
      other = generated(9, 4, 4, :rgb)
      undeclared = Canonical.sha256(other)
      assert {:error, {:undeclared_figure, ^undeclared}} = render(payload, [png, other])
    end

    test "a declared figure without bytes", %{payload: payload} do
      assert {:error, {:missing_figure, "chapters/0/screen"}} = render(payload, [])
    end

    test "an SVG, saying to rasterise it" do
      svg =
        ~s(<?xml version="1.0"?>\n<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"/>)

      assert {:error, {:unsupported_figure, digest, message}} = refused(svg)
      assert digest == Canonical.sha256(svg)
      assert message =~ "rasterise it to PNG first"
    end

    test "a JPEG" do
      jpeg = <<0xFF, 0xD8, 0xFF, 0xE0, 0, 16, "JFIF", 0, 1, 1, 0, 0, 1, 0, 1, 0, 0, 0xFF, 0xD9>>

      assert {:error, {:unsupported_figure, _digest, "not a PNG: only PNG figures are supported"}} =
               refused(jpeg)
    end

    test "a PNG whose header claims more pixels than the limit, with nothing decoded" do
      # The pixel data is not zlib at all: decoding it would be an invalid figure, not too large.
      huge = Png.file(Png.header(1000, 1000, 8, 2, 0), "not zlib", [])
      assert {:error, {:figure_too_large, _digest, 1_000_000, @max}} = refused(huge)
    end

    test "a PNG whose pixel data inflates past the size its header declares" do
      longer = :zlib.compress(:binary.copy(<<0>>, 4 * (1 + 4 * 3) + 1))

      assert {:error, {:invalid_figure, _digest, :decoded_too_large}} =
               refused(Png.file(Png.header(4, 4, 8, 2, 0), longer, []))

      shorter = :zlib.compress(:binary.copy(<<0>>, 4 * (1 + 4 * 3) - 1))

      assert {:error, {:invalid_figure, _digest, :decoded_too_small}} =
               refused(Png.file(Png.header(4, 4, 8, 2, 0), shorter, []))
    end

    test "a PNG Typst would not print exactly as decoded here" do
      ok_data = :zlib.compress(:binary.copy(<<0>>, 4 * (1 + 4 * 3)))

      for png <- [
            Png.file(Png.header(4, 4, 8, 3, 0), ok_data, [Png.chunk("PLTE", <<0, 0, 0>>)]),
            Png.file(Png.header(4, 4, 16, 2, 0), ok_data, []),
            Png.file(Png.header(4, 4, 8, 0, 0), ok_data, []),
            Png.file(Png.header(4, 4, 8, 2, 1), ok_data, []),
            Png.file(Png.header(4, 4, 8, 2, 0), ok_data, [Png.chunk("tRNS", <<0, 0, 0, 0, 0, 0>>)])
          ] do
        assert {:error, {:unsupported_figure, _digest, message}} = refused(png)
        assert message =~ "supported"
      end
    end

    test "a PNG with a broken checksum" do
      [sig, ihdr, idat, iend] =
        Png.file(Png.header(4, 4, 8, 2, 0), :zlib.compress(:binary.copy(<<0>>, 52)), [])
        |> then(
          &[
            binary_part(&1, 0, 8),
            binary_part(&1, 8, 25),
            binary_part(&1, 33, byte_size(&1) - 45),
            binary_part(&1, byte_size(&1) - 12, 12)
          ]
        )

      size = byte_size(idat) - 1
      <<idat_head::binary-size(^size), last>> = idat
      broken = sig <> ihdr <> idat_head <> <<Bitwise.bxor(last, 1)>> <> iend
      assert {:error, {:invalid_figure, _digest, :crc}} = refused(broken)
    end
  end

  defp refused(bytes) do
    digest = Canonical.sha256(bytes)
    figure = %{key: "x", digest: digest, raster: digest, alt: "x"}

    Render.render(
      Figures,
      theme(),
      build([chapter(1, [figure])]),
      [],
      Keyword.put(@limits, :figures, %{digest => bytes})
    )
  end

  describe "the raster hash" do
    test "is the SHA-256 of a version tag, the size and the RGBA pixels, for RGB and RGBA" do
      for {w, h, kind, seed} <- [{40, 30, :rgb, 1}, {33, 21, :rgba, 2}, {1, 1, :rgb, 3}] do
        rgba = Png.rgba(w, h, kind, pixel(seed, kind))
        expected = Canonical.sha256(["ash_paper.raster.1", <<w::32, h::32>>, rgba])
        assert Raster.hash(generated(seed, w, h, kind)) == {:ok, expected}
      end
    end

    test "is the same for the same pixels encoded differently" do
      {:ok, raster} = Raster.hash(@rgb)
      <<head::binary-size(33), rest::binary>> = @rgb
      with_text = IO.iodata_to_binary([head, Png.chunk("tEXt", "k" <> <<0>> <> "v"), rest])
      assert Raster.hash(with_text) == {:ok, raster}
    end
  end

  describe "the payload" do
    test "holds each section's figures, with the width defaulting to the text width" do
      figure = shot("screen", @rgb) |> Map.delete(:width)
      payload = build([chapter(1, [figure])])
      [section] = payload.sections

      assert section["figures"] == [
               %{
                 "key" => "screen",
                 "digest" => figure.digest,
                 "raster" => figure.raster,
                 "alt" => "Figure screen",
                 "width" => 100
               }
             ]

      assert hd(payload.facts["sections"])["figures"] == section["figures"]
      assert Schema.sections(FiguresSchema) |> hd() |> Map.fetch!(:figures) == [:shots]
    end

    test "names a missing or wrong figure value by its path" do
      good = shot("a", @rgb)

      assert {:error, problems} =
               Payload.build(
                 FiguresSchema,
                 %{
                   chapters: [
                     chapter(1, [
                       Map.delete(good, :digest),
                       %{good | key: "b", raster: String.upcase(good.raster), width: 0},
                       %{good | key: "a/b", alt: " "},
                       good,
                       "not a figure"
                     ]),
                     %{title: "Chapter 2", goal: "Two."}
                   ]
                 },
                 title: "Figures",
                 locale: :en
               )

      assert problems == [
               {:missing, "chapters[0].figures[0].digest"},
               {:wrong_type, "chapters[0].figures[1].raster"},
               {:wrong_type, "chapters[0].figures[1].width"},
               {:wrong_type, "chapters[0].figures[2].key"},
               {:wrong_type, "chapters[0].figures[2].alt"},
               {:wrong_type, "chapters[0].figures[4]"},
               {:missing, "chapters[1].figures"}
             ]

      assert {:error, [{:duplicate, "chapters[0].figures[1].key"}]} =
               Payload.build(FiguresSchema, %{chapters: [chapter(1, [good, good])]},
                 title: "F",
                 locale: :en
               )
    end
  end

  describe "what declares no figure is as it was" do
    # Recorded at ash_paper b9c1193, before figures.
    defp manual do
      words = fn n -> "the account stays readable" |> List.duplicate(n) |> Enum.join(" ") end

      chapters =
        for i <- 1..2 do
          %{
            title: "Chapter #{i}: how to do thing #{i}",
            goal: "Do thing #{i}.",
            steps:
              for j <- 1..(rem(i, 3) + 2) do
                %{
                  action: ["Open ", {:strong, "Item #{j}"}, " " <> words.(rem(j, 3))],
                  result: "Done #{j}."
                }
              end
          }
        end

      {:ok, payload} =
        Payload.build(ManualSchema, %{audience: "Administrators", chapters: chapters},
          title: "Manual",
          locale: :en
        )

      payload
    end

    test "a section's schema hash, payload and keyed payload hash" do
      assert Schema.hash(ManualSchema) ==
               "a4e7bc83501cedff92c982128cae6de5d37daf837e736b7e2ed7a9667f93a5b5"

      assert Schema.hash(AshPaper.Test.VendorContractsSchema) ==
               "b2692108b1f4db8b0650a3a0b27475635598400b42fe9282a5fda463a5b558e8"

      payload = manual()
      refute Enum.any?(payload.sections, &Map.has_key?(&1, "figures"))
      refute Enum.any?(payload.facts["sections"], &Map.has_key?(&1, "figures"))

      assert Snapshot.payload_hash(String.duplicate("k", 32), payload) ==
               "e7b8c1c0854a1e849c4cc71ad31fda6c41da8cb14381c076f87088e9fd93dcef"
    end

    test "document ids and bytes, with no pixel limit given" do
      limits = Keyword.drop(@limits, [:max_figure_pixels])
      {:ok, manual} = Render.render(Manual, theme(), manual(), [], limits)
      {:ok, letter} = Render.render(Letter, theme(), payload(), [], limits)

      assert {manual.document_id, manual.digest} ==
               {"d622a6e1ce0c15df45a646f9f7fdf771",
                "5baaab5e8da7a209969a494b807e4bbd582aee356b4b919c80cb4c34a2253a57"}

      assert {letter.document_id, letter.digest} ==
               {"e30b4065648fb4ec7c06334ef65f054e",
                "b78044b985c54f9c4fc08ace3f345acfe396c9cd36ba2a84a2e6dae0ee9a3a54"}

      assert Render.pins() == %{
               "ash_typst" => "0.6.1",
               "fonts" => "8fbbbf780600860cd5a953f4cb1efce1c6f97ccffb54c95b77b3fe7392aac89e",
               "paper_lib" => "dcdb860510d7fdc73a8b755b9aee1ee785fe3d2b5991d905ce45eec2df80706e",
               "typst" => "0.15.1"
             }

      assert Verify.read_back(manual.bytes, manual.marks, manual(), [], theme()).status == :passed
    end

    test "the lint, which still forbids a layout reading a file or an image" do
      assert Layout.lint(Layout.of(Figures).source) == []
      assert "forbids file access" in Layout.lint(~s|#image("x.png")\n#paper-finish()|)
      assert "forbids read" in Layout.lint(~s|#read("figure-x", encoding: none)\n#paper-finish()|)
      assert Layout.opt_in_files(Layout.of(Manual)) == ["paper-exact.typ", "paper-sections.typ"]
    end
  end

  test "a layout with figures pins the figures file" do
    assert Layout.opt_in_files(Layout.of(Figures)) == [
             "paper-exact.typ",
             "paper-figures.typ",
             "paper-sections.typ"
           ]

    {payload, pngs} = one()
    {:ok, rendered} = render(payload, pngs)

    assert rendered.pins["paper_lib:paper-figures.typ"] ==
             Canonical.sha256(
               File.read!(Application.app_dir(:ash_paper, "priv/typst/paper-figures.typ"))
             )
  end

  test "comparing a document with figures reads the candidate's figures back" do
    {payload, pngs} = eight()

    baseline = %{layout: Figures, theme: theme(), payload: payload, clauses: []}

    assert {:ok, %{outcome: :unchanged}} =
             Compare.compare(
               baseline,
               [theme: theme("Carlito", "#7a1f1f")],
               Keyword.merge(@limits, figures: bytes_of(pngs), allow_unrecorded: true)
             )
  end
end
