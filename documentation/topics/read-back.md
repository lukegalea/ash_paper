# Read-back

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
  pixels hash to the figure's raster hash. See [Figures](tables-sections-figures.md#figures).
