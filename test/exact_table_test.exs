defmodule AshPaper.ExactTableTest do
  use ExUnit.Case, async: true

  import AshPaper.Test.Build

  alias AshPaper.{Layout, Payload, Render, Verify}
  alias AshPaper.Pdf.Text

  alias AshPaper.Test.{
    ExactColumnsReversed,
    ExactLetter,
    ExactRowsReversed,
    Letter,
    NoticeSchema,
    StepsSchema,
    SummarySchema,
    VisitSchema
  }

  @limits [max_pages: 20, timeout_ms: 30_000, isolate?: false]

  defp words(n), do: "the account stays readable" |> List.duplicate(n) |> Enum.join(" ")

  defp steps(rows, locale \\ :en) do
    {:ok, payload} =
      Payload.build(StepsSchema, %{task: "Offboarding", steps: rows},
        title: "Steps",
        locale: locale
      )

    payload
  end

  defp exact(payload), do: Render.render(ExactLetter, theme(), payload, [], @limits)

  defp read_back(rendered, payload),
    do: Verify.read_back(rendered.bytes, rendered.marks, payload, [], theme())

  defp cells(rendered) do
    {:ok, read} = Verify.blocks(rendered.bytes, rendered.marks, theme())
    for {"cell:" <> key, %{text: text}} <- read.blocks, into: %{}, do: {key, text}
  end

  @rows [
    %{action: ["Open ", {:strong, "Users"}, " and choose the person leaving"], result: "Listed."},
    %{action: ["Choose ", {:strong, "Deactivate"}], result: "A confirmation opens."},
    %{action: ["Confirm"], result: "The account is inactive."}
  ]

  describe "exact cells pass" do
    test "when one cell wraps over several lines" do
      payload = steps([%{action: [words(8)], result: "Short."} | @rows])
      {:ok, rendered} = exact(payload)

      assert %{status: :passed, problems: [], checked: 9} = read_back(rendered, payload)
      assert cells(rendered)["steps/0/action"] == words(8)

      [start, stop] =
        for edge <- ["start", "end"],
            do:
              Enum.find(
                rendered.marks,
                &(&1["value"]["key"] == "steps/0/action" and &1["value"]["edge"] == edge)
              )

      assert stop["y"] - start["y"] > 30
    end

    test "with each run's right edge where the next run on its line starts" do
      payload = steps(@rows)
      {:ok, rendered} = exact(payload)
      {:ok, runs, _heights} = Text.runs(rendered.bytes)
      [open, users | _] = Enum.drop_while(runs, &(&1.text != "Open "))

      assert {open.font, users.font, users.text} == {"Carlito", "Carlito-Bold", "Users"}
      assert open.right > open.x
      assert_in_delta open.right, users.x, 0.01
    end

    test "when two neighbouring cells wrap" do
      payload = steps([%{action: [words(7)], result: "Then " <> words(7)} | @rows])
      {:ok, rendered} = exact(payload)

      assert %{status: :passed, problems: []} = read_back(rendered, payload)
      assert cells(rendered)["steps/0/action"] == words(7)
      assert cells(rendered)["steps/0/result"] == "Then " <> words(7)
    end

    test "in French, with apostrophes and words a font sets with ligatures" do
      payload =
        steps(
          [
            %{
              action: ["Ouvrez le ", {:strong, "fichier officiel"}, " de l’utilisateur"],
              result:
                "L'accès d’office est retiré, afin qu’il ne puisse plus s’identifier " <>
                  "ni modifier le fichier officiel."
            },
            %{action: ["Confirmez"], result: "Le compte est désactivé."}
          ],
          :fr
        )

      {:ok, rendered} = exact(payload)
      assert %{status: :passed, problems: []} = read_back(rendered, payload)
      assert cells(rendered)["steps/0/action"] == "Ouvrez le fichier officiel de l’utilisateur"
      assert cells(rendered)["steps/0/result"] =~ "L'accès d’office"
    end
  end

  test "under a fully themed render, wrapped cells read back across pages" do
    {:ok, looked} =
      AshPaper.Theme.new(%{
        key: "a",
        version: 1,
        body_font: "Carlito",
        heading_font: "Caladea",
        body_size: 11,
        margin_x: 65,
        margin_y: 54,
        paper: "us-letter",
        accent: "#0b5563",
        text_color: "#222222",
        muted_color: "#6b7280",
        heading_size: 16,
        line_spacing: 1.4,
        paragraph_spacing: 8,
        title_rule: 1.5,
        table_stroke: "#9fb8bb",
        table_header_fill: "#dcebec",
        table_header_text: "#0b5563"
      })

    rows = for i <- 1..30, do: %{action: [words(rem(i, 4) * 3 + 1)], result: "Then " <> words(3)}
    payload = steps(rows)
    {:ok, rendered} = Render.render(ExactLetter, looked, payload, [], @limits)

    assert rendered.page_count > 1

    assert %{status: :passed, problems: []} =
             Verify.read_back(rendered.bytes, rendered.marks, payload, [], looked)
  end

  describe "exact cells fail, naming the table, row and column" do
    setup do
      payload = steps(@rows)
      {:ok, rendered} = exact(payload)
      assert read_back(rendered, payload).status == :passed
      %{payload: payload, rendered: rendered}
    end

    test "for a word appended to a cell", %{payload: payload} do
      appended = steps(List.update_at(@rows, 2, &%{&1 | result: &1.result <> " Today"}))
      {:ok, rendered} = exact(appended)

      assert %{status: :failed, problems: [{:mismatch, :cell, "steps/2/result"}]} =
               read_back(rendered, payload)
    end

    test "for a dropped word", %{payload: payload} do
      dropped = steps(List.update_at(@rows, 0, &%{&1 | action: ["Open ", {:strong, "Users"}]}))
      {:ok, rendered} = exact(dropped)

      assert %{status: :failed, problems: [{:mismatch, :cell, "steps/0/action"}]} =
               read_back(rendered, payload)
    end

    test "for two swapped cells", %{payload: payload, rendered: rendered} do
      [row | rest] = payload.tables["steps"]

      swapped = %{
        "action" => [%{"text" => row["result"], "strong" => false}],
        "result" => Enum.map_join(row["action"], & &1["text"])
      }

      tampered = %{payload | tables: %{"steps" => [swapped | rest]}}

      assert %{status: :failed, problems: problems} = read_back(rendered, tampered)

      assert problems == [
               {:mismatch, :cell, "steps/0/action"},
               {:mismatch, :cell, "steps/0/result"}
             ]
    end

    test "for two swapped rows", %{payload: payload, rendered: rendered} do
      [first, second | rest] = payload.tables["steps"]
      tampered = %{payload | tables: %{"steps" => [second, first | rest]}}

      assert %{status: :failed, problems: problems} = read_back(rendered, tampered)

      assert problems == [
               {:mismatch, :cell, "steps/0/action"},
               {:mismatch, :cell, "steps/0/result"},
               {:mismatch, :cell, "steps/1/action"},
               {:mismatch, :cell, "steps/1/result"}
             ]
    end
  end

  describe "exact cells fail where the page does not show them as the payload holds them" do
    # A word no line can break: hyphenation is off, so it runs on past its column.
    @long String.duplicate("x", 140)

    test "for rows printed in another order, naming each row out of place" do
      payload = steps(@rows)
      {:ok, rendered} = Render.render(ExactRowsReversed, theme(), payload, [], @limits)

      assert %{status: :failed, problems: problems} = read_back(rendered, payload)
      assert problems == [{:mismatch, :order, "steps/1"}, {:mismatch, :order, "steps/2"}]
    end

    test "for columns printed in another order, naming each cell out of place" do
      payload = steps(@rows)
      {:ok, rendered} = Render.render(ExactColumnsReversed, theme(), payload, [], @limits)

      assert %{status: :failed, problems: problems} = read_back(rendered, payload)

      assert problems == [
               {:mismatch, :order, "steps/0/result"},
               {:mismatch, :order, "steps/1/result"},
               {:mismatch, :order, "steps/2/result"}
             ]
    end

    test "for a word that runs past its column into the next" do
      payload = steps([%{action: ["Open " <> @long], result: "Listed."} | tl(@rows)])
      {:ok, rendered} = exact(payload)

      assert %{status: :failed, problems: [{:overflow, :cell, "steps/0/action"}]} =
               read_back(rendered, payload)
    end

    test "for a word in the last column that runs past the text area" do
      payload = steps([%{action: ["Open"], result: "Listed " <> @long} | tl(@rows)])
      {:ok, rendered} = exact(payload)

      assert %{status: :failed, problems: [{:overflow, :cell, "steps/0/result"}]} =
               read_back(rendered, payload)
    end
  end

  test "the row rule passes an appended word that the cell rule fails" do
    source = fn result ->
      %{site: "Depot", visited_on: ~D[2026-01-02], checks: [%{item: "Doors", result: result}]}
    end

    {:ok, printed} =
      Payload.build(VisitSchema, source.("Pass today"), title: "Visit", locale: :en)

    {:ok, expected} = Payload.build(VisitSchema, source.("Pass"), title: "Visit", locale: :en)
    {:ok, rendered} = Render.render(Letter, theme(), printed, [], @limits)

    assert read_back(rendered, expected).status == :passed
  end

  describe "a row at a page break" do
    test "moves whole to the next page and reads back passed" do
      short = for i <- 1..34, do: %{action: ["Step #{i}"], result: "Done."}
      payload = steps(short ++ [%{action: [words(10)], result: words(10)}])
      {:ok, rendered} = exact(payload)

      marks =
        for edge <- ["start", "end"], key <- ["steps/33/action", "steps/34/action"], into: %{} do
          mark =
            Enum.find(
              rendered.marks,
              &(&1["value"]["key"] == key and &1["value"]["edge"] == edge)
            )

          {{key, edge}, {mark["page"], mark["y"]}}
        end

      pages = Map.new(marks, fn {at, {page, _y}} -> {at, page} end)

      assert pages == %{
               {"steps/33/action", "start"} => 1,
               {"steps/33/action", "end"} => 1,
               {"steps/34/action", "start"} => 2,
               {"steps/34/action", "end"} => 2
             }

      # The long row did not fit below the last row of page 1 (us-letter, 72pt margins).
      {_page, above} = marks[{"steps/33/action", "end"}]
      {_page, top} = marks[{"steps/34/action", "start"}]
      {_page, bottom} = marks[{"steps/34/action", "end"}]
      assert above + (bottom - top) > 792 - 72

      assert %{status: :passed, problems: [], checked: 71} = read_back(rendered, payload)
    end

    test "taller than a page is unmeasured, never passed or failed" do
      payload =
        steps([%{action: ["First"], result: "Done."}, %{action: [words(200)], result: "Short."}])

      {:ok, rendered} = exact(payload)

      assert %{status: :unmeasured, problems: [{:unmeasured, "cell", "steps/1/action"}]} =
               read_back(rendered, payload)
    end

    test "a cell whose end mark is on another page is unmeasured" do
      payload = steps(@rows)
      {:ok, rendered} = exact(payload)

      moved =
        Enum.map(rendered.marks, fn
          %{"value" => %{"kind" => "cell", "key" => "steps/1/result", "edge" => "end"}} = mark ->
            %{mark | "page" => mark["page"] + 1}

          mark ->
            mark
        end)

      assert %{status: :unmeasured, problems: [{:unmeasured, "cell", "steps/1/result"}]} =
               Verify.read_back(rendered.bytes, moved, payload, [], theme())
    end

    test "a missing cell mark is unmeasured" do
      payload = steps(@rows)
      {:ok, rendered} = exact(payload)
      marks = Enum.reject(rendered.marks, &(&1["value"]["key"] == "steps/2/action"))

      assert %{status: :unmeasured, problems: [{:unmeasured, "cell", "steps/2/action"}]} =
               Verify.read_back(rendered.bytes, marks, payload, [], theme())
    end
  end

  describe "strong runs" do
    test "render in bold and compare as the joined text" do
      payload = steps(@rows)
      {:ok, rendered} = exact(payload)
      {:ok, runs, _heights} = Text.runs(rendered.bytes)
      font = fn text -> Enum.find(runs, &(&1.text == text)).font end

      assert font.("Users") == "Carlito-Bold"
      assert font.("Deactivate") == "Carlito-Bold"
      assert font.("Open ") == "Carlito"
      assert font.("Confirm") == "Carlito"
      assert cells(rendered)["steps/0/action"] == "Open Users and choose the person leaving"

      assert hd(payload.tables["steps"])["action"] == [
               %{"text" => "Open ", "strong" => false},
               %{"text" => "Users", "strong" => true},
               %{"text" => " and choose the person leaving", "strong" => false}
             ]
    end

    test "a value of runs that is empty, blank or not runs is the wrong type" do
      for bad <- [[], [" ", {:strong, ""}], "text", [{:em, "x"}], [:x]] do
        assert {:error, [{:wrong_type, "steps[0].action"}]} =
                 Payload.build(StepsSchema, %{task: "T", steps: [%{action: bad, result: "r"}]},
                   title: "Steps",
                   locale: :en
                 )
      end
    end

    test "a stored document with runs re-renders to the same bytes" do
      payload = steps(@rows)
      {:ok, original} = exact(payload)
      stored = payload |> Payload.document([]) |> Jason.encode!() |> Jason.decode!()
      facts = payload.facts |> Jason.encode!() |> Jason.decode!()
      {:ok, restored} = Payload.from_document(stored, facts, StepsSchema)
      {:ok, again} = exact(restored)

      assert again.bytes == original.bytes
      assert read_back(again, restored).status == :passed
    end

    test "in a table read by the row rule are unmeasured" do
      payload = steps(@rows)
      {:ok, rendered} = Render.render(Letter, theme(), payload, [], @limits)

      assert %{status: :unmeasured, problems: [{:unmeasured, :table, "steps"}]} =
               read_back(rendered, payload)
    end
  end

  describe "what does not opt in is as it was" do
    # Each fixture's document id and digest, rendered at ash_paper 0126b9d before exact tables.
    @pinned [
      {"notice/en", "e30b4065648fb4ec7c06334ef65f054e",
       "b78044b985c54f9c4fc08ace3f345acfe396c9cd36ba2a84a2e6dae0ee9a3a54"},
      {"notice/fr", "68e046376ade5b08302b1aaa395d6190",
       "c2609872d23bd0d237a83dad9e331d9ea24317a20943baa55e1b52d858dd6ec3"},
      {"notice/en+clause", "46c1cb42cfe24e585b876ce3fe3b01ab",
       "d7c4e4c97e61ac778aa5ad05780be090163bc1ab2978679d6874ed68f0d42c26"},
      {"notice/serif", "0f412cefb4a5cd8cfbd93581594590ca",
       "1be2915dd1ceefc1fa019fdf0dc552999d19b2598fa2205171ff4111affa3421"},
      {"summary/3", "6e23741701a90067fa67e12de1a35629",
       "d26690c03468e0144abf1ae37df10422431be13854bf8eaca94d61b1d31cf858"},
      {"summary/120", "51713976804937770e23869c393985ba",
       "5a1495084cb6c3abf7dc12091598ebb36129aedff79fffde103e67e759728340"},
      {"visit/without-clauses", "6f4be49aa8f4ff6ceeaf1f0b5f562742",
       "9ab08a0d8061ee11ac8d236f12d47057f941f2fed373f104bcacd97ff9696036"}
    ]

    defp fixture("notice/en"), do: render(payload(), theme())
    defp fixture("notice/fr"), do: render(payload(NoticeSchema, notice(), :fr), theme())

    defp fixture("notice/en+clause"),
      do: render(payload(), theme(), [%{key: "c", text: "Pay within thirty days."}])

    defp fixture("notice/serif"), do: render(payload(), theme("Liberation Serif", "#7a1f1f"))
    defp fixture("summary/3"), do: render(payload(SummarySchema, summary(3)), theme())
    defp fixture("summary/120"), do: render(payload(SummarySchema, summary(120)), theme())

    defp fixture("visit/without-clauses") do
      {:ok, payload} =
        Payload.build(
          VisitSchema,
          %{
            site: "Depot",
            visited_on: ~D[2026-01-02],
            checks: [%{item: "Doors", result: "Pass"}]
          },
          title: "Visit",
          locale: :en
        )

      Render.render(AshPaper.Test.LetterWithoutClauses, theme(), payload, [], @limits)
    end

    test "every fixture's document id and bytes" do
      for {name, document_id, digest} <- @pinned do
        {:ok, rendered} = fixture(name)
        assert {name, rendered.document_id, rendered.digest} == {name, document_id, digest}
        assert rendered.pins == Render.pins()
      end
    end

    test "a layout that imports paper-exact.typ pins it; the lint accepts it and nothing else new" do
      {:ok, rendered} = exact(steps(@rows))
      pin = "paper_lib:paper-exact.typ"

      assert Map.delete(rendered.pins, pin) == Render.pins()

      assert rendered.pins[pin] ==
               AshPaper.Canonical.sha256(
                 File.read!(Application.app_dir(:ash_paper, "priv/typst/paper-exact.typ"))
               )

      assert Layout.lint(Layout.of(ExactLetter).source) == []
      assert Layout.lint(Layout.of(Letter).source) == []
      assert Layout.lint("#import \"other.typ\": *\n#paper-finish()") == ["imports other.typ"]
    end

    test "a table read by the row rule has no cell blocks" do
      {:ok, rendered} = fixture("summary/3")
      {:ok, read} = Verify.blocks(rendered.bytes, rendered.marks, theme())
      assert Enum.all?(read.order, &(not String.starts_with?(&1, "cell:")))
    end
  end
end
