///|
/// A UTF-16 source range tracked by the session across accepted source
/// transitions. Spans are half-open `[start, end)` and never empty.
#valtype
#derive(Eq, Debug)
priv struct TrackedSpan {
  start : Int32
  end : Int32
}

///|
/// Project `span` through one accepted change set. `None` means the changes
/// modified the span's characters, so the span has no successor.
///
/// A replacement or deletion modifies the span when its deleted range
/// intersects it; a pure insertion modifies it only when it lands strictly
/// inside. An insertion at `start` lands before the span (the span shifts
/// right); an insertion at `end` lands after it (the span is unchanged). These
/// are `ChangeSet::overlaps` and the default biases of
/// `ChangeSet::project_range`. A span outside the changed document cannot be
/// projected, so it has no successor either.
fn TrackedSpan::through(
  self : TrackedSpan,
  changes : @text_change.ChangeSet,
) -> TrackedSpan? {
  let edited = changes.overlaps(self.start, self.end) catch { _ => true }
  guard !edited else { return None }
  let (start, end) = changes.project_range(self.start, self.end) catch {
    _ => return None
  }
  Some({ start, end, })
}

///|
/// One accepted transition of the session's live source.
///
/// `Edited` is one positional change set — a lowered graph operation or one
/// batch the source editor delivered — whose coordinates are known, so ranges
/// can be projected through it. Only the state after the whole set is
/// observed; no intermediate state between its edits exists. `Reset` replaces
/// the whole source without positional lineage (initial load, Apply,
/// stale-editor reparse, rollback); nothing tracked before a reset survives
/// it, even when the new text is identical.
priv enum SourceTransition {
  Edited(@text_change.ChangeSet)
  Reset
}

///|
#derive(Eq, Debug)
priv enum ContinuityLoss {
  /// The basis revision is newer than the session or older than the retained
  /// journal, so the path from it to the live source cannot be replayed.
  UnknownBasis
  /// A whole-source reset happened after the basis.
  SourceReset
  /// A change set modified the tracked characters after the basis.
  RangeEdited
  /// A graph-valid state after the basis no longer had the target node at its
  /// tracked span, so a later node with the same id is not the same node.
  TargetAbsent
}

///|
fn ContinuityLoss::describe(self : ContinuityLoss) -> String {
  match self {
    UnknownBasis => "the change history since the proposal is unavailable"
    SourceReset => "the source was replaced as a whole since the proposal"
    RangeEdited => "the tracked source range was edited since the proposal"
    TargetAbsent => "the target left the graph since the proposal"
  }
}

///|
/// Retained transitions. A basis older than this window cannot be replayed and
/// fails closed.
const SOURCE_JOURNAL_CAPACITY : Int32 = 256

///|
/// One journal entry: the transition and, once it settled graph-valid, the
/// `(binding, binding span)` pairs of the resulting graph.
priv struct JournalEntry {
  transition : SourceTransition
  mut settled_nodes : Array[(String, TrackedSpan)]?
}

///|
/// Session-owned ordered history of source transitions. `revision` counts every
/// accepted transition, whether or not the resulting source is graph-valid, so
/// intermediate positions across invalid states stay replayable.
priv struct SourceJournal {
  mut revision : Int32
  /// Revision preceding `entries[0]`.
  mut first_retained : Int32
  entries : Array[JournalEntry]
}

///|
fn SourceJournal::new() -> SourceJournal {
  { revision: 0, first_retained: 0, entries: [], }
}

///|
fn SourceJournal::record(
  self : SourceJournal,
  transition : SourceTransition,
) -> Unit {
  self.entries.push({ transition, settled_nodes: None, })
  self.revision += 1
  if self.entries.length() > SOURCE_JOURNAL_CAPACITY {
    ignore(self.entries.remove(0))
    self.first_retained += 1
  }
}

///|
/// Record the graph-valid bindings the latest transition settled to.
fn SourceJournal::observe_settled(
  self : SourceJournal,
  nodes : Array[(String, TrackedSpan)],
) -> Unit {
  match self.entries.last() {
    Some(entry) => entry.settled_nodes = Some(nodes)
    None => ()
  }
}

///|
/// Project `span`, captured at `basis`, to the live revision.
///
/// With `owner`, the span is the binding token of binding `owner`, which must
/// still bind exactly that span in every graph-valid state since the basis.
/// Invalid intermediate states carry no evidence either way.
fn SourceJournal::project(
  self : SourceJournal,
  span : TrackedSpan,
  basis : Int32,
  owner? : String,
) -> Result[TrackedSpan, ContinuityLoss] {
  guard basis >= self.first_retained && basis <= self.revision else {
    return Err(UnknownBasis)
  }
  for rest = self.entries[basis - self.first_retained:], current = span {
    match rest {
      [] => break Ok(current)
      [entry, .. tail] => {
        let next = match entry.transition {
          Reset => break Err(SourceReset)
          Edited(changes) =>
            match current.through(changes) {
              Some(next) => next
              None => break Err(RangeEdited)
            }
        }
        if owner is Some(binding) &&
          entry.settled_nodes is Some(nodes) &&
          !nodes.contains((binding, next)) {
          break Err(TargetAbsent)
        }
        continue tail, next
      }
    }
  }
}
