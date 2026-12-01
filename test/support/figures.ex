defmodule AshPaper.Test.Figures do
  @moduledoc false
  use AshPaper.Layout, key: :figures, version: 1, path: Path.expand("figures.typ", __DIR__)
end

defmodule AshPaper.Test.FiguresSchema do
  @moduledoc false
  use AshPaper.Schema

  paper do
    key :figures
    version 1

    section :chapters do
      heading([:title])
      field :goal, :text, label: [en: "Goal", fr: "But"]
      figures([:shots])
    end
  end
end

defmodule AshPaper.Test.FiguresTwice do
  @moduledoc false
  use AshPaper.Layout, key: :figures, version: 2, path: Path.expand("figures_twice.typ", __DIR__)
end
