#import "paper.typ": *
#import "paper-sections.typ": paper-section
#import "paper-figures.typ": paper-section-figure, paper-section-figures
#show: paper-setup
#paper-title()
#for i in range(paper-data.sections.len()) {
  paper-section(i)
  paper-section-figures(paper-data.sections.at(i))
}
// The first section's first figure, printed again under the last section.
#let first = paper-data.sections.first()
#paper-section-figure(first, first.figures.first().key)
#paper-finish()
