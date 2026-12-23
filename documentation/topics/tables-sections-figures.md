# Exact tables, sections and figures

Three opt-in kernel files. A layout that imports none of them renders as before. What read-back proves for each is in
[Read-back](read-back.md).

## Exact tables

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

## Sections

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

## Figures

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
