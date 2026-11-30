# Changelog

## Unreleased

- **Exact tables, opt-in.** `paper-exact-table(name)`, in the new kernel file `priv/typst/paper-exact.typ`,
  renders a table styled as `paper-table` whose every cell carries its own start and end mark, and whose rows
  never split across a page. Read-back compares each cell of such a table for equality with its payload value
  (squashed): the runs inside the cell's own horizontal extent, from its row's start mark down to the next row.
  Appended, dropped or moved words fail, and the problem names the cell as
  `{:mismatch, :cell, "<table>/<row>/<column>"}`; two cells that wrap side by side no longer mix. A row taller than
  a page, or a cell whose last line is not where its end mark is, is `{:unmeasured, "cell", key}`, never a pass.
  `AshPaper.Verify.blocks/3` also returns each such cell as `"cell:<table>/<row>/<column>"`. Tables rendered by
  `paper-table` are compared exactly as before.
- A table column may be of type `:runs`: a list of strings (plain) and `{:strong, string}`. The payload holds it
  as a list of `%{"text" => text, "strong" => boolean}`; `paper-exact-table` prints the strong runs in bold, and
  read-back compares the joined text. A table of runs read by the row rule is `:unmeasured`.
- The layout lint accepts `#import "paper-exact.typ"`; every other import is still refused. A render under a
  layout that imports it pins the file as `"paper_lib:paper-exact.typ"`. A layout that does not import it renders
  under the same pins, document id and bytes as before (pinned in `test/exact_table_test.exs`).
- `AshPaper.Pdf.Text` runs carry their font's PostScript name (`font`, without the subset tag). Additive.
- **Sections, headings and contents, opt-in.** A schema may declare `section :name do heading [...]; field ...;
  table ... end` over a list path: each row of the list becomes one section, a heading over its own fields and
  tables. `AshPaper.Payload` then carries `sections`, every row of every section in declaration order, each a
  string-keyed map holding its `"key"` (`"<section>/<index>"`), `"heading"`, and its fields and tables shaped as
  the payload's own; their facts are under `facts["sections"]`. The new kernel file `priv/typst/paper-sections.typ`
  gives `paper-sections()` and `paper-section(i)`, which print each section's heading as an outlined level-2
  heading (so the PDF has a bookmark for it) over its fields and exact tables, and `paper-outline()`, a contents
  list giving each printed heading's text and page, linked to it.
- Read-back of a payload with sections: a **heading** reads exactly the section's heading; the section's fields
  and tables are read by the existing rules, keyed under the section's key (`"field:chapters/0/goal"`,
  `"cell:chapters/0/steps/1/action"`); a section the document does not print fails as
  `{:mismatch, :section, key}`; each **contents** entry reads exactly its heading, then the page its heading's
  mark is on (the entry's `"page"` mark tells the number from the heading's text); and the PDF's **bookmarks**,
  depth first, equal the sections' headings in order (`{:mismatch, :bookmark, key}`). An outline the reader
  cannot decode, a heading whose marks are on two pages, or a contents entry without its page mark is
  `:unmeasured`. `AshPaper.Verify.blocks/3` also returns `"heading:..."` and `"contents:..."` blocks, and
  `AshPaper.Pdf.Text.outline/1` returns a PDF's bookmark titles.
- The layout lint accepts `#import "paper-sections.typ"`. A render pins every opt-in file its layout imports and
  the opt-in files those import in turn, so a layout that imports `paper-sections.typ` pins it and
  `paper-exact.typ`. A schema without a section hashes, builds its payload and document, and keys its payload hash
  exactly as before; a layout that imports neither file renders under the same pins, document id and bytes
  (pinned in `test/sections_test.exs`).

- **Contract change: `AshPaper.Fragment.Run` carries the render record's last three fields and
  turns errors into problems.** The fragment now declares `payload_hash_key` (nullable sensitive
  string), `document_version_id` (nullable uuid, no relationship) and `clause_reasons` (array of
  maps, not null, default `[]`), and `record_render` accepts all three. `payload_hash_key` and
  `clause_reasons` may instead ride the action's `context` option
  (`context: %{paper: %{payload_hash_key: key, clause_reasons: reasons}}`,
  `AshPaper.Fragment.FromContext`); an input wins, and only `record_render` takes them, so the key
  is written once. Because the key is now an accepted input, a host that cloaks it beside
  `payload` and `facts` receives it as a sensitive argument and seals it with its own sealer, with
  no extra change. `AshPaper.Fragment.Run.problem/1` maps render, read-back, clause-selection and
  requirement error terms to a JSON-storable map with a `"kind"`; an unknown term is a
  `"render_error"` (or its tuple tag), never a raise. Rendered bytes and digests are unchanged.

  Adopting: a host that declared any of these on its own run resource deletes them when it takes
  this version, or the resource fails to compile with a duplicate attribute:
  - its `payload_hash_key`, `document_version_id` and `clause_reasons` attribute declarations;
  - the change that sealed the key from `context: %{paper: %{payload_hash_key: ...}}` (keep
    `payload_hash_key` in the cloak list and in the sealer's fields), and the change that copied
    `clause_reasons` from the same context. Callers that pass that context keep working unchanged;
  - its own error-to-problem mapping, in favour of `AshPaper.Fragment.Run.problem/1`.

  Declarations equal to the fragment's leave the schema as it is (`mix ash.codegen --check` stays
  clean). A host that lacked a field gets one additive column: a nullable `document_version_id`,
  or `clause_reasons` with default `[]`. No data changes.
- `AshPaper.Compare`: what a change would do to a document already rendered. `compare/3`
  re-renders a recorded render as it was (it must reproduce its recorded digest, bytes or block
  read-back, or the outcome is `:unreproducible`, never `:unchanged`) and as a candidate would
  have it (another layout, theme or clauses, or one clause swapped), and compares the two block by
  block: `:changed` with each block's text and page before and after, `:unchanged`, or `:failed`
  when the candidate does not render or read back. Changes beyond what the candidate was expected
  to touch (other blocks, the page count, the page furniture) are flagged as collateral. A
  baseline that records nothing is refused (`{:error, {:missing_inputs, [:recorded]}}`) unless the
  caller passes `allow_unrecorded: true`, which marks the result `baseline: :unrecorded`.
  `report/3` runs it over many samples under a cap, says when the cap cut them, and counts
  unrecorded cases under their own `unrecorded` count, never as changed or unchanged. Additive.
- `mix paper.impact --layout <module> [--cap N]`: the reviewer's diff for a layout change, over
  the samples a host names with `config :ash_paper, :impact_samples, MyApp.Paper.Samples` (an
  `AshPaper.Compare.Samples`). Fixtures record no digest, so it opts in to unrecorded baselines
  and says so for each sample. Never touches a database; exits non-zero when any sample fails or
  cannot be reproduced.
- What a host needs to store a render and come back to it, so hosts stop re-deriving it. All
  additive: no existing function's output changes, and existing snapshot digests are unchanged.
  - `AshPaper.Render.Rendered.t()`.
  - `AshPaper.Verify.blocks/3`: the text of each labelled block, as `read_back/5` reads it, and
    `AshPaper.Verify.squash/1`, how it compares. `read_back/5` now reads through it.
  - `AshPaper.Payload.from_document/3`: the payload back from a stored `document/2` (atom or
    string keys), and `AshPaper.Payload.document_clauses/1` for the clauses it carries.
  - `AshPaper.Snapshot.payload_hash/2`, the keyed hash the snapshot embeds; `build/1` takes
    `definitions:` (further pins); `stored/1` and `pinned/2` for the stored form.
  - `AshPaper.Binding.check/4`: whether a stored selection still pins the current schema, layout
    and theme.
  - `AshPaper.Clause.from_stored/1`, `from_stored!/1` and `valid_runs?/1` for clauses stored as
    JSON.
- First public version of the kernel: schema, layout, theme and clause axes, deterministic render, read-back, lock task.
