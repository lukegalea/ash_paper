defmodule AshPaper.SectionsTest do
  use ExUnit.Case, async: true

  import AshPaper.Test.Build, only: [theme: 0, payload: 0, payload: 2, summary: 1]

  alias AshPaper.{Layout, Lock, Payload, Render, Schema, Snapshot, Verify}
  alias AshPaper.Pdf.Text

  alias AshPaper.Test.{
    ExactLetter,
    Letter,
    Manual,
    ManualSchema,
    ManualSkipOne,
    ManualWrongContents,
    NoticeSchema,
    StepsSchema,
    SummarySchema,
    VisitSchema
  }

  @limits [max_pages: 40, timeout_ms: 30_000, isolate?: false]

  defp words(n), do: "the account stays readable" |> List.duplicate(n) |> Enum.join(" ")

  defp chapter(i) do
    %{
      title: "Chapter #{i}: how to do thing #{i}",
      goal: "Do thing #{i}.",
      steps:
        for j <- 1..(rem(i, 3) + 2) do
          %{
            action: ["Open ", {:strong, "Item #{j}"}, " " <> words(rem(j, 3))],
            result: "Done #{j}."
          }
        end
    }
  end

  defp manual(chapters, locale \\ :en) do
    {:ok, payload} =
      Payload.build(ManualSchema, %{audience: "Administrators", chapters: chapters},
        title: "Manual",
        locale: locale
      )

    payload
  end

  defp chapters(n), do: Enum.map(1..n, &chapter/1)

  defp render(payload, layout \\ Manual), do: Render.render(layout, theme(), payload, [], @limits)

  defp read_back(rendered, payload),
    do: Verify.read_back(rendered.bytes, rendered.marks, payload, [], theme())

  defp read(rendered) do
    {:ok, read} = Verify.blocks(rendered.bytes, rendered.marks, theme())
    read
  end

  defp mark(rendered, kind, key, edge),
    do:
      Enum.find(rendered.marks, &(&1["value"] == %{"kind" => kind, "key" => key, "edge" => edge}))

  describe "sections read back passed" do
    test "two sections, with their headings, contents entries and bookmarks" do
      payload = manual(chapters(2))
      {:ok, rendered} = render(payload)

      assert %{status: :passed, problems: []} = read_back(rendered, payload)

      read = read(rendered)
      assert read.blocks["heading:chapters/1"].text == "Chapter 2: how to do thing 2"
      assert read.blocks["contents:chapters/1"].text == "Chapter 2: how to do thing 2 1"
      assert read.blocks["field:chapters/1/goal"].text == "Goal: Do thing 2."

      assert read.blocks["cell:chapters/1/steps/0/action"].text ==
               "Open Item 1 the account stays readable"

      assert Text.outline(rendered.bytes) ==
               {:ok, ["Chapter 1: how to do thing 1", "Chapter 2: how to do thing 2"]}
    end

    test "twelve sections over several pages, each contents entry giving its heading's page" do
      payload = manual(chapters(12))
      {:ok, rendered} = render(payload)

      assert rendered.page_count > 2
      assert %{status: :passed, problems: [], checked: checked} = read_back(rendered, payload)
      assert checked > 12 * 4

      read = read(rendered)

      pages =
        for i <- 0..11 do
          page = mark(rendered, "heading", "chapters/#{i}", "start")["page"]
          assert String.ends_with?(read.blocks["contents:chapters/#{i}"].text, " #{page}")
          page
        end

      assert Enum.uniq(pages) == Enum.to_list(1..rendered.page_count)
      assert {:ok, titles} = Text.outline(rendered.bytes)
      assert titles == Enum.map(1..12, &"Chapter #{&1}: how to do thing #{&1}")
    end

    test "in French, whose bookmarks are UTF-16" do
      payload =
        manual(
          [
            %{
              title: "Désactiver l’accès d’un utilisateur",
              goal: "Retirer l'accès d’office.",
              steps: [%{action: ["Ouvrez le ", {:strong, "fichier officiel"}], result: "Ouvert."}]
            },
            %{
              title: "Créer une équipe",
              goal: "Une équipe nommée.",
              steps: [%{action: ["Choisissez ", {:strong, "Créer"}], result: "L’équipe existe."}]
            }
          ],
          :fr
        )

      {:ok, rendered} = render(payload)

      assert %{status: :passed, problems: []} = read_back(rendered, payload)

      assert Text.outline(rendered.bytes) ==
               {:ok, ["Désactiver l’accès d’un utilisateur", "Créer une équipe"]}
    end

    test "a heading at a page break moves to the next page with its marks" do
      # 26 rows and 9 padding words leave the second heading last on page 1; 27 and 6 push it,
      # with what follows it, to the top of page 2.
      for {rows, pad, page} <- [{26, 9, 1}, {27, 6, 2}] do
        payload =
          manual([
            %{
              title: "First chapter",
              goal: "Pad " <> words(pad),
              steps: for(j <- 1..rows, do: %{action: ["Step #{j}"], result: "Done."})
            },
            %{
              title: "Second chapter",
              goal: "Second goal.",
              steps: [%{action: ["One"], result: "Done."}]
            }
          ])

        {:ok, rendered} = render(payload)

        assert {page, page, page} ==
                 {mark(rendered, "heading", "chapters/1", "start")["page"],
                  mark(rendered, "heading", "chapters/1", "end")["page"],
                  mark(rendered, "field", "chapters/1/goal", "start")["page"]}

        assert read(rendered).blocks["contents:chapters/1"].text == "Second chapter #{page}"
        assert %{status: :passed, problems: []} = read_back(rendered, payload)
      end
    end

    test "a layout without a contents list is read without one" do
      layout =
        Layout.compile!(:manual_plain, 1, """
        #import "paper.typ": *
        #import "paper-sections.typ": paper-sections
        #show: paper-setup
        #paper-title()
        #paper-fields()
        #paper-sections()
        #paper-finish()
        """)

      payload = manual(chapters(2))
      {:ok, rendered} = Render.render(layout, theme(), payload, [], @limits)

      assert %{status: :passed, problems: []} = read_back(rendered, payload)
      refute Enum.any?(read(rendered).order, &String.starts_with?(&1, "contents:"))
    end
  end

  describe "sections fail, naming the block" do
    test "for two swapped headings" do
      [first, second | rest] = chapters(3)
      payload = manual([first, second | rest])

      {:ok, rendered} =
        render(manual([%{first | title: second.title}, %{second | title: first.title} | rest]))

      assert %{status: :failed, problems: problems} = read_back(rendered, payload)

      assert problems == [
               {:mismatch, :heading, "chapters/0"},
               {:mismatch, :contents, "chapters/0"},
               {:mismatch, :heading, "chapters/1"},
               {:mismatch, :contents, "chapters/1"},
               {:mismatch, :bookmark, "chapters/0"},
               {:mismatch, :bookmark, "chapters/1"}
             ]
    end

    test "for a section the layout does not print" do
      payload = manual(chapters(3))
      {:ok, rendered} = render(payload, ManualSkipOne)

      assert %{status: :failed, problems: problems} = read_back(rendered, payload)

      assert problems == [
               {:mismatch, :section, "chapters/1"},
               {:mismatch, :bookmark, "chapters/1"},
               {:mismatch, :bookmark, "chapters/2"}
             ]
    end

    test "for a section dropped from what was printed" do
      payload = manual(chapters(3))
      {:ok, rendered} = render(manual(chapters(2)))

      assert %{status: :failed, problems: problems} = read_back(rendered, payload)

      assert problems == [
               {:mismatch, :section, "chapters/2"},
               {:mismatch, :bookmark, "chapters/2"}
             ]
    end

    test "for a contents entry with the wrong page" do
      payload = manual(chapters(2))
      {:ok, rendered} = render(payload, ManualWrongContents)

      assert read(rendered).blocks["contents:chapters/0"].text =~ ~r/ 2$/

      assert %{status: :failed, problems: problems} = read_back(rendered, payload)

      assert problems == [
               {:mismatch, :contents, "chapters/0"},
               {:mismatch, :contents, "chapters/1"}
             ]
    end

    test "for a bookmark that names the wrong heading" do
      payload = manual(chapters(2))
      {:ok, rendered} = render(payload)
      assert read_back(rendered, payload).status == :passed

      bytes =
        tamper_title(
          rendered.bytes,
          "Chapter 2: how to do thing 2",
          "Chapter 9: how to do thing 2"
        )

      assert %{status: :failed, problems: [{:mismatch, :bookmark, "chapters/1"}]} =
               Verify.read_back(bytes, rendered.marks, payload, [], theme())
    end

    test "for a bookmark past the last section" do
      payload = manual(chapters(2))
      {:ok, rendered} = render(manual(chapters(3)))

      tampered = %{payload | sections: Enum.take(payload.sections, 2)}

      assert %{status: :failed, problems: [{:mismatch, :bookmark, "outline/2"}]} =
               read_back(rendered, tampered)
    end
  end

  describe "a contents entry" do
    setup do
      payload = manual(chapters(2))
      {:ok, rendered} = render(payload)
      %{payload: payload, rendered: rendered}
    end

    test "missing for a printed section fails", %{payload: payload, rendered: rendered} do
      marks =
        Enum.reject(
          rendered.marks,
          &(&1["value"]["kind"] == "contents" and &1["value"]["key"] == "chapters/1")
        )

      assert %{status: :failed, problems: [{:mismatch, :contents, "chapters/1"}]} =
               Verify.read_back(rendered.bytes, marks, payload, [], theme())
    end

    test "without its page mark is unmeasured", %{payload: payload, rendered: rendered} do
      marks =
        Enum.reject(
          rendered.marks,
          &(&1["value"] == %{"kind" => "contents", "key" => "chapters/0", "edge" => "page"})
        )

      assert %{status: :unmeasured, problems: [{:unmeasured, "contents", "chapters/0"}]} =
               Verify.read_back(rendered.bytes, marks, payload, [], theme())
    end
  end

  describe "what read-back cannot measure in a section is unmeasured" do
    test "an outline whose title it cannot decode" do
      payload = manual(chapters(2))
      {:ok, rendered} = render(payload)

      bytes =
        tamper_title(
          rendered.bytes,
          "Chapter 2: how to do thing 2",
          "Chapter 2: how to do thing \x80"
        )

      assert {:error, {:unreadable, :undecoded_title}} = Text.outline(bytes)

      assert %{status: :unmeasured, problems: [{:unmeasured, "bookmark", "outline"}]} =
               Verify.read_back(bytes, rendered.marks, payload, [], theme())
    end

    test "a heading whose marks are on two pages" do
      payload = manual(chapters(2))
      {:ok, rendered} = render(payload)

      moved =
        Enum.map(rendered.marks, fn
          %{"value" => %{"kind" => "heading", "key" => "chapters/1", "edge" => "end"}} = mark ->
            %{mark | "page" => mark["page"] + 1}

          mark ->
            mark
        end)

      assert %{status: :unmeasured, problems: [{:unmeasured, "heading", "chapters/1"}]} =
               Verify.read_back(rendered.bytes, moved, payload, [], theme())
    end
  end

  describe "a section's fields and tables read back as at the top level" do
    setup do
      %{payload: manual(chapters(2))}
    end

    test "a field", %{payload: payload} do
      [first, second] = chapters(2)
      {:ok, rendered} = render(manual([first, %{second | goal: "Do another thing."}]))

      assert %{status: :failed, problems: [{:mismatch, :field, "chapters/1/goal"}]} =
               read_back(rendered, payload)
    end

    test "a field whose word runs past the text area", %{payload: payload} do
      [first, second] = chapters(2)
      long = %{second | goal: "Open " <> String.duplicate("x", 140)}
      printed = manual([first, long])
      {:ok, rendered} = render(printed)

      assert %{status: :failed, problems: [{:overflow, :field, "chapters/1/goal"}]} =
               read_back(rendered, printed)

      assert read_back(rendered, payload).problems == [
               {:mismatch, :field, "chapters/1/goal"},
               {:overflow, :field, "chapters/1/goal"}
             ]
    end

    test "a heading whose word runs past the text area" do
      [first, second] = chapters(2)
      printed = manual([first, %{second | title: "Open " <> String.duplicate("x", 140)}])
      {:ok, rendered} = render(printed)

      assert %{status: :failed, problems: problems} = read_back(rendered, printed)
      assert {:overflow, :heading, "chapters/1"} in problems
    end

    test "an exact cell, to the word", %{payload: payload} do
      [first, second] = chapters(2)
      [step | steps] = second.steps

      {:ok, rendered} =
        render(
          manual([first, %{second | steps: [%{step | result: step.result <> " Today"} | steps]}])
        )

      assert %{status: :failed, problems: [{:mismatch, :cell, "chapters/1/steps/0/result"}]} =
               read_back(rendered, payload)
    end

    test "strong runs print in bold", %{payload: payload} do
      {:ok, rendered} = render(payload)
      {:ok, runs, _heights} = Text.runs(rendered.bytes)

      assert Enum.find(runs, &(&1.text == "Item 1")).font == "Carlito-Bold"
      assert Enum.find(runs, &(&1.text == "Open ")).font == "Carlito"
    end

    test "a table whose rows are not all printed is unmeasured", %{payload: payload} do
      {:ok, rendered} = render(payload)
      [first, second] = payload.sections
      extra = %{"action" => [%{"text" => "More", "strong" => false}], "result" => "Done."}
      longer = put_in(second, ["tables", "steps"], second["tables"]["steps"] ++ [extra])

      assert %{status: :unmeasured, problems: [{:unmeasured, :table, "chapters/1/steps"}]} =
               read_back(rendered, %{payload | sections: [first, longer]})
    end
  end

  describe "the payload" do
    test "holds each section's heading, fields and tables shaped as the top level's" do
      payload = manual(chapters(2))
      [first, _second] = payload.sections

      assert first["key"] == "chapters/0"
      assert first["heading"] == "Chapter 1: how to do thing 1"
      assert first["fields"] == %{"goal" => "Do thing 1."}
      assert first["field_order"] == ["goal"]

      assert first["labels"] == %{
               "goal" => "Goal",
               "steps.action" => "Action",
               "steps.result" => "Result"
             }

      assert first["table_order"] == ["steps"]
      assert first["columns"] == %{"steps" => ["action", "result"]}
      assert hd(first["tables"]["steps"])["result"] == "Done 1."

      assert [
               %{
                 "heading" => "Chapter 1: how to do thing 1",
                 "fields" => %{"goal" => "Do thing 1."}
               }
               | _
             ] =
               payload.facts["sections"]

      assert Payload.document(payload, []).sections == payload.sections
    end

    test "an empty list is no sections, and still a document" do
      payload = manual([])
      assert payload.sections == []
      assert Payload.document(payload, []).sections == []

      {:ok, rendered} = render(payload)
      assert %{status: :passed, problems: [], checked: 1} = read_back(rendered, payload)
    end

    test "names a missing or wrong value by its section row" do
      build = fn chapters ->
        Payload.build(ManualSchema, %{audience: "A", chapters: chapters}, title: "M", locale: :en)
      end

      [one, two] = chapters(2)

      assert {:error, [{:missing, "chapters[1].heading"}]} =
               build.([one, Map.delete(two, :title)])

      assert {:error, [{:wrong_type, "chapters[0].heading"}]} = build.([%{one | title: " "}, two])
      assert {:error, [{:missing, "chapters[0].goal"}]} = build.([Map.delete(one, :goal), two])
      assert {:error, [{:missing, "chapters[1].steps"}]} = build.([one, Map.delete(two, :steps)])

      assert {:error, [{:wrong_type, "chapters[0].steps[1].action"}]} =
               build.([%{one | steps: [hd(one.steps), %{action: [], result: "r"}]}, two])

      assert {:error, [{:missing, "chapters"}]} =
               Payload.build(ManualSchema, %{audience: "A"}, title: "M", locale: :en)

      assert {:error, [{:wrong_type, "chapters"}]} = build.("not a list")
    end

    test "a stored document with sections re-renders to the same bytes" do
      payload = manual(chapters(3))
      {:ok, original} = render(payload)
      stored = payload |> Payload.document([]) |> Jason.encode!() |> Jason.decode!()
      facts = payload.facts |> Jason.encode!() |> Jason.decode!()
      {:ok, restored} = Payload.from_document(stored, facts, ManualSchema)
      {:ok, again} = render(restored)

      assert restored.sections == payload.sections
      assert again.bytes == original.bytes
      assert read_back(again, restored).status == :passed
    end
  end

  describe "what declares no section is as it was" do
    # Recorded at ash_paper a90c0ba, before sections.
    @schema_hashes [
      {NoticeSchema, "ee092f0f5e87c13d97f378d7ad389ad65e41d5499faf08c03f4aa5dece37127f"},
      {SummarySchema, "9485b31f60f2ae25d91d666eb5bc6635c22ba9d32836885acdceaed1e0e360a2"},
      {VisitSchema, "00911f894f40990cd8cc1b9c45b9f550634dab57388a190b196cb25e6c9de4b8"},
      {StepsSchema, "195f95c87864baa32a14a18ce12289e9c724ea588a6d353003dba96dc85e9d56"},
      {AshPaper.Test.ContractSchema,
       "0cd3bddee445d9b5a1216a6a8fbce21b7c728fdd23762e0dc4b11dff2f9254f6"}
    ]

    @key String.duplicate("k", 32)

    @steps [
      %{
        action: ["Open ", {:strong, "Users"}, " and choose the person leaving"],
        result: "Listed."
      },
      %{action: ["Choose ", {:strong, "Deactivate"}], result: "A confirmation opens."},
      %{action: ["Confirm"], result: "The account is inactive."}
    ]

    defp steps_payload do
      {:ok, payload} =
        Payload.build(StepsSchema, %{task: "Offboarding", steps: @steps},
          title: "Steps",
          locale: :en
        )

      payload
    end

    test "every schema's hash" do
      for {schema, hash} <- @schema_hashes do
        assert {schema, Schema.hash(schema)} == {schema, hash}
        assert Schema.sections(schema) == []
      end
    end

    test "the document Typst reads has no sections key, and the payload no sections" do
      for payload <- [payload(), payload(SummarySchema, summary(3)), steps_payload()] do
        assert payload.sections == nil
        assert Map.keys(payload.facts) |> Enum.sort() == ["fields", "tables"]

        assert payload |> Payload.document([]) |> Map.keys() |> Enum.sort() ==
                 [
                   :clauses,
                   :columns,
                   :field_order,
                   :fields,
                   :labels,
                   :locale,
                   :table_order,
                   :tables,
                   :title
                 ]
      end
    end

    test "the keyed payload hash" do
      assert Snapshot.payload_hash(@key, payload()) ==
               "6a15b8833f9e6888408230b0821f69044cc80e6c8a7c9c4061a0e22af1be0854"

      assert Snapshot.payload_hash(@key, payload(SummarySchema, summary(3))) ==
               "e67ecb7b6615628a1bb4993d696b9ad07bd1f8336335ccd54735f033945c75a8"

      assert Snapshot.payload_hash(@key, steps_payload()) ==
               "49155707119a49b57c98ebb9b653dec48e9c6ecf0e6103bdd518986993715f6f"
    end

    test "an exact table's document id and bytes" do
      {:ok, rendered} = Render.render(ExactLetter, theme(), steps_payload(), [], @limits)

      assert {rendered.document_id, rendered.digest} ==
               {"3cbafa1f2c0cad72a9b5132669f4ae53",
                "65fffc13b811d4eabde69079eae1efbd0d614b161cf30a8b0fe7feecd2b5f520"}
    end

    test "a layout pins the opt-in files it imports, and the files they import" do
      assert Layout.opt_in_files(Layout.of(Letter)) == []
      assert Layout.opt_in_files(Layout.of(ExactLetter)) == ["paper-exact.typ"]
      assert Layout.opt_in_files(Layout.of(Manual)) == ["paper-exact.typ", "paper-sections.typ"]

      {:ok, rendered} = render(manual(chapters(1)))

      assert Map.drop(rendered.pins, ["paper_lib:paper-exact.typ", "paper_lib:paper-sections.typ"]) ==
               Render.pins()

      assert rendered.pins["paper_lib:paper-sections.typ"] ==
               AshPaper.Canonical.sha256(
                 File.read!(Application.app_dir(:ash_paper, "priv/typst/paper-sections.typ"))
               )

      assert Layout.lint(Layout.of(Manual).source) == []
    end
  end

  describe "read paths" do
    defp verify(module), do: AshPaper.Schema.Verifiers.ReadPaths.verify(module.spark_dsl_config())
    defp compile_quietly(fun), do: ExUnit.CaptureIO.capture_io(:stderr, fun)

    test "a section over a resource's to-many relationship is checked from its rows" do
      assert verify(AshPaper.Test.VendorContractsSchema) == :ok
      assert Lock.path_problems([AshPaper.Test.VendorContractsSchema]) == []
    end

    test "refuses a heading or field path its rows do not have, a to-one list and a name twice" do
      compile_quietly(fn ->
        defmodule BadSection do
          use AshPaper.Schema

          paper do
            key :bad_section
            version 1
            resource AshPaper.Test.Vendor

            section :contracts do
              heading([:nope])
              field :title, :text, label: "Title"
              field :title, :text, label: "Again"
              field :missing, :text, label: "Missing"
            end
          end
        end

        defmodule BadSectionList do
          use AshPaper.Schema

          paper do
            key :bad_list
            version 1
            resource AshPaper.Test.Contract

            section :vendor do
              heading([:name])
            end
          end
        end
      end)

      assert {:error, %{message: message}} = verify(__MODULE__.BadSection)
      assert message =~ "contracts: title is declared twice"
      assert message =~ "contracts: heading: nope is not a field"
      assert message =~ "contracts: missing: missing is not a field"

      assert {:error, %{message: message}} = verify(__MODULE__.BadSectionList)
      assert message =~ "vendor: vendor does not hold many rows"
    end
  end

  # The same number of bytes, so every offset in the file still holds.
  defp tamper_title(bytes, from, to) do
    from = "/Title(" <> from <> ")"
    to = "/Title(" <> to <> ")"
    assert byte_size(from) == byte_size(to)
    assert [_before, _after] = :binary.split(bytes, from, [:global])
    :binary.replace(bytes, from, to)
  end
end
