defmodule AshPaper.Schema.Section do
  @moduledoc "A list of rows printed as repeated sections: each a heading over its own fields and tables."
  defstruct [:name, :path, :heading, :figures, fields: [], tables: [], __spark_metadata__: nil]

  @type t :: %__MODULE__{}
end
