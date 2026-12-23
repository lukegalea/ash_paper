# AshPaper

<!-- package-card:overview:start -->

PDF documents from Ash data: declare what a document may state, render it to the same bytes each time, and read the PDF back against the data.

- **Status:** early. 0.1.0-dev, git only. The API may change.
- **On the [spectrum](https://github.com/lukegalea/ash_enterprise/blob/main/docs/manifesto/08-models-observe-declarations-decide.md#the-spectrum):** a rule, a decision table or a constraint. What a document may state is declared and locked, and read-back never counts an unmeasured block as passed. No model takes part.
- **Where it fits:** [the domain map](https://github.com/lukegalea/ash_enterprise/blob/main/docs/DOMAIN-MAP.md).

<!-- package-card:overview:end -->

## The idea in thirty seconds

A schema names what a document may state:

```elixir
defmodule MyApp.Paper.Notice do
  use AshPaper.Schema

  paper do
    key :notice
    version 1
    field :vendor, :text, label: [en: "Vendor", fr: "Fournisseur"]
    field :renews_on, :date, label: [en: "Renews on", fr: "Renouvellement le"]
    field :fee, :money, label: [en: "Fee", fr: "Frais"]
  end
end
```

A layout is Typst source your application owns:

```typst
#import "paper.typ": *
#show: paper-setup
#paper-title()
#paper-fields()
#paper-finish()
```

```elixir
defmodule MyApp.Paper.Letter do
  use AshPaper.Layout, key: :letter, version: 1, path: Path.expand("letter.typ", __DIR__)
end
```

Build the payload from your data, render it, and keep the bytes. `theme` is an `AshPaper.Theme` of typed tokens:

```elixir
source = %{vendor: "Northwind Elevators", renews_on: ~D[2027-03-01], fee: Money.new!(:CAD, "4575.50")}

{:ok, payload} =
  AshPaper.Payload.build(MyApp.Paper.Notice, source, title: "Renewal notice", locale: :en)

{:ok, %AshPaper.Render.Rendered{bytes: pdf}} =
  AshPaper.Render.render(MyApp.Paper.Letter, theme, payload, [], max_pages: 20, timeout_ms: 30_000)
```

The stored bytes are the record. A render is pure given its pins, so the same inputs give the same bytes. After
rendering, `AshPaper.Verify` reads the PDF back and marks each labelled block `:passed`, `:failed` or `:unmeasured`.

## The axes

- **Schema**: a Spark DSL naming the read paths a document may use (`field`, `table`, `section`). Verified against
  the source resource.
- **Layout**: host-owned Typst source. It is linted and locked by hash. It imports the kernel's `paper.typ`, and
  may import its opt-in `paper-exact.typ`, `paper-sections.typ` and `paper-figures.typ`.
- **Theme**: typed tokens (fonts, colours, sizes). Never Typst. Optional look tokens (text and muted colours,
  heading size, baseline-to-baseline line spacing, paragraph spacing, a title rule, table rules and header) let
  a theme be hand-authored from measurements of a real document; a theme that sets none of them hashes and lays
  out exactly as before. See `AshPaper.Theme`.
- **Clause**: wording as literal runs plus typed holes, per locale.

## Money and determinism

Every amount carries its ISO currency code. Amounts are never rounded, and formatting has a strict inverse, so what
is printed parses back to the value that was given.

Fonts are vendored (`priv/fonts`), system fonts are ignored, the Typst engine version is pinned, and the PDF
`document_id` is derived from the layout, theme, document and pins. Page and time limits are required, and any compiler
warning fails the render.

## Installation

Not on Hex, and there is no tagged release. Pin a commit:

```elixir
{:ash_paper, github: "lukegalea/ash_paper", ref: "e9abea2021d551b23b0cc74d6def1e87f08a4fa6"}
```

It needs Elixir 1.20 or later; CI runs Elixir 1.20.4 on OTP 27.3.4. It needs no database of its own. It pins
`ash_typst` to 0.6.1 and `ash_open_lineage` to one commit, so an application that declares
`ash_open_lineage` differently, or uses `ash_planning`, which declares it without a commit, needs its own
`ash_open_lineage` entry with `override: true`. `ash_journeys` and `ash_acceptance` pin an older `ash_paper` commit:
with either of them, add `override: true` to the entry above.

## Works with

<!-- package-card:works-with:start -->

| With | You get | How it arrives | Where they join |
|---|---|---|---|
| `ash_typst` | The Typst engine that turns a layout into PDF bytes. | required dependency | [code](lib/ash_paper/render.ex) |
| `ex_money` | Amounts that carry their ISO currency code and print without rounding. | required dependency | [code](lib/ash_paper/format.ex) |
| `ash_open_lineage` | A snapshot of hashes and references for what produced each document. | required dependency | [code](lib/ash_paper/snapshot.ex) |
| `ash_planning` | A record over time of which schema, layout and theme each document kind used. | joined by the host, or by the other package | [code](lib/ash_paper/binding.ex) |
| `ash_journeys` | Journey manuals rendered as PDFs. | joined by the host, or by the other package | [code](lib/ash_paper/render.ex) |
| `ash_acceptance` | Ceremony packets rendered as read-back-verified PDFs. | joined by the host, or by the other package | [code](lib/ash_paper/render.ex) |
| `ash_cloak` | A host can encrypt the payload, facts and hash key on a render record. | development and tests | [code](lib/ash_paper/fragment/run.ex) |

<!-- package-card:works-with:end -->

## What it adds

<!-- package-card:surfaces:start -->

| Surface | Kind |
|---|---|
| [`use AshPaper.Schema`](lib/ash_paper/schema/dsl.ex) | DSL: the read paths a document may use |
| [`use AshPaper.Layout`](lib/ash_paper/layout.ex) | host-owned Typst source, linted and hashed |
| [`AshPaper.Theme`, `AshPaper.Clause`](lib/ash_paper/theme.ex) | typed look tokens; wording with typed holes per locale |
| [`AshPaper.Render.render/5`](lib/ash_paper/render.ex) | function: payload to PDF bytes |
| [`AshPaper.Verify`](lib/ash_paper/verify.ex) | reads the PDF back against the payload |
| [`AshPaper.Compare`](lib/ash_paper/compare.ex) | what a change would do to documents already rendered |
| [`AshPaper.Fragment.Run`](lib/ash_paper/fragment/run.ex) | fragment: one render and its read-back status |
| [`mix paper.lock`](lib/mix/tasks/paper.lock.ex) | locks schema and layout hashes; `--check` fails on drift |
| [`mix paper.impact`](lib/mix/tasks/paper.impact.ex) | the block-by-block diff of a layout change over samples |

<!-- package-card:surfaces:end -->

## See it working

<!-- package-card:journeys:start -->

A worked example that CI runs: [`test/render_test.exs`](test/render_test.exs).

<!-- package-card:journeys:end -->

## What it does not do

<!-- package-card:limits:start -->

- The API may change, and nothing is published to Hex.
- Values format in English and French only.
- Read-back handles Type0 fonts only and refuses form XObjects.
- Read-back does not compare spacing, and does not read a figure's alternative text.
- It stores nothing. The host keeps the bytes and the run record, and seals the personal data in them.
- The layout lint is a backstop for code review, not a sandbox.

<!-- package-card:limits:end -->

## Guides

- [Read-back](documentation/topics/read-back.md): what each check proves.
- [Exact tables, sections and figures](documentation/topics/tables-sections-figures.md): the opt-in kernel files.
- [Stored renders](documentation/topics/stored-renders.md): storing, comparing, the run fragment and the lock.
- [Changelog](CHANGELOG.md) and [security policy](SECURITY.md).

## Development

`mix format --check-formatted`, `mix compile --warnings-as-errors` and `mix test` must pass; CI runs all three.

## Licence

MIT. See [LICENSE](LICENSE). The vendored Carlito, Caladea and Liberation 2 fonts are under the SIL Open Font
License 1.1; their copyright files sit beside them in `priv/fonts`. See [NOTICE](NOTICE).
