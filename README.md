# AshPaper

Deterministic PDF documents from Ash data. Early: the API may change.

```elixir
AshPaper.Render.render(layout, theme, payload, clauses, limits: [...], engine: ..., fonts: dir)
#=> {:ok, %AshPaper.Render.Rendered{bytes: pdf, ...}}
```

The stored bytes are the record. A render is pure given its pins, so the same inputs give the same bytes.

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

## Money

Every amount carries its ISO currency code. Amounts are never rounded, and formatting has a strict inverse, so
what is printed parses back to the value that was given.

## Determinism

Fonts are vendored (`priv/fonts`), system fonts are ignored, the Typst engine version is pinned, and the PDF
`document_id` is derived from the layout, theme, document and pins. Limits are required, and any compiler warning
fails the render.

## Read-back

After rendering, the PDF is read back and each labelled block is checked against the payload. Each block comes
out `:passed`, `:failed` or `:unmeasured`. The reader handles only Type0 fonts and refuses form XObjects; it
reads image XObjects only to check figures.
`AshPaper.Verify.blocks/3` returns the text of each block as the read-back reads it, so two renders can be compared
block by block. Spacing is never compared; words and their order are.

What each check proves:

- **Field**: the field's block contains its value.
- **Clause**: the clause's block reads exactly the clause's text.
- **Table row** (`paper-table`): the row contains its cells' values in column order. Text added around or between
  them still passes.
- **Table cell** (`paper-exact-table`, opt-in): each cell reads exactly its value. A cell is read inside its own
  column, from its row's top down to the next row, so wrapped neighbouring cells cannot mix. A row moves whole to
  the next page rather than split; a row taller than a page reads back `:unmeasured`.
- **Section** (`paper-sections.typ`, opt-in): its heading reads exactly the section's heading, and its fields and
  tables are read by the rules above. A section the document does not print fails. Each contents entry reads
  exactly its heading and the page that heading is on, and the PDF's bookmarks equal the headings in order.
- **Figure** (`paper-figures.typ`, opt-in): exactly one image is drawn between the figure's marks, and its decoded
  pixels hash to the figure's raster hash. See [Figures](#figures).

### Exact tables

A layout opts in by importing the kernel's second library file and rendering the table with it:

```typst
#import "paper.typ": *
#import "paper-exact.typ": paper-exact-table
#show: paper-setup
#paper-exact-table("steps")
#paper-finish()
```

A layout that imports `paper-exact.typ` also pins it (`"paper_lib:paper-exact.typ"` in the render's pins); a layout
that does not renders, pins and reads back exactly as before. In such a table a column may be of type `:runs`: a
list of strings and `{:strong, string}`, printed with the strong runs in bold and compared as their joined text.
`paper-table` does not print runs, so a table of runs read by the row rule is `:unmeasured`.

### Sections

A schema declares a section over a list; each row becomes a heading over its own fields and tables:

```elixir
section :chapters do
  heading [:title]
  field :goal, :text, label: [en: "Goal", fr: "But"]

  table :steps do
    field :action, :runs, label: "Action"
    field :result, :text, label: "Result"
  end
end
```

A layout prints them, and a contents list, with the kernel's third library file:

```typst
#import "paper.typ": *
#import "paper-sections.typ": paper-sections, paper-outline
#show: paper-setup
#paper-title()
#paper-outline()
#paper-sections()
#paper-finish()
```

Each heading is an outlined level-2 heading, so the PDF gets a bookmark for it; the title stays out of the outline.
The bookmarks must be exactly the sections' headings, so a layout that adds outlined headings of its own fails
read-back. `paper-section(i)` prints one section, for a layout that places them itself. Section tables are exact
tables. A schema without a section, and a layout that does not import the file, are unchanged.

### Figures

A section may carry figures: PNG images, each named by a key and pinned by the SHA-256 of its bytes. The schema
names where each row keeps them:

```elixir
section :chapters do
  heading [:title]
  figures [:shots]
end
```

Each row's `shots` is a list of maps: `key` (letters, digits, `-` and `_`, unique in the row), `digest` (the
lowercase hex SHA-256 of the PNG bytes), `raster` (the hash of its pixels, from `AshPaper.Raster.hash/1`), `alt`
(its alternative text) and an optional `width` (a percentage of the text width, 100 when absent). A layout prints
them with the kernel's fourth library file, by key, never by digest or file name; the lint still refuses
`image(` and `read(` in a layout:

```typst
#import "paper.typ": *
#import "paper-sections.typ": paper-section
#import "paper-figures.typ": paper-section-figures
#show: paper-setup
#for i in range(paper-data.sections.len()) {
  paper-section(i)
  paper-section-figures(paper-data.sections.at(i))
}
#paper-finish()
```

`paper-section-figure(s, key)` prints one figure, for a layout that places them itself.

The render takes the bytes by digest and a pixel limit, which a document with figures requires:

```elixir
AshPaper.Render.render(layout, theme, payload, [],
  max_pages: 40, timeout_ms: 30_000, figures: %{digest => png}, max_figure_pixels: 4_000_000)
```

It refuses, before Typst sees them: bytes whose SHA-256 is not their digest, bytes no figure declares (so bytes
that print nothing never change a document), a declared figure without bytes, anything but an 8-bit RGB or RGBA
PNG that is not interlaced (an SVG is told to rasterise first), a PNG whose header declares more pixels than the
limit (nothing is decoded), and a PNG whose pixel data inflates past the size its header declares.

**What read-back checks is the pixels, not the file.** Typst re-encodes a PNG when it writes the PDF, so the
PDF never holds the figure's file bytes, and a byte comparison would fail every figure. The pixels survive: for
each declared figure, read-back finds its marks, requires exactly one image drawn between them, decodes that
image (its samples and its soft mask, as 8-bit RGBA, under the same limit, passed to
`Verify.read_back(..., max_figure_pixels: n)`) and compares its hash with the figure's `raster`. A figure the
document does not print, an extra image between a figure's marks, a changed pixel or two figures swapped fail,
naming the figure. An image the reader cannot decode, or one past the limit, is `:unmeasured`. The raster hash
is the SHA-256 of `"ash_paper.raster.1"`, the width and height as 32-bit big-endian integers, and the RGBA
pixels row by row, so a caller computes the expected value from its PNG with `AshPaper.Raster.hash/1`, the
kernel's own definition. Alt text is passed to Typst but not read back.

The figure digests are in the payload, so the `document_id` covers them. A schema, payload or layout without
figures hashes, renders and reads back exactly as before.

## Storing a render and coming back to it

A host stores `Payload.document/2` and the payload's `facts`; `Payload.from_document/3` rebuilds the payload from
them (atom or string keys), and `Payload.document_clauses/1` the clauses. `Snapshot.stored/1` is the snapshot as a
JSON column keeps it, `Snapshot.pinned/2` reads a pin (the theme's, say) back out, and `Snapshot.payload_hash/2`
recomputes the keyed payload hash it embeds. `Clause.from_stored/1` reads a clause stored as JSON.

## Comparing two renders

`AshPaper.Compare.compare/3` re-renders a recorded render as it was and as a candidate would have it (another
layout, theme or clauses, or one clause swapped) and compares the two block by block. The baseline must reproduce
what was recorded of it (its digest, its bytes or its block read-back) or the outcome is `:unreproducible`, never
`:unchanged`. A baseline that records none of them is refused unless the caller passes `allow_unrecorded: true`;
the result is then marked `baseline: :unrecorded`, and `report/3` counts it as `unrecorded`, never as `unchanged`.
A candidate that does not render or read back is `:failed`. A change outside what the candidate was
expected to touch (another block, the page count, the page furniture) is flagged as collateral.

```elixir
AshPaper.Compare.compare(
  %{layout: MyApp.Paper.Letter, theme: theme, payload: payload, clauses: clauses, digest: run.digest},
  [clause: revised_clause],
  max_pages: 20, timeout_ms: 30_000
)
#=> {:ok, %{outcome: :changed, blocks: [%{block: "clause:intro", before: "...", after: "..."}], collateral: []}}
```

`mix paper.impact --layout <module> [--cap N]` runs it over the samples a host names with
`config :ash_paper, :impact_samples, MyApp.Paper.Samples` (an `AshPaper.Compare.Samples`), prints the report, and
exits non-zero when any sample fails: the reviewer's diff for a layout change. Fixture samples record no digest, so
the task compares them with `allow_unrecorded: true` and prints that their baseline was not recorded. It never
touches a database.

## Run fragment and AshPlanning

`AshPaper.Fragment.Run` is a run fragment holding what a render used and produced: the snapshot, digest, payload and
facts, the payload hash key, the stored bytes' id and why each clause is in the document. `record_render` takes the
key and the clause reasons as inputs or from `context: %{paper: ...}`, so a host that seals `payload` and `facts`
seals the key beside them. `AshPaper.Fragment.Run.problem/1` turns any render, read-back or issue error into a map
the run can store. `AshPaper.Binding` gives the
selection shape an AshPlanning binding needs, and `AshPaper.Binding.check/4` says whether a stored selection still
pins the schema, layout and theme the code declares.

## Locking

`mix paper.lock` writes `priv/paper.lock.json` from `config :ash_paper, schemas: [...], layouts: [...]`;
`mix paper.lock --check` fails when they drift. Spark verifier errors only warn on a plain compile, so hosts
should compile with `--warnings-as-errors` and run `mix paper.lock --check` in CI.

## Install

Pinned by GitHub ref, not published to Hex:

```elixir
{:ash_paper, github: "lukegalea/ash_paper", ref: "<commit sha>"}
```

## Credits

Carlito, Caladea and Liberation 2.x fonts, under the SIL Open Font License 1.1 (see `priv/fonts/*.copyright`).

MIT licensed.
