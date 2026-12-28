///|
using @rabbita {type Html, type Val}

///|
const CODE_LINES : Int32 = 8

///|
fn marked(text : String, truncated : Bool) -> String {
  if truncated {
    text + "…"
  } else {
    text
  }
}

///|
fn tidied(line : String) -> String {
  let markers = [
    ("- [ ] ", "☐ "),
    ("- [x] ", "☑ "),
    ("- [X] ", "☑ "),
    ("- ", "• "),
    ("* ", "• "),
    ("+ ", "• "),
  ]
  for marker in markers {
    if line.has_prefix(marker.0) {
      return marker.1 + line.exact_view(start=marker.0.length()).to_owned()
    }
  }
  line
}

///|
fn tidied_lines(text : String) -> String {
  text.split("\n").map(line => tidied(line.to_owned())).collect().join("\n")
}

///|
fn lead_view(lead : @lead.DocumentLead) -> (Array[Html], String) {
  let text = marked(lead.primary, lead.primary_truncated)
  let (primary, name) = match lead.form {
    Empty => (@html.nothing, "Empty document")
    Heading => (@html.div(class="lead lead-heading", text), text)
    Quote => (@html.div(class="lead lead-quote", text), text)
    Code => {
      let lines = lead.primary.split("\n").map(l => l.to_owned()).collect()
      let shown = lines.iter().take(CODE_LINES).collect()
      let last = shown.length() - 1
      shown[last] = marked(
        shown[last],
        lines.length() > CODE_LINES || lead.primary_truncated,
      )
      (
        @html.div(
          class="lead lead-code",
          shown.map(l => @html.div(class="code-line", l)),
        ),
        shown.join("\n"),
      )
    }
    Task(done) => {
      let task = (if done { "☑ " } else { "☐ " }) + text
      let class = if done { "lead lead-task done" } else { "lead lead-task" }
      (@html.div(class~, task), task)
    }
    List(marker) => {
      let item = tidied(marker + " " + text)
      (@html.div(class="lead", item), item)
    }
    Plain => (@html.div(class="lead", text), text)
  }
  match (lead.form, lead.description) {
    (Empty, _) | (_, "") => ([primary, @html.nothing], name)
    (_, description) => {
      let desc = tidied_lines(marked(description, lead.description_truncated))
      ([primary, @html.div(class="desc", desc)], "\{name} \{desc}")
    }
  }
}

///|
fn card_attrs(japanese : Bool) -> @html.Attrs {
  let attrs = @html.Attrs::build()
  if japanese {
    ignore(attrs.lang("ja"))
  }
  attrs
}

///|
fn[K : Show] card_view(
  focused : (@dom.FocusEvent) -> @cmd.Cmd,
  card : Card[K],
  just_arrived : Bool,
) -> Html {
  let (children, name) = lead_view(card.lead)
  let attrs = card_attrs(card.japanese)
    .tabindex(-1)
    .aria_label(name)
    .on_focus(focused)
  if card.notice is Problem(label) {
    ignore(attrs.aria_description(label))
  }
  let id = card_dom_id(card.key)
  let class = if just_arrived { "card just-moved" } else { "card" }
  match card.actions {
    ChooseOrDelete | ChooseOnly =>
      @html.a(href=card.href, id~, class~, attrs~, children)
    Neither =>
      @html.div(
        id~,
        class~,
        attrs=attrs.role("link").aria_disabled("true"),
        children,
      )
  }
}

///|
fn notice_view(notice : Notice) -> Html {
  match notice {
    Quiet => @html.nothing
    NotSaved =>
      @html.span(
        class="card-unsaved",
        attrs=@html.Attrs::build().role("img").aria_label("Not saved"),
        @html.nothing,
      )
    Progress(label) =>
      @html.span(
        class="card-notice card-progress",
        attrs=@html.Attrs::build().role("status"),
        label,
      )
    Problem(label) =>
      @html.span(
        class="card-notice card-problem",
        attrs=@html.Attrs::build().role("status"),
        label,
      )
  }
}

///|
fn[K : Show] delete_view(
  card : Card[K],
  on_delete : Emit[K],
  focused : (@dom.FocusEvent) -> @cmd.Cmd,
) -> Html {
  let label = "Delete \"\{card_label(card)}\""
  let attrs = @html.Attrs::build()
    .tabindex(-1)
    .aria_label(label)
    .on_focus(focused)
  let on_click = match card.actions {
    ChooseOrDelete => on_delete(card.key)
    ChooseOnly | Neither => {
      ignore(attrs.aria_disabled("true"))
      @cmd.none
    }
  }
  @html.button(
    type_="button",
    id=card_delete_dom_id(card.key),
    class="card-delete",
    title=label,
    attrs~,
    on_click~,
    @html.span(
      class="card-delete-icon",
      attrs=@html.Attrs::build().aria_hidden("true"),
      @html.nothing,
    ),
  )
}

///|
fn card_measure_view(requests : Array[CardMeasure]) -> Html {
  @html.div(
    id="card-measure",
    class="card-measure",
    attrs=@html.Attrs::build().aria_hidden("true"),
    requests.map(r => {
      @html.div(style=["width:\{r.width}px"], [
        @html.div(
          class="card",
          attrs=card_attrs(r.japanese),
          lead_view(r.lead).0,
        ),
      ])
    }),
  )
}

///|
#derive(Eq, Hash)
priv struct CardSlot[K] {
  card : Card[K]
  rect : CardRect?
  hit : Bool
  just_arrived : Bool
}

///|
#derive(Eq)
priv struct SlotInputs[K] {
  cards : Array[Card[K]]
  grid : CardLayout[K]?
  highlight : K?
  held : Bool
}

///|
fn[K] slot_inputs(index : DocumentIndex[K]) -> SlotInputs[K] {
  {
    cards: index.cards,
    grid: index.grid,
    highlight: index.highlight,
    held: index.held(),
  }
}

///|
fn[K : Eq + Hash] slots_for(
  index : SlotInputs[K],
) -> @vector.Vector[CardSlot[K]] {
  guard index.grid is Some(layout) else { return @vector.Vector([]) }
  let visible = layout.visible.cards
  let positions = if index.held {
    Some(Map::from_iter(visible.iter().map(p => (p.card.key, p))))
  } else {
    None
  }
  let filtered = visible.length() < index.cards.length()
  let mut cursor = 0
  @vector.Vector(
    index.cards.mapi((i, card) => {
      let just_arrived = index.highlight == Some(card.key)
      let placed = match positions {
        Some(map) => map.get(card.key)
        None if visible.get(cursor) is Some(p) && p.card.key == card.key => {
          cursor += 1
          Some(p)
        }
        None => None
      }
      match placed {
        None => {
          let rect = if index.held {
            None
          } else {
            Some(layout.all.cards[i].rect)
          }
          { card, rect, hit: false, just_arrived, }
        }
        Some(p) =>
          { card: p.card, rect: Some(p.rect), hit: filtered, just_arrived, }
      }
    }),
  )
}

///|
fn[K : Eq + Hash + Show] card_slot(
  slot : Val[CardSlot[K]],
  emit : Emit[Msg[K]],
  on_delete : Emit[K],
) -> Val[Html] {
  slot.view(slot => {
    @html.memo(slot, slot => card_slot_view(slot, emit, on_delete))
  })
}

///|
fn[K : Show] card_slot_view(
  slot : CardSlot[K],
  emit : Emit[Msg[K]],
  on_delete : Emit[K],
) -> Html {
  let style = match slot.rect {
    Some({ left: x, top: y, width, height, }) =>
      ["transform:translate(\{x}px,\{y}px);width:\{width}px;height:\{height}px"]
    None => []
  }
  let class = if slot.card.actions is Neither {
    "slot deleting"
  } else {
    "slot"
  }
  let key = slot.card.key
  let focused = (_ : @dom.FocusEvent) => emit(CardFocused(key))
  @html.li(
    class=if slot.hit { class + " hit" } else { class },
    style~,
    attrs=@html.Attrs::build().hidden(slot.rect is None),
    [
      card_view(focused, slot.card, slot.just_arrived),
      notice_view(slot.card.notice),
      delete_view(slot.card, on_delete, focused),
    ],
  )
}

///|
fn[K : Show] grid_view(
  emit : Emit[Msg[K]],
  size : (Int32, Int32)?,
  slots : @vector.Vector[CardSlot[K]],
  rows : @vector.Vector[Html],
) -> Html {
  let items : Map[String, Html] = Map([])
  let mut filtered = false
  for pair in slots.iter().zip(rows.iter()) {
    filtered = filtered || pair.0.hit
    items[pair.0.card.key.to_string()] = pair.1
  }
  let style = match size {
    Some((width, height)) => ["width:\{width}px;height:\{height}px"]
    None => []
  }
  @html.ol(
    id=GRID_ID,
    class=if filtered { "grid cards filtered" } else { "grid cards" },
    style~,
    attrs=@html.Attrs::build()
      .hidden(size is None)
      .aria_label("Documents, most recently changed first")
      .on_keydown(event => {
        let action = card_key_action(@browser.key_press(event))
        if action.replaces_default() {
          event.prevent_default()
        }
        emit(CardKey(action))
      }),
    items,
  )
}

///|
#derive(Eq)
priv struct Header {
  count : String?
  query : String
}

///|
#derive(Eq)
priv enum Documents {
  NoDocuments
  Listed(query~ : String, matched~ : Bool)
}

///|
fn[K] header_and_documents(index : DocumentIndex[K]) -> (Header, Documents) {
  let total = index.cards.length()
  let n = index.matches.length()
  let count = if index.query == "" { None } else { Some("\{n} of \{total}") }
  let documents = match total {
    0 => NoDocuments
    _ => Listed(query=index.query, matched=n > 0)
  }
  ({ count, query: index.query, }, documents)
}

///|
fn[K] header_view(header : Header, emit : Emit[Msg[K]]) -> Html {
  @html.header(class="bar", [
    @html.h1(class="visually-hidden", "Notes"),
    @html.span(
      class="count",
      attrs=@html.Attrs::build().hidden(header.count is None),
      header.count.unwrap_or(""),
    ),
    @html.label(class="search", [
      @html.span(class="visually-hidden", "Search documents"),
      @html.input(
        id=SEARCH_ID,
        input_type=Search,
        value=header.query,
        placeholder="Search documents",
        on_input=query => emit(Searched(query)),
        attrs=@html.Attrs::build()
          .spellcheck(false)
          .on_keydown(event => {
            if is_leaving_key(@browser.key_press(event)) {
              emit(SearchLeft)
            } else {
              @cmd.none
            }
          }),
      ),
    ]),
    @html.button(
      type_="button",
      class="new",
      title="New document (N)",
      attrs=@html.Attrs::build().aria_label("New document"),
      on_click=emit(NewRequested),
      @html.span(
        class="new-icon",
        attrs=@html.Attrs::build().aria_hidden("true"),
        @html.nothing,
      ),
    ),
  ])
}

///|
fn[K] documents_view(
  documents : Documents,
  grid : Html,
  emit : Emit[Msg[K]],
) -> Html {
  let empty = match documents {
    NoDocuments =>
      @html.div(class="empty", [
        @html.p(class="empty-title", "No documents yet"),
        @html.button(
          type_="button",
          class="empty-action",
          on_click=emit(NewRequested),
          "Write the first one",
        ),
      ])
    Listed(query~, matched~) =>
      @html.div(class="empty", attrs=@html.Attrs::build().hidden(matched), [
        @html.p(class="empty-title", "No documents contain “\{query}”"),
        @html.button(
          type_="button",
          class="empty-action",
          on_click=emit(SearchCleared),
          "Clear search",
        ),
      ])
  }
  @html.div(class="documents", [grid, empty])
}

///|
fn[K] grid_size(index : DocumentIndex[K]) -> (Int32, Int32)? {
  match index.grid {
    Some(layout) if !layout.visible.cards.is_empty() =>
      Some(
        (layout.columns.span_width(layout.columns.count), layout.visible.height),
      )
    _ => None
  }
}

///|
pub fn[K : Eq + Hash + Show] view(
  index : Val[DocumentIndex[K]],
  notice~ : Val[Html],
  on_delete~ : Emit[K],
  emit : Emit[Msg[K]],
) -> Val[Html] {
  let header_and_documents = index.map(header_and_documents)
  let header = header_and_documents
    .map(p => p.0)
    .view(h => header_view(h, emit))
  let slots = index.map(slot_inputs).map(slots_for)
  let rows = slots.assoc_by((_, s) => card_slot(s, emit, on_delete), by=s => {
    s.card.key
  })
  let grid = index
    .map(grid_size)
    .view3(slots, rows, (size, slots, rows) => {
      grid_view(emit, size, slots, rows)
    })
  let documents = header_and_documents
    .map(p => p.1)
    .view2(grid, (d, g) => documents_view(d, g, emit))
  let main = header.view3(notice, documents, (header, notice, documents) => {
    @html.main_(id="index", class="index", [
      @html.div(
        id=GRID_WIDTH_ID,
        class="grid-width",
        attrs=@html.Attrs::build().aria_hidden("true"),
        @html.nothing,
      ),
      header,
      notice,
      documents,
    ])
  })
  let measure = index
    .map(to_measure)
    .view(requests => {
      match requests {
        [] => @html.nothing
        requests => card_measure_view(requests)
      }
    })
  let announcement = index
    .map(index => index.announcement)
    .view(said => {
      @html.div(
        class="visually-hidden",
        attrs=@html.Attrs::build().aria_live("polite"),
        said,
      )
    })
  main.view3(measure, announcement, (main, measure, said) => {
    @html.div(class="loomark-index", [main, measure, said])
  })
}
