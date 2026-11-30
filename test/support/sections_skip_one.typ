#import "paper.typ": *
#import "paper-sections.typ": paper-section, paper-outline
#show: paper-setup
#paper-title()
#paper-fields()
#paper-outline()
// Every section but the second.
#for i in range(paper-data.sections.len()) { if i != 1 { paper-section(i) } }
#paper-finish()
