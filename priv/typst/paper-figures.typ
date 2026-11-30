// Opt-in, beside paper.typ: a section's figures. The one way a document shows an image: the bytes
// arrive by digest (AshPaper.Render checks them), and a layout names a figure by its key, never
// its digest or a file. A layout that never imports this file renders, pins and reads back as it
// did before the file existed.
#import "paper.typ": paper-mark

// The figure `key` of section `s`, at its width of the text width, marked so read-back finds it.
#let paper-section-figure(s, key) = {
  let found = s.at("figures", default: ()).filter(f => f.key == key)
  assert(found.len() == 1, message: "figure not in section " + s.key + ": " + key)
  let f = found.first()
  let marked = s.key + "/" + f.key
  paper-mark("figure", marked, "start")
  block(width: 100%, image(
    read("figure-" + f.digest, encoding: none),
    format: "png",
    width: f.width * 1%,
    alt: f.alt,
  ))
  paper-mark("figure", marked, "end")
}

// Every figure of section `s`, in payload order.
#let paper-section-figures(s) = { for f in s.at("figures", default: ()) { paper-section-figure(s, f.key) } }
