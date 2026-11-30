defmodule AshPaper.Payload do
  @moduledoc """
  The values of one document, frozen. `fields` and `tables` are display strings, which let it
  be re-rendered; a table column of type `:runs` holds a list of runs instead, each
  `%{"text" => text, "strong" => boolean}`, from a source list of strings (plain) and
  `{:strong, string}`. `facts` are the same values typed, which let a later requirement be replayed.
  A required value that is absent is an error naming it, so a caller can ask for it.

  `sections` is nil unless the schema declares a `section`. Then it lists every row of every
  section in declaration order, each a map with string keys: its `"key"` (`"<section>/<index>"`,
  which names its blocks in read-back), its `"heading"`, and its `"fields"`, `"field_order"`,
  `"labels"`, `"tables"`, `"table_order"` and `"columns"`, shaped as the payload's own. Its facts
  are under `facts["sections"]`, each `%{"heading" => ..., "fields" => ..., "tables" => ...}`.

  A section that declares `figures` also holds `"figures"`, in its facts as well: a list of
  `%{"key", "digest", "raster", "alt", "width"}`, read from each row's list of maps with those
  keys as atoms. `key` names the figure within its section (letters, digits, `-` and `_`, unique
  in the row); `digest` is the lowercase hex SHA-256 of its PNG bytes and `raster` the hash of
  its pixels (`AshPaper.Raster.hash/1`); `alt` is its alternative text, not blank; `width` is the
  percentage of the text width it prints at, 1 to 100, and 100 when absent. A repeated key is
  `{:duplicate, path}`.
  """

  alias AshPaper.{Format, Schema}
  alias AshPaper.Schema.Field

  @enforce_keys [
    :title,
    :locale,
    :schema_key,
    :schema_version,
    :fields,
    :field_order,
    :labels,
    :tables,
    :table_order,
    :columns,
    :facts
  ]
  defstruct @enforce_keys ++ [sections: nil]

  @type t :: %__MODULE__{}
  @type problem ::
          {:missing | :not_loaded | :no_currency | :wrong_type | :duplicate, String.t()}

  @spec build(module(), map(), keyword()) :: {:ok, t()} | {:error, [problem()]}
  def build(schema, source, opts) do
    locale = Keyword.fetch!(opts, :locale)
    {fields, field_problems} = read_fields(Schema.fields(schema), source, locale, "")
    tables = Enum.map(Schema.tables(schema), &read_table(&1, source, locale, ""))
    sections = Enum.map(Schema.sections(schema), &read_section(&1, source, locale))

    case field_problems ++
           Enum.flat_map(tables, &elem(&1, 2)) ++ Enum.flat_map(sections, &elem(&1, 1)) do
      [] ->
        payload = assemble(schema, Keyword.fetch!(opts, :title), locale, fields, tables)
        {:ok, with_sections(payload, Enum.flat_map(sections, &elem(&1, 0)), schema)}

      problems ->
        {:error, problems}
    end
  end

  defp assemble(schema, title, locale, fields, tables) do
    %__MODULE__{
      title: title,
      locale: locale,
      schema_key: Schema.key(schema),
      schema_version: Schema.version(schema),
      fields: displays(fields),
      field_order: Enum.map(fields, &elem(&1, 0)),
      labels: labels(Schema.fields(schema), Schema.tables(schema), locale),
      tables: tables_display(tables),
      table_order: Enum.map(tables, &elem(&1, 0)),
      columns: columns(Schema.tables(schema)),
      facts: %{"fields" => facts(fields), "tables" => tables_facts(tables)}
    }
  end

  # A schema without a section leaves the payload exactly as it was before sections existed.
  defp with_sections(payload, rows, schema) do
    if Schema.sections(schema) == [] do
      payload
    else
      %{
        payload
        | sections: Enum.map(rows, &elem(&1, 0)),
          facts: Map.put(payload.facts, "sections", Enum.map(rows, &elem(&1, 1)))
      }
    end
  end

  defp labels(fields, tables, locale) do
    field_labels = for f <- fields, into: %{}, do: {name(f), label(f.label, locale)}

    column_labels =
      for t <- tables,
          c <- t.columns,
          into: %{},
          do: {"#{t.name}.#{c.name}", label(c.label, locale)}

    Map.merge(field_labels, column_labels)
  end

  defp columns(tables),
    do: for(t <- tables, into: %{}, do: {name(t), Enum.map(t.columns, &name/1)})

  defp displays(read), do: for({key, display, _fact} <- read, into: %{}, do: {key, display})
  defp facts(read), do: for({key, _display, fact} <- read, into: %{}, do: {key, fact})

  defp tables_display(tables),
    do: for({key, rows, _} <- tables, into: %{}, do: {key, Enum.map(rows, &rows_display/1)})

  defp tables_facts(tables),
    do: for({key, rows, _} <- tables, into: %{}, do: {key, Enum.map(rows, &rows_facts/1)})

  defp rows_display(row), do: for({key, display, _fact} <- row, into: %{}, do: {key, display})
  defp rows_facts(row), do: for({key, _display, fact} <- row, into: %{}, do: {key, fact})

  defp name(%{name: name}), do: Atom.to_string(name)

  defp label(label, _locale) when is_binary(label), do: label
  defp label(label, locale), do: Keyword.fetch!(label, locale)

  defp read_fields(fields, source, locale, prefix) do
    Enum.reduce(fields, {[], []}, fn field, {done, problems} ->
      case read_field(field, source, locale, prefix <> name(field)) do
        {:ok, triple} -> {done ++ [triple], problems}
        :absent -> {done, problems}
        {:error, problem} -> {done, problems ++ [problem]}
      end
    end)
  end

  defp read_field(%Field{} = field, source, locale, reported) do
    case fetch(source, field.path || [field.name]) do
      {:ok, nil} -> if field.required?, do: {:error, {:missing, reported}}, else: :absent
      {:ok, value} -> convert(field, value, source, locale, reported)
      :not_loaded -> {:error, {:not_loaded, reported}}
    end
  end

  defp read_table(table, source, locale, prefix) do
    key = name(table)

    case read_list(source, table.path || [table.name], prefix <> key) do
      {:ok, rows} ->
        results =
          rows
          |> Enum.with_index()
          |> Enum.map(fn {row, i} ->
            read_fields(table.columns, row, locale, "#{prefix}#{key}[#{i}].")
          end)

        {key, Enum.map(results, &elem(&1, 0)), Enum.flat_map(results, &elem(&1, 1))}

      {:error, problem} ->
        {key, [], [problem]}
    end
  end

  # Every row of a section, as `{payload section, its facts}`, with the problems of all of them.
  defp read_section(section, source, locale) do
    key = name(section)

    case read_list(source, section.path || [section.name], key) do
      {:ok, rows} ->
        results =
          rows |> Enum.with_index() |> Enum.map(&read_section_row(section, &1, locale))

        {Enum.map(results, &elem(&1, 0)), Enum.flat_map(results, &elem(&1, 1))}

      {:error, problem} ->
        {[], [problem]}
    end
  end

  defp read_section_row(section, {row, i}, locale) do
    prefix = "#{name(section)}[#{i}]."
    heading = read_heading(fetch(row, section.heading), prefix <> "heading")
    {fields, field_problems} = read_fields(section.fields, row, locale, prefix)
    tables = Enum.map(section.tables, &read_table(&1, row, locale, prefix))

    {figures, figure_problems} = read_figures(section.figures, row, prefix)

    problems =
      List.wrap(elem(heading, 1)) ++
        field_problems ++ Enum.flat_map(tables, &elem(&1, 2)) ++ figure_problems

    shown = %{
      "key" => "#{name(section)}/#{i}",
      "heading" => elem(heading, 0),
      "fields" => displays(fields),
      "field_order" => Enum.map(fields, &elem(&1, 0)),
      "labels" => labels(section.fields, section.tables, locale),
      "tables" => tables_display(tables),
      "table_order" => Enum.map(tables, &elem(&1, 0)),
      "columns" => columns(section.tables)
    }

    facts = %{
      "heading" => elem(heading, 0),
      "fields" => facts(fields),
      "tables" => tables_facts(tables)
    }

    {{with_figures(shown, figures), with_figures(facts, figures)}, problems}
  end

  # A section that declares no figures carries no figures key.
  defp with_figures(map, nil), do: map
  defp with_figures(map, figures), do: Map.put(map, "figures", figures)

  defp read_figures(nil, _row, _prefix), do: {nil, []}

  defp read_figures(path, row, prefix) do
    case read_list(row, path, prefix <> "figures") do
      {:ok, items} ->
        read =
          items
          |> Enum.with_index()
          |> Enum.map(fn {item, j} -> read_figure(item, "#{prefix}figures[#{j}].") end)

        figures = for {figure, []} <- read, do: figure
        {figures, Enum.flat_map(read, &elem(&1, 1)) ++ duplicate_keys(figures, items, prefix)}

      {:error, problem} ->
        {[], [problem]}
    end
  end

  @figure_key ~r/\A[A-Za-z0-9_-]+\z/
  @sha256 ~r/\A[0-9a-f]{64}\z/

  # A figure: `key` names it within its section; `digest` is the SHA-256 of its PNG bytes and
  # `raster` its pixels' hash (`AshPaper.Raster.hash/1`); `alt` is its alternative text; `width`
  # is the percentage of the text width it prints at (default 100).
  defp read_figure(item, reported) when is_map(item) do
    checks = [
      {"key", :key, &(is_binary(&1) and &1 =~ @figure_key)},
      {"digest", :digest, &(is_binary(&1) and &1 =~ @sha256)},
      {"raster", :raster, &(is_binary(&1) and &1 =~ @sha256)},
      {"alt", :alt, &(is_binary(&1) and String.trim(&1) != "")}
    ]

    read =
      for {name, key, valid?} <- checks do
        case Map.get(item, key) do
          nil ->
            {name, {:missing, reported <> name}}

          value ->
            if valid?.(value), do: {name, value}, else: {name, {:wrong_type, reported <> name}}
        end
      end

    width =
      case Map.get(item, :width, 100) do
        w when is_integer(w) and w in 1..100 -> {"width", w}
        _other -> {"width", {:wrong_type, reported <> "width"}}
      end

    {figure, problems} = Enum.split_with(read ++ [width], fn {_name, v} -> not is_tuple(v) end)
    {Map.new(figure), Enum.map(problems, &elem(&1, 1))}
  end

  defp read_figure(_item, reported),
    do: {%{}, [{:wrong_type, String.trim_trailing(reported, ".")}]}

  defp duplicate_keys(figures, items, prefix) do
    if length(figures) == length(items) do
      figures
      |> Enum.with_index()
      |> Enum.reject(fn {f, j} -> Enum.find_index(figures, &(&1["key"] == f["key"])) == j end)
      |> Enum.map(fn {_f, j} -> {:duplicate, "#{prefix}figures[#{j}].key"} end)
    else
      []
    end
  end

  defp read_heading({:ok, text}, reported) when is_binary(text) do
    if String.trim(text) == "", do: {nil, {:wrong_type, reported}}, else: {text, nil}
  end

  defp read_heading({:ok, nil}, reported), do: {nil, {:missing, reported}}
  defp read_heading({:ok, _other}, reported), do: {nil, {:wrong_type, reported}}
  defp read_heading(:not_loaded, reported), do: {nil, {:not_loaded, reported}}

  defp read_list(source, path, reported) do
    case fetch(source, path) do
      {:ok, rows} when is_list(rows) -> {:ok, rows}
      {:ok, nil} -> {:error, {:missing, reported}}
      {:ok, _other} -> {:error, {:wrong_type, reported}}
      :not_loaded -> {:error, {:not_loaded, reported}}
    end
  end

  defp fetch(source, path) do
    Enum.reduce_while(path, {:ok, source}, fn step, {:ok, current} ->
      case current do
        nil -> {:halt, {:ok, nil}}
        %{^step => %Ash.NotLoaded{}} -> {:halt, :not_loaded}
        %{^step => value} -> {:cont, {:ok, value}}
        %{} -> {:halt, {:ok, nil}}
      end
    end)
  end

  defp convert(%Field{type: :text}, value, _source, _locale, reported) do
    if is_binary(value) and String.trim(value) != "",
      do: {:ok, {last(reported), value, value}},
      else: {:error, {:wrong_type, reported}}
  end

  defp convert(%Field{type: :runs}, value, _source, _locale, reported) do
    case runs(value) do
      {:ok, runs} -> {:ok, {last(reported), runs, runs}}
      :error -> {:error, {:wrong_type, reported}}
    end
  end

  defp convert(%Field{type: :date}, %Date{} = date, _source, locale, reported),
    do: {:ok, {last(reported), Format.date(date, locale), Date.to_iso8601(date)}}

  defp convert(%Field{type: :integer}, value, _source, locale, reported) when is_integer(value),
    do: {:ok, {last(reported), Format.integer(value, locale), value}}

  defp convert(%Field{type: :money} = field, %Decimal{} = amount, source, locale, reported) do
    with {:ok, code} when is_binary(code) or (is_atom(code) and not is_nil(code)) <-
           fetch(source, field.currency || [:__no_currency_path__]),
         %Money{} = money <- Money.new(code, amount) do
      convert(field, money, source, locale, reported)
    else
      _absent_or_invalid -> {:error, {:no_currency, reported}}
    end
  end

  defp convert(%Field{type: :money}, %Money{} = money, _source, locale, reported) do
    case Format.money(money, locale) do
      {:ok, text} ->
        {:ok,
         {last(reported), text,
          %{
            "amount" => Decimal.to_string(money.amount, :normal),
            "currency" => Atom.to_string(money.currency)
          }}}

      {:error, _} ->
        {:error, {:wrong_type, reported}}
    end
  end

  defp convert(_field, _value, _source, _locale, reported), do: {:error, {:wrong_type, reported}}

  # A non-empty list of runs, each a string (plain) or `{:strong, string}`, whose joined text is
  # not blank.
  defp runs(value) when is_list(value) and value != [] do
    runs =
      Enum.map(value, fn
        text when is_binary(text) -> %{"text" => text, "strong" => false}
        {:strong, text} when is_binary(text) -> %{"text" => text, "strong" => true}
        _other -> nil
      end)

    if nil in runs or String.trim(Enum.map_join(runs, & &1["text"])) == "",
      do: :error,
      else: {:ok, runs}
  end

  defp runs(_value), do: :error

  defp last(reported), do: reported |> String.split(".") |> List.last()

  @doc "What Typst reads. It carries `sections` only when the payload has them."
  @spec document(t(), [map()]) :: map()
  def document(%__MODULE__{} = payload, clauses) do
    document = %{
      title: payload.title,
      locale: payload.locale,
      fields: payload.fields,
      field_order: payload.field_order,
      labels: payload.labels,
      tables: payload.tables,
      table_order: payload.table_order,
      columns: payload.columns,
      clauses: clauses
    }

    if payload.sections, do: Map.put(document, :sections, payload.sections), else: document
  end

  @document_parts [
    :title,
    :locale,
    :fields,
    :field_order,
    :labels,
    :tables,
    :table_order,
    :columns
  ]

  @doc """
  The payload back from what `document/2` produced and the payload's `facts`: the inverse a
  host needs to re-render a document it stored. The document's top-level keys may be atoms or
  strings, so a document stored as JSON reads back as well as one held in memory; a string
  locale must name an existing atom. `schema` supplies what the document does not carry (its
  key and version). The document's clauses are not part of the payload: read them with
  `document_clauses/1`. A document that carries no `sections` gives a payload without them.

  `{:error, {:incomplete, parts}}` names every part the document lacks.
  """
  @spec from_document(map(), map(), module()) ::
          {:ok, t()} | {:error, {:incomplete, [atom()]} | {:unknown_locale, term()}}
  def from_document(document, facts, schema) when is_map(document) and is_map(facts) do
    parts = for part <- @document_parts, into: %{}, do: {part, document_part(document, part)}

    case for {part, :error} <- parts, do: part do
      [] ->
        with {:ok, locale} <- stored_locale(elem(parts.locale, 1)) do
          values = for {part, {:ok, value}} <- parts, into: %{}, do: {part, value}

          sections =
            case document_part(document, :sections) do
              {:ok, sections} -> sections
              :error -> nil
            end

          {:ok,
           struct!(
             __MODULE__,
             Map.merge(values, %{
               locale: locale,
               schema_key: Schema.key(schema),
               schema_version: Schema.version(schema),
               facts: facts,
               sections: sections
             })
           )}
        end

      missing ->
        {:error, {:incomplete, Enum.filter(@document_parts, &(&1 in missing))}}
    end
  end

  @doc """
  The resolved clauses a document carries, as `AshPaper.Verify.read_back/5` and
  `AshPaper.Render.render/5` take them (`%{key:, text:}`), from a document whose keys are atoms
  or strings. A document without clauses carries none.
  """
  @spec document_clauses(map()) :: [%{key: String.t(), text: String.t()}]
  def document_clauses(document) when is_map(document) do
    case document_part(document, :clauses) do
      {:ok, clauses} when is_list(clauses) ->
        Enum.map(clauses, &%{key: stored(&1, :key), text: stored(&1, :text)})

      _none ->
        []
    end
  end

  defp document_part(document, part) do
    with :error <- Map.fetch(document, part), do: Map.fetch(document, Atom.to_string(part))
  end

  defp stored(map, key) do
    case document_part(map, key) do
      {:ok, value} -> value
      :error -> nil
    end
  end

  defp stored_locale(locale) when is_atom(locale) and locale not in [nil, true, false],
    do: {:ok, locale}

  defp stored_locale(locale) when is_binary(locale) do
    case stored_locale(String.to_existing_atom(locale)) do
      {:ok, atom} -> {:ok, atom}
      {:error, _} -> {:error, {:unknown_locale, locale}}
    end
  rescue
    ArgumentError -> {:error, {:unknown_locale, locale}}
  end

  defp stored_locale(locale), do: {:error, {:unknown_locale, locale}}
end
