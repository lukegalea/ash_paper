// Opt-in, beside paper.typ: a list printed as repeated sections, each an outlined heading (so the PDF
// has a bookmark for it) over its own fields and exact tables, and a contents list.
// A layout that never imports this file renders, pins and reads back as it did before the file existed.
#import "paper.typ": paper-data, paper-theme, paper-mark, paper-block
#import "paper-exact.typ": paper-runs

// Outlined, so the PDF has a bookmark for it; marked, so read-back finds it.
#let paper-section-heading(s) = {
  paper-mark("heading", s.key, "start")
  heading(level: 2, s.heading)
  paper-mark("heading", s.key, "end")
}

#let paper-section-field(s, key) = paper-block("field", s.key + "/" + key)[*#s.labels.at(key):* #s.fields.at(key)]

// As paper-exact-table, over one section's table: every cell is marked, and a row never splits
// across a page unless it is taller than a page.
#let paper-section-table(s, name) = {
  let table-key = s.key + "/" + name
  let rows = s.tables.at(name)
  let columns = s.columns.at(name)
  let t = paper-theme
  let style = (:)
  if "table_stroke" in t { style.insert("stroke", 0.5pt + rgb(t.table_stroke)) }
  if "table_header_fill" in t { style.insert("fill", (x, y) => if y == 0 { rgb(t.table_header_fill) }) }
  let head = if "table_header_text" in t {
    c => text(fill: rgb(t.table_header_text), strong(s.labels.at(name + "." + c)))
  } else { c => strong(s.labels.at(name + "." + c)) }
  paper-mark("table", table-key, "start")
  table(
    columns: columns.len(),
    ..style,
    table.header(..columns.map(head)),
    ..rows.enumerate().map(((i, row)) => columns.enumerate().map(((j, c)) => {
      let key = table-key + "/" + str(i) + "/" + c
      table.cell(breakable: false, {
        if j == 0 { paper-mark("row", table-key + "/" + str(i), "start") }
        paper-mark("cell", key, "start")
        paper-runs(row.at(c))
        paper-mark("cell", key, "end")
      })
    })).flatten(),
  )
  paper-mark("table", table-key, "end")
}

// The i-th section: its heading, then its fields and tables in declaration order.
#let paper-section(i) = {
  let s = paper-data.sections.at(i)
  paper-section-heading(s)
  for key in s.field_order { paper-section-field(s, key) }
  for name in s.table_order { paper-section-table(s, name) }
}

#let paper-sections() = { for i in range(paper-data.sections.len()) { paper-section(i) } }

// The contents: one entry for each section heading the document prints, in the order it prints
// them, giving the heading's text and the page it is on, and linking to it. The "page" mark is
// where the page number starts, so read-back tells the number from the heading's own text.
#let paper-outline() = context {
  let starts = query(<paper-mark>).filter(m => m.value.kind == "heading" and m.value.edge == "start")
  for m in starts {
    let s = paper-data.sections.find(s => s.key == m.value.key)
    paper-mark("contents", s.key, "start")
    block(width: 100%, link(m.location(), grid(
      columns: (1fr, auto),
      column-gutter: 1em,
      align: (left, right + bottom),
      s.heading, [#paper-mark("contents", s.key, "page")#str(m.location().page())],
    )))
    paper-mark("contents", s.key, "end")
  }
}
