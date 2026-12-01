# Layouts that print the exact table's cells out of their payload order, every cell marked.
defmodule AshPaper.Test.ExactRowsReversed do
  @moduledoc false
  use AshPaper.Layout,
    key: :exact_letter,
    version: 2,
    path: Path.expand("exact_rows_reversed.typ", __DIR__)
end

defmodule AshPaper.Test.ExactColumnsReversed do
  @moduledoc false
  use AshPaper.Layout,
    key: :exact_letter,
    version: 3,
    path: Path.expand("exact_columns_reversed.typ", __DIR__)
end
