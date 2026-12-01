#import "paper.typ": *
#import "paper-exact.typ": paper-runs
#show: paper-setup
#paper-title()
#paper-fields()
// As paper-exact-table, with its columns printed last first (each row marked in the cell it
// prints first).
#{
  let rows = paper-data.tables.at("steps")
  let columns = paper-data.columns.at("steps")
  paper-mark("table", "steps", "start")
  table(
    columns: columns.len(),
    table.header(..columns.rev().map(c => strong(paper-data.labels.at("steps." + c)))),
    ..rows.enumerate().map(((i, row)) => columns.enumerate().rev().map(((j, c)) => {
      let key = "steps/" + str(i) + "/" + c
      table.cell(breakable: false, {
        if j == columns.len() - 1 { paper-mark("row", "steps/" + str(i), "start") }
        paper-mark("cell", key, "start")
        paper-runs(row.at(c))
        paper-mark("cell", key, "end")
      })
    })).flatten(),
  )
  paper-mark("table", "steps", "end")
}
#paper-finish()
