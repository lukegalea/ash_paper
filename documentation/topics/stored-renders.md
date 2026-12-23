# Stored renders: storing, comparing and locking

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
