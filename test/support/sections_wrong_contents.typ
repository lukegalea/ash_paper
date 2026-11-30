#import "paper.typ": *
#import "paper-sections.typ": paper-sections
#show: paper-setup
#paper-title()
#paper-fields()
// A contents list of the layout's own, one page out.
#context {
  for m in query(<paper-mark>).filter(m => m.value.kind == "heading" and m.value.edge == "start") {
    let s = paper-data.sections.find(s => s.key == m.value.key)
    paper-mark("contents", s.key, "start")
    block(width: 100%, grid(
      columns: (1fr, auto),
      s.heading, [#paper-mark("contents", s.key, "page")#str(m.location().page() + 1)],
    ))
    paper-mark("contents", s.key, "end")
  }
}
#paper-sections()
#paper-finish()
