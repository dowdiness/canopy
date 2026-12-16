// Functional core: packs cards into columns from heights the shell measured.
// The browser breaks and clamps card text; this code never predicts a height.

///|
/// Space between cards, in both axes.
const GAP : Int32 = 14

///|
/// Empty column height a wide card may leave beneath it before it is placed
/// at one column instead.
const FALLBACK_GAP : Int32 = 60

///|
/// A document as the index lists it, resolved by the host with the same
/// states its Recent documents entry shows.
#derive(Eq)
pub(all) struct Seed[K] {
  /// The host's own key for the document, handed back by `on_delete` and
  /// unique among the listed documents. Its text names the card's elements,
  /// so no two keys may read the same.
  key : K
  /// Where choosing the card leads.
  href : String
  text : String
  /// When the document last changed, as its Change time. A later one on
  /// return means the document changed while it was open.
  changed_at : Double
  status : @recent_documents.RowStatus
  deletion : @recent_documents.DeletionAvailability
  opening : OpeningStatus
}

///|
#derive(Eq)
pub(all) enum OpeningStatus {
  Idle
  Loading
  Retryable
}

///|
pub extend OpeningStatus with Eq::{equal, not_equal}

///|
pub extend Seed with Eq::{equal, not_equal}

///|
/// What a card says about its document besides its text. Every notice is
/// drawn over the card, so a card measures the same whatever it says.
#derive(Eq, Hash)
priv enum Notice {
  Quiet
  NotSaved
  Progress(String)
  Problem(String)
}

///|
/// What a card lets its reader do.
#derive(Eq, Hash)
priv enum Actions {
  ChooseOrDelete
  /// Deleting is not available now, as in Recent documents.
  ChooseOnly
  /// The document is being deleted; it stays in place until it is gone.
  Neither
}

///|
fn[K] notice_of(seed : Seed[K]) -> Notice {
  match (seed.deletion, seed.opening, seed.status) {
    (Pending, _, _) => Progress("Deleting")
    (Failed(_), _, _) => Problem("Delete failed")
    (Available(_) | Blocked, Loading, _) => Progress("Loading document")
    (Available(_) | Blocked, Retryable, _) => Problem("Retry opening")
    (Available(_) | Blocked, Idle, Unsaved) => NotSaved
    (Available(_) | Blocked, Idle, Saved) => Quiet
  }
}

///|
fn actions_of(deletion : @recent_documents.DeletionAvailability) -> Actions {
  match deletion {
    Available(_) | Failed(_) => ChooseOrDelete
    Blocked => ChooseOnly
    Pending => Neither
  }
}

///|
/// A listed document with its Document lead, parsed once when its text is set.
#derive(Eq, Hash)
priv struct Card[K] {
  key : K
  href : String
  text : String
  changed_at : Double
  lead : @document_lead.DocumentLead
  japanese : Bool
  /// `text` as search matches against it.
  search_text : @text_search.Searchable
  notice : Notice
  actions : Actions
}

///|
/// Make a card for `seed`, reusing the lead and search text of `previous`
/// when its text is the same, so only a changed text is parsed again.
fn[K] Card::of(seed : Seed[K], previous : Card[K]?) -> Card[K] {
  let (lead, search_text, japanese) = match previous {
    Some(card) if card.text == seed.text =>
      (card.lead, card.search_text, card.japanese)
    _ =>
      (
        @document_lead.extract(seed.text),
        @text_search.Searchable::of(seed.text),
        is_japanese(seed.text),
      )
  }
  {
    key: seed.key,
    href: seed.href,
    text: seed.text,
    changed_at: seed.changed_at,
    lead,
    japanese,
    search_text,
    notice: notice_of(seed),
    actions: actions_of(seed.deletion),
  }
}

///|
/// Cards for `seeds` in their order, built on the cards of `previous`.
fn[K : Eq + Hash] cards_of(
  seeds : ArrayView[Seed[K]],
  previous : Array[Card[K]],
) -> Array[Card[K]] {
  // Keys are unique. Only displaced cards need an entry for another position.
  let displaced : Map[K, Card[K]] = Map([])
  for i, card in previous {
    if i >= seeds.length() || seeds[i].key != card.key {
      displaced[card.key] = card
    }
  }
  seeds.mapi((i, seed) => {
    let old = match previous.get(i) {
      Some(card) if card.key == seed.key => Some(card)
      _ => displaced.get(seed.key)
    }
    Card::of(seed, old)
  })
}

///|
/// What a card is called where it has no room for its text: its lead, or
/// `Empty document`.
fn[K] card_label(card : Card[K]) -> String {
  match card.lead.primary() {
    "" => "Empty document"
    primary => primary
  }
}

///|
fn is_japanese(text : String) -> Bool {
  text.iter().any(c => c.to_int() >= 0x3040 && c.to_int() < 0x3100)
}

///|
/// Long code and long cards read better across two columns.
fn is_wide(lead : @document_lead.DocumentLead) -> Bool {
  if lead.form() is Code {
    lead.primary().split("\n").any(line => line.length() > 44)
  } else {
    lead.description().length() > 200
  }
}

///|
/// The column grid that fits `grid_width` with columns at least `min_column`
/// wide.
#derive(Eq)
priv struct Columns {
  count : Int32
  width : Int32
}

///|
fn columns_for(grid_width~ : Int32, min_column~ : Int32) -> Columns {
  let count = ((grid_width + GAP) / (min_column + GAP)).max(1)
  { count, width: (grid_width - GAP * (count - 1)) / count, }
}

///|
/// The width of a card spanning `span` columns.
fn Columns::span_width(self : Columns, span : Int32) -> Int32 {
  span * self.width + (span - 1) * GAP
}

///|
/// Both the offscreen drawing and its cache key.
#derive(Eq, Hash)
priv struct CardMeasure {
  width : Int32
  lead : @document_lead.DocumentLead
  japanese : Bool
}

///|
/// Whether `card` may take two columns in `columns`.
fn[K] may_be_wide(card : Card[K], columns : Columns) -> Bool {
  columns.count >= 3 && is_wide(card.lead)
}

///|
fn[K] Card::measure(self : Card[K], width : Int32) -> CardMeasure {
  { width, lead: self.lead, japanese: self.japanese, }
}

///|
#derive(Eq)
priv struct Placed[K] {
  card : Card[K]
  rect : CardRect
}

///|
#derive(Eq)
priv struct Packed[K] {
  cards : Array[Placed[K]]
  height : Int32
}

///|
#derive(Eq)
priv struct CardLayout[K] {
  all : Packed[K]
  visible : Packed[K]
  columns : Columns
  /// The immutable measurements used for this frame, including filtered cards.
  heights : @hashmap.HashMap[CardMeasure, Int32]
}

///|
/// Pack measured cards into the column grid with skyline Bottom-Left
/// placement. A search during remeasurement may include new drawings that
/// the displayed frame cannot size yet. Never guess their dimensions.
///
/// Cards keep their order; each lands at the lowest, then leftmost, column
/// start where it fits. A wide card whose placement would trap more than
/// `FALLBACK_GAP` pixels of column height is placed at one column.
/// Every card is packed one gap wider and taller than it is drawn.
fn[K] pack_cards(
  cards : Array[Card[K]],
  columns : Columns,
  heights : @hashmap.HashMap[CardMeasure, Int32],
) -> Packed[K] {
  let step = columns.width + GAP
  let starts = Array::makei(columns.count, i => i * step)
  let packer = try! @skyline.Packer(width=columns.count * step)
  let placed = []
  for card in cards {
    guard heights.get(card.measure(columns.width)) is Some(narrow) else {
      continue
    }
    let (span, height) = if may_be_wide(card, columns) {
      guard heights.get(card.measure(columns.span_width(2))) is Some(wide) else {
        continue
      }
      let size = try! @skyline.Size(width=2 * step, height=wide + GAP)
      if (try! packer.preview(size, allowed_x=starts)) is Some(preview) &&
        preview.trapped_area <= FALLBACK_GAP.to_int64() * step.to_int64() {
        (2, wide)
      } else {
        (1, narrow)
      }
    } else {
      (1, narrow)
    }
    let size = try! @skyline.Size(width=span * step, height=height + GAP)
    let placement = try! packer.place_constrained(size, starts)
    placed.push(Placed::{
      card,
      rect: {
        left: placement.x,
        top: placement.y,
        width: columns.span_width(span),
        height,
      },
    })
  }
  { cards: placed, height: (packer.height() - GAP).max(0), }
}

///|
fn[K : Eq] focus_at(cards : Array[Placed[K]], focused : K?) -> Int32 {
  guard focused is Some(key) else { return 0 }
  cards.search_by(c => c.card.key == key).unwrap_or(0)
}
