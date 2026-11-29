///|
using @rabbita {type Emit, type Html}

///|
/// A document offered to the view: its key, the name it is listed by, and
/// its current Document text.
#derive(Eq)
pub(all) struct Source[K] {
  key : K
  name : String
  text : String
}

///|
/// An entry chosen to be read where it was written. `source` is the text its
/// range was taken from; `id` is the element that asked.
#derive(Eq)
pub(all) struct Choice[K] {
  key : K
  source : String
  start : Int32
  end : Int32
  id : String
}

///|
/// Each kind's mark, class, and accessible name, in the order shown.
let kinds : Array[(@resume_entries.EntryKind, String, String, String)] = [
  (NextStep, "→", "next", "Next step"),
  (OpenQuestion, "?", "open", "Open question"),
  (Decision, "◆", "decision", "Decision"),
  (Observation, "·", "tried", "Tried"),
]

///|
/// One document's entries, most recently changed documents first.
priv struct Note[K] {
  key : K
  name : String
  source : String
  entries : Array[@resume_entries.ResumeEntry]
}

///|
fn[K : Eq + Hash] notes(
  sources : Array[Source[K]],
) -> (Array[Note[K]], Array[String]) {
  let notes = []
  let unread = []
  let documents = @resume_entries.extract(
    sources.map(source => (source.key, source.text)),
  )
  for i, document in documents {
    let name = sources[i].name
    match document.entries {
      None => unread.push(name)
      Some([]) => ()
      Some(entries) =>
        notes.push({
          key: document.key,
          name,
          source: document.source,
          entries,
        })
    }
  }
  (notes, unread)
}

///|
fn is_open(kind : @resume_entries.EntryKind) -> Bool {
  kind is (NextStep | OpenQuestion)
}

///|
/// The entry's text without its list marker; the range still covers it.
fn shown_text(text : String) -> String {
  let trimmed = text.trim_start(chars=" \t")
  for marker in ["- ", "* ", "+ "] {
    if trimmed.has_prefix(marker) {
      return trimmed.exact_view(start=marker.length()).to_owned()
    }
  }
  match trimmed.find(". ") {
    Some(dot) if dot > 0 &&
      trimmed.exact_view(end=dot).iter().all(c => c >= '0' && c <= '9') =>
      trimmed.exact_view(start=dot + 2).to_owned()
    _ => trimmed.to_owned()
  }
}

///|
fn[K : Show] entry_view(
  note : Note[K],
  entry : @resume_entries.ResumeEntry,
  place : String,
  on_choose : Emit[Choice[K]],
) -> Html {
  let id = "resume-\{place}-\{note.key}-\{entry.start}"
  let choice = {
    key: note.key,
    source: note.source,
    start: entry.start,
    end: entry.end,
    id,
  }
  guard kinds.iter().find_first(k => k.0 == entry.kind)
    is Some((_, mark, class, label)) else {
    return @html.nothing
  }
  let project = match entry.project {
    Some(project) => @html.span(class="entry-project", project)
    None => @html.nothing
  }
  @html.li(class="entry-\{class}", [
    @html.button(
      id~,
      type_="button",
      class="entry",
      title="Open in \{note.name}",
      on_click=on_choose(choice),
      [
        @html.span(
          class="mark",
          attrs=@html.Attrs::build().role("img").aria_label(label),
          mark,
        ),
        @html.span(
          class="entry-text",
          shown_text(note.source[entry.start:entry.end].to_owned()),
        ),
        project,
      ],
    ),
  ])
}

///|
fn[K : Show] entries_view(
  note : Note[K],
  shown : (@resume_entries.EntryKind) -> Bool,
  place : String,
  on_choose : Emit[Choice[K]],
) -> Html {
  @html.ul(
    class="entries",
    kinds
    .filter(k => shown(k.0))
    .map(k => {
      note.entries
      .filter(entry => entry.kind == k.0)
      .map(entry => entry_view(note, entry, place, on_choose))
    })
    .flatten(),
  )
}

///|
/// Where the person left off: the Next steps and Open questions of the most
/// recently changed note that has any, as a sheet of paper; below, every
/// note's entries on a timeline, newest first. Nothing is merged, ranked, or
/// dropped.
pub fn[K : Eq + Hash + Show] view(
  sources : Array[Source[K]],
  notes_href~ : String,
  on_choose : Emit[Choice[K]],
) -> Html {
  let (notes, unread) = notes(sources)
  let latest = notes
    .iter()
    .find_first(note => note.entries.iter().any(entry => is_open(entry.kind)))
  let left_off = match latest {
    Some(note) =>
      @html.section(
        class="sheet",
        attrs=@html.Attrs::build().aria_label("Where you left off"),
        [
          @html.h2(class="sheet-date", note.name),
          entries_view(note, is_open, "latest", on_choose),
        ],
      )
    // The shape a note takes to appear here, drawn as an empty sheet.
    None =>
      @html.section(
        class="sheet empty",
        attrs=@html.Attrs::build().aria_label("Nothing to resume yet"),
        [
          @html.p(class="ghost", "## 次にやること"),
          @html.p(class="ghost-line", "- …"),
          @html.p(class="ghost", "## 未解決事項"),
          @html.p(class="ghost-line", "- …"),
        ],
      )
  }
  let timeline = if notes.is_empty() {
    @html.nothing
  } else {
    @html.ol(
      class="timeline",
      attrs=@html.Attrs::build().aria_label("All notes"),
      notes.map(note => {
        @html.li(class="day", [
          @html.h2(class="day-date", note.name),
          entries_view(note, _ => true, "all", on_choose),
        ])
      }),
    )
  }
  let unread = unread.map(name => {
    @html.p(class="unread", "Could not read \{name}")
  })
  @html.div(class="loomark-resume", [
    @html.main_(
      class="resume",
      [
        @html.header(class="bar", [
          @html.a(
            href=notes_href,
            class="back",
            title="Back to Notes",
            attrs=@html.Attrs::build().aria_label("Back to Notes"),
            "←",
          ),
          @html.h1("Resume"),
        ]),
        left_off,
        timeline,
        ..unread,
      ],
    ),
  ])
}

///|
pub extend Choice with Eq::{equal, not_equal}

///|
pub extend Source with Eq::{equal, not_equal}
