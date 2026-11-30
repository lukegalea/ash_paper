defmodule AshPaper.Schema do
  @moduledoc """
  What a kind of document may state: named read paths, declared by the host and locked.

      defmodule MyApp.Paper.Renewal do
        use AshPaper.Schema

        paper do
          key :renewal
          version 1
          resource MyApp.Contract

          field :vendor, :text, path: [:vendor, :name], label: [en: "Vendor", fr: "Fournisseur"]
          field :fee, :money, label: "Fee"
        end
      end

  A `section` prints a list as repeated sections, each a heading over its own fields and tables,
  read from each row of the list:

      section :chapters do
        heading [:title]
        field :summary, :text, label: "Summary"

        table :steps do
          field :action, :runs, label: "Action"
        end
      end

  A section may also print figures: `figures [:shots]` reads, from each row, a list of figures
  (see `AshPaper.Payload` for their shape, and `AshPaper.Render` for their bytes).

  Paths are checked against `resource` at compile time. A plain-map source has no resource,
  so its paths are checked when the payload is built.
  """

  use Spark.Dsl, default_extensions: [extensions: [AshPaper.Schema.Dsl]]

  alias AshPaper.Schema.{Field, Section, Table}
  alias Spark.Dsl.Extension

  @spec key(module()) :: atom()
  def key(schema), do: Extension.get_opt(schema, [:paper], :key)

  @spec version(module()) :: pos_integer()
  def version(schema), do: Extension.get_opt(schema, [:paper], :version)

  @spec fields(module()) :: [Field.t()]
  def fields(schema),
    do: schema |> Extension.get_entities([:paper]) |> Enum.filter(&is_struct(&1, Field))

  @spec tables(module()) :: [Table.t()]
  def tables(schema),
    do: schema |> Extension.get_entities([:paper]) |> Enum.filter(&is_struct(&1, Table))

  @spec sections(module()) :: [Section.t()]
  def sections(schema),
    do: schema |> Extension.get_entities([:paper]) |> Enum.filter(&is_struct(&1, Section))

  @doc """
  A hash of everything the schema declares, for the lock. A schema that declares no section
  hashes as it did before sections existed.
  """
  @spec hash(module()) :: String.t()
  def hash(schema) do
    declared = %{
      key: key(schema),
      version: version(schema),
      resource: inspect(Extension.get_opt(schema, [:paper], :resource)),
      fields: Enum.map(fields(schema), &field_shape/1),
      tables: Enum.map(tables(schema), &table_shape/1)
    }

    case sections(schema) do
      [] ->
        AshPaper.Canonical.hash(declared)

      sections ->
        AshPaper.Canonical.hash(
          Map.put(declared, :sections, Enum.map(sections, &section_shape/1))
        )
    end
  end

  # A section without figures hashes as it did before figures existed.
  defp section_shape(%Section{} = s) do
    shape = %{
      name: s.name,
      path: s.path,
      heading: s.heading,
      fields: Enum.map(s.fields, &field_shape/1),
      tables: Enum.map(s.tables, &table_shape/1)
    }

    if s.figures, do: Map.put(shape, :figures, s.figures), else: shape
  end

  defp table_shape(%Table{} = t),
    do: %{name: t.name, path: t.path, columns: Enum.map(t.columns, &field_shape/1)}

  defp field_shape(%Field{} = f),
    do: %{
      name: f.name,
      type: f.type,
      path: f.path,
      currency: f.currency,
      required: f.required?,
      label: label_shape(f.label)
    }

  defp label_shape(label) when is_binary(label), do: label
  defp label_shape(label), do: Map.new(label)
end
