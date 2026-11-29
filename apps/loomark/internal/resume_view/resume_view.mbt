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
let kinds : Array[(@resume_entries.EntryKind, String)] = [
  (NextStep, "Next steps"),
  (OpenQuestion, "Open questions"),
  (Decision, "Decisions"),
  (Observation, "Tried"),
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
  let project = match entry.project {
    Some(project) => @html.span(class="entry-project", project)
    None => @html.nothing
  }
  @html.li([
    @html.button(
      id~,
      type_="button",
      class="entry",
      on_click=on_choose(choice),
      [
        @html.span(
          class="entry-text",
          note.source[entry.start:entry.end].to_owned(),
        ),
        project,
      ],
    ),
  ])
}

///|
fn[K : Show] kinds_view(
  note : Note[K],
  shown : (@resume_entries.EntryKind) -> Bool,
  place : String,
  on_choose : Emit[Choice[K]],
) -> Array[Html] {
  kinds.filter_map(pair => {
    let (kind, label) = pair
    guard shown(kind) else { None }
    let listed = note.entries.filter(entry => entry.kind == kind)
    guard !listed.is_empty() else { None }
    Some(
      @html.div(class="kind", [
        @html.h3(label),
        @html.ul(listed.map(entry => entry_view(note, entry, place, on_choose))),
      ]),
    )
  })
}

///|
/// Where the person left off: the Next steps and Open questions of the most
/// recently changed note that has any, then every note's entries, newest
/// first. Nothing is merged, ranked, or dropped.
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
        class="left-off",
        [
          @html.h2([
            @html.text("Where you left off "),
            @html.span(class="note-name", note.name),
          ]),
          ..kinds_view(note, is_open, "latest", on_choose),
        ],
      )
    None =>
      @html.p(
        class="note",
        "No Next steps or Open questions yet. Lists under ## 次にやること or ## 未解決事項 appear here.",
      )
  }
  let earlier = if notes.is_empty() {
    @html.nothing
  } else {
    @html.section(
      class="earlier",
      [
        @html.h2(class="earlier-title", "All notes"),
        ..notes.map(note => {
          @html.section(
            class="note-section",
            [
              @html.h2(note.name),
              ..kinds_view(note, _ => true, "all", on_choose),
            ],
          )
        }),
      ],
    )
  }
  let unread = unread.map(name => {
    @html.p(class="note", "Could not read \{name}")
  })
  @html.div(class="loomark-resume", [
    @html.main_(
      class="resume",
      [
        @html.header(class="bar", [
          @html.a(href=notes_href, class="link", "Notes"),
          @html.h1("Resume"),
        ]),
        left_off,
        earlier,
        ..unread,
      ],
    ),
  ])
}

///|
pub extend Choice with Eq::{equal, not_equal}

///|
pub extend Source with Eq::{equal, not_equal}
