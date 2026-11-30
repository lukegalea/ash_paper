defmodule AshPaper.Test.ExactLetter do
  @moduledoc false
  use AshPaper.Layout, key: :exact_letter, version: 1, path: Path.expand("exact.typ", __DIR__)
end

defmodule AshPaper.Test.StepsSchema do
  @moduledoc false
  use AshPaper.Schema

  paper do
    key :steps
    version 1
    field :task, :text, label: [en: "Task", fr: "Tâche"]

    table :steps do
      field :action, :runs, label: [en: "Action", fr: "Action"]
      field :result, :text, label: [en: "Result", fr: "Résultat"]
    end
  end
end
