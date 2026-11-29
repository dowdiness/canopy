# Resume view

A Loomark-local experiment
([#1484](https://github.com/dowdiness/canopy/issues/1484)). Shows where the
person left off: the Next steps and Open questions of the most recently
changed document that has any. Below, under All notes, every
document with entries is listed, newest first, with all its `resume_entries`
by kind. Each entry shows its exact source text and its project heading, if
any; nothing is merged, ranked, or dropped. Choosing an entry returns a
`Choice` with the source text its range was taken from, so the host selects
the range only while the document still has that exact text.
