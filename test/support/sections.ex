defmodule AshPaper.Test.Manual do
  @moduledoc false
  use AshPaper.Layout, key: :manual, version: 1, path: Path.expand("sections.typ", __DIR__)
end

defmodule AshPaper.Test.ManualWrongContents do
  @moduledoc false
  use AshPaper.Layout,
    key: :manual,
    version: 2,
    path: Path.expand("sections_wrong_contents.typ", __DIR__)
end

defmodule AshPaper.Test.ManualSkipOne do
  @moduledoc false
  use AshPaper.Layout,
    key: :manual,
    version: 3,
    path: Path.expand("sections_skip_one.typ", __DIR__)
end

defmodule AshPaper.Test.ManualSchema do
  @moduledoc false
  use AshPaper.Schema

  paper do
    key :manual
    version 1
    field :audience, :text, label: [en: "For", fr: "Pour"]

    section :chapters do
      heading([:title])
      field :goal, :text, label: [en: "Goal", fr: "But"]

      table :steps do
        field :action, :runs, label: [en: "Action", fr: "Action"]
        field :result, :text, label: [en: "Result", fr: "Résultat"]
      end
    end
  end
end

# The same key and version as ManualSchema, with one more field in its section.
defmodule AshPaper.Test.ManualSchemaReshaped do
  @moduledoc false
  use AshPaper.Schema

  paper do
    key :manual
    version 1
    field :audience, :text, label: [en: "For", fr: "Pour"]

    section :chapters do
      heading([:title])
      field :goal, :text, label: [en: "Goal", fr: "But"]
      field :owner, :text, label: [en: "Owner", fr: "Responsable"]

      table :steps do
        field :action, :runs, label: [en: "Action", fr: "Action"]
        field :result, :text, label: [en: "Result", fr: "Résultat"]
      end
    end
  end
end

defmodule AshPaper.Test.ManualSchemaBumped do
  @moduledoc false
  use AshPaper.Schema

  paper do
    key :manual
    version 2
    field :audience, :text, label: [en: "For", fr: "Pour"]

    section :chapters do
      heading([:title])
      field :goal, :text, label: [en: "Goal", fr: "But"]
      field :owner, :text, label: [en: "Owner", fr: "Responsable"]

      table :steps do
        field :action, :runs, label: [en: "Action", fr: "Action"]
        field :result, :text, label: [en: "Result", fr: "Résultat"]
      end
    end
  end
end

# A section over a resource's to-many relationship: its paths are checked at compile time.
defmodule AshPaper.Test.VendorContractsSchema do
  @moduledoc false
  use AshPaper.Schema

  paper do
    key :vendor_contracts
    version 1
    resource AshPaper.Test.Vendor
    field :name, :text, label: "Vendor"

    section :contracts do
      heading([:title])
      field :title, :text, label: "Title"
    end
  end
end
