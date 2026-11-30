// Opt-in, beside paper.typ: a table whose every cell is marked, so read-back compares each cell exactly.
// A layout that never imports this file renders, pins and reads back as it did before the file existed.
#import "paper.typ": paper-data, paper-theme, paper-mark

// A cell value is a display string, or a list of runs, each (text: ..., strong: true | false).
#let paper-runs(value) = if type(value) == array {
  value.map(r => if r.strong { strong(r.text) } else { r.text }).join()
} else { value }

// Styled as paper-table. A row never splits across a page unless it is taller than a page.
#let paper-exact-table(name) = {
  let rows = paper-data.tables.at(name)
  let columns = paper-data.columns.at(name)
  let t = paper-theme
  let style = (:)
  if "table_stroke" in t { style.insert("stroke", 0.5pt + rgb(t.table_stroke)) }
  if "table_header_fill" in t { style.insert("fill", (x, y) => if y == 0 { rgb(t.table_header_fill) }) }
  let head = if "table_header_text" in t {
    c => text(fill: rgb(t.table_header_text), strong(paper-data.labels.at(name + "." + c)))
  } else { c => strong(paper-data.labels.at(name + "." + c)) }
  paper-mark("table", name, "start")
  table(
    columns: columns.len(),
    ..style,
    table.header(..columns.map(head)),
    ..rows.enumerate().map(((i, row)) => columns.enumerate().map(((j, c)) => {
      let key = name + "/" + str(i) + "/" + c
      table.cell(breakable: false, {
        if j == 0 { paper-mark("row", name + "/" + str(i), "start") }
        paper-mark("cell", key, "start")
        paper-runs(row.at(c))
        paper-mark("cell", key, "end")
      })
    })).flatten(),
  )
  paper-mark("table", name, "end")
}
