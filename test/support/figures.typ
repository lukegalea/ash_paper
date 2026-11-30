#import "paper.typ": *
#import "paper-sections.typ": paper-section
#import "paper-figures.typ": paper-section-figures
#show: paper-setup
#paper-title()
#for i in range(paper-data.sections.len()) {
  paper-section(i)
  paper-section-figures(paper-data.sections.at(i))
}
#paper-finish()
