///|
/// Reviewed numeric parameter edits for the source-backed Graph DSL canvas.
///
/// A proposal names its semantic target and the facts it depends on. It never
/// carries a lowered edit as authority: every preview and every acceptance
/// re-resolves the proposal against the live, graph-valid source, lowers a
/// fresh edit from the current `GraphDoc`, and evaluates the resulting
/// candidate via `LiveGraph::preview_changes` before anything is committed.
///
/// Identity continuity is witnessed by the session journal, not by the Graph
/// DSL id string. The id is evidence in neither direction: a reset or a
/// recreated binding can be issued the same `node#<n>:<binding>` id, and a
/// one-transaction line move can give a surviving node a new one. Instead the
/// target's binding-token span is projected through every recorded transition
/// since the proposal's basis, and every graph-valid state since must still
/// bind that span to the same binding. A whole-source reset, any edit to the
/// span, or a valid state without the binding ends continuity, even if an
/// identical binding reappears afterwards.

///|
/// Why the proposed change is wanted, and therefore which facts it needs.
#derive(Eq)
priv enum ProposalPurpose {
  /// Change the node because it currently feeds `consumer.port`; requires that
  /// input to keep referencing the target.
  FeedsInput(consumer~ : String, port~ : String)
  /// Change the field itself, independent of the target's connections.
  FieldOnly
}

///|
/// Identity evidence captured at the proposal basis.
#derive(Eq, Debug)
priv struct ProposalTarget {
  binding : String
  constructor_name : String
  binding_span : TrackedSpan
  basis : Int32
}

///|
#derive(Eq)
priv struct NumericEditProposal {
  source_id : @diagnostic.SourceId
  target : ProposalTarget
  parameter : String
  expected_number : String
  expected_unit : String?
  proposed_number : String
  purpose : ProposalPurpose
}

///|
/// Session protection rules. Both pins capture the revision they were taken at
/// and are projected through the journal before every use.
#derive(Eq, Debug)
#warnings("-unused_value")
priv enum ReviewPin {
  /// Protects the characters of a source range.
  RangePin(span~ : TrackedSpan, basis~ : Int32)
  /// Protects one semantic field wherever its node moves.
  DomainPin(target~ : ProposalTarget, parameter~ : String)
}

///|
#derive(Eq, Debug)
priv suberror BlockReason {
  WrongSession
  TargetContinuity(ContinuityLoss)
  GraphInvalid(String)
  TargetMissing
  TargetChanged
  ParameterCount(Int32)
  ParameterNotNumeric
  ValueChanged(expected~ : String, actual~ : String)
  /// The proposed value equals the current one; accepting would change no
  /// text but still add an Undo step.
  NoChange
  UnitChanged(expected~ : String?, actual~ : Array[String])
  DependencyBroken(consumer~ : String, port~ : String, actual~ : Array[String])
  LoweringFailed
  RangePinned(Int32)
  DomainPinned(Int32)
  PinLost(Int32, ContinuityLoss)
  CandidateRejected(String)
}

///|
fn BlockReason::describe(self : BlockReason) -> String {
  match self {
    WrongSession => "the proposal belongs to another document session"
    TargetContinuity(loss) =>
      "the original target can no longer be identified: \{loss.describe()}"
    GraphInvalid(message) => "the current source is not graph-valid: \{message}"
    TargetMissing => "the original target is no longer in the graph"
    TargetChanged => "the target's binding or constructor changed"
    ParameterCount(count) =>
      "expected exactly one matching parameter, found \{count}"
    ParameterNotNumeric => "the parameter is no longer numeric"
    ValueChanged(expected~, actual~) =>
      "the value changed from \{expected} to \{actual}"
    NoChange => "the parameter already has the proposed value"
    UnitChanged(expected~, actual~) => {
      let before = expected.unwrap_or("(none)")
      let after = if actual.is_empty() { "(none)" } else { actual.join(" ") }
      "the unit changed from \{before} to \{after}"
    }
    DependencyBroken(consumer~, port~, actual~) => {
      let now = if actual.is_empty() { "(missing)" } else { actual.join(", ") }
      "\{consumer}.\{port} no longer references the target (now \{now})"
    }
    LoweringFailed => "the edit could not be lowered from the current graph"
    RangePinned(index) => "range pin #\{index} protects the edited text"
    DomainPinned(index) => "domain pin #\{index} protects this field"
    PinLost(index, loss) =>
      "pin #\{index} can no longer be located (\{loss.describe()}); review or remove it"
    CandidateRejected(message) => "the candidate failed evaluation: \{message}"
  }
}

///|
/// The single editor change an accepted review authorizes, in UTF-16 offsets
/// of `source_before`.
#derive(Eq, Debug)
priv struct ReviewedChange {
  from : Int32
  to : Int32
  insert : String
  source_after : String
}

///|
/// The exact change shown to the human. Acceptance requires a fresh evaluation
/// to reproduce an equal review at the same `revision`.
#derive(Eq)
priv struct NumericEditReview {
  proposal : NumericEditProposal
  revision : Int32
  protection_generation : Int32
  source_before : String
  change : ReviewedChange
  target_node_id : String
  previous_number : String
  dependency : String?
}

///|
#derive(Eq, Debug)
priv enum StaleReason {
  /// The review was already accepted, discarded or refused.
  ReviewClosed
  /// A source transition happened after the review was shown.
  SourceChanged
  /// Re-lowering produced a different edit from the one reviewed.
  CandidateChanged
  /// A pin was added or removed after the review was shown.
  ProtectionChanged
  /// The editor buffer no longer equals the reviewed source.
  EditorDiverged
}

///|
#derive(Eq, Debug)
#warnings("-unused_value")
priv enum AcceptOutcome {
  Accepted(ReviewedChange)
  /// The old approval cannot be used; a fresh preview may be requested.
  NeedsReview(StaleReason)
  Refused(BlockReason)
}

///|
fn AcceptOutcome::describe(self : AcceptOutcome) -> String {
  match self {
    Accepted(_) => "Accepted the reviewed change through graph-dsl source."
    NeedsReview(ReviewClosed) =>
      "This review is closed; refresh the preview to review again."
    NeedsReview(SourceChanged) =>
      "The source changed after this review; refresh the preview to review the current change."
    NeedsReview(CandidateChanged) =>
      "The change to apply differs from the reviewed change; refresh the preview."
    NeedsReview(ProtectionChanged) =>
      "Protection rules changed after this review; refresh the preview."
    NeedsReview(EditorDiverged) =>
      "The editor holds newer text than this review; refresh the preview."
    Refused(reason) => "Proposal blocked: \{reason.describe()}"
  }
}

///|
/// Session-owned review state: the pending proposal, open reviews, and pins.
priv struct ReviewSession {
  mut proposal : NumericEditProposal?
  mut next_review_id : Int32
  reviews : Map[Int32, NumericEditReview]
  pins : Array[ReviewPin]
  /// Bumped on every pin change so an approval never survives a protection
  /// change, even one that was later reverted.
  mut protection_generation : Int32
  /// Set once the session captures its first binding witness (a proposal or
  /// a Domain Pin); from then on every settle records its bindings.
  mut tracking_bindings : Bool
}

///|
fn ReviewSession::new() -> ReviewSession {
  {
    proposal: None,
    next_review_id: 1,
    reviews: {},
    pins: [],
    protection_generation: 0,
    tracking_bindings: false,
  }
}

///|
fn ReviewSession::add_pin(self : ReviewSession, pin : ReviewPin) -> Unit {
  self.pins.push(pin)
  self.protection_generation += 1
}

///|
/// Pins are created by the whitebox acceptance matrix only; this slice adds no
/// pin UI.
#warnings("-unused_value")
fn ReviewSession::clear_pins(self : ReviewSession) -> Unit {
  self.pins.clear()
  self.protection_generation += 1
}

///|
/// Pin a source range of the live source.
#warnings("-unused_value")
fn SourceBackedGraph::pin_range(
  self : SourceBackedGraph,
  start : Int32,
  end : Int32,
) -> Unit {
  self.review.add_pin(
    RangePin(span={ start, end, }, basis=self.journal.revision),
  )
}

///|
fn SourceBackedGraph::require_valid_doc(
  self : SourceBackedGraph,
) -> @graph_dsl.GraphDoc raise BlockReason {
  match self.current_result() {
    Ok(doc) => doc
    Err(message) => raise GraphInvalid(message)
  }
}

///|
/// Pin one field of the node currently bound to `binding`.
#warnings("-unused_value")
fn SourceBackedGraph::pin_field(
  self : SourceBackedGraph,
  binding : String,
  parameter : String,
) -> Unit raise BlockReason {
  let doc = self.require_valid_doc()
  guard single_node_with_binding(doc, binding) is Some(node) else {
    raise TargetMissing
  }
  self.review.add_pin(DomainPin(target=self.capture_target(node), parameter~))
}

///|
fn single_node_with_binding(
  doc : @graph_dsl.GraphDoc,
  binding : String,
) -> @graph_dsl.GraphNode? {
  let matches = doc.nodes().filter(node => node.binding() == binding)
  match matches {
    [node] => Some(node)
    _ => None
  }
}

///|
fn params_named(
  node : @graph_dsl.GraphNode,
  name : String,
) -> Array[@graph_dsl.GraphParam] {
  node.params().iter().filter(param => param.name() == name).collect()
}

///|
fn param_token_texts(
  param : @graph_dsl.GraphParam,
  role : @graph_dsl.GraphTokenRole,
) -> Array[String] {
  param
  .value_tokens()
  .iter()
  .filter(token => token.role() == role)
  .map(token => token.text())
  .collect()
}

///|
fn param_numeric_token(param : @graph_dsl.GraphParam) -> @graph_dsl.GraphToken? {
  match
    param
    .value_tokens()
    .filter(token => token.role() == @graph_dsl.NumericParameter) {
    [token] => Some(token)
    _ => None
  }
}

///|
fn binding_span_of(node : @graph_dsl.GraphNode) -> TrackedSpan {
  let token = node.binding_token()
  { start: token.start(), end: token.end(), }
}

///|
fn SourceBackedGraph::capture_target(
  self : SourceBackedGraph,
  node : @graph_dsl.GraphNode,
) -> ProposalTarget {
  // The basis state itself is valid and owns the binding; later settles are
  // recorded because tracking is now on.
  self.review.tracking_bindings = true
  let basis = self.journal.revision
  {
    binding: node.binding(),
    constructor_name: node.constructor_name(),
    binding_span: binding_span_of(node),
    basis,
  }
}

///|
/// Capture a proposal from the live, graph-valid source.
fn SourceBackedGraph::propose_numeric_edit(
  self : SourceBackedGraph,
  binding : String,
  parameter : String,
  proposed_number : String,
  purpose : ProposalPurpose,
) -> NumericEditProposal raise BlockReason {
  let doc = self.require_valid_doc()
  guard single_node_with_binding(doc, binding) is Some(node) else {
    raise TargetMissing
  }
  let matched_params = params_named(node, parameter)
  guard matched_params is [param] else {
    raise ParameterCount(matched_params.length())
  }
  guard param_numeric_token(param) is Some(token) else {
    raise ParameterNotNumeric
  }
  let number = token.text()
  guard number != proposed_number else { raise NoChange }
  let expected_unit = match param_token_texts(param, @graph_dsl.Unit) {
    [] => None
    [unit] => Some(unit)
    units => raise UnitChanged(expected=None, actual=units)
  }
  {
    source_id: self.source_id,
    target: self.capture_target(node),
    parameter,
    expected_number: number,
    expected_unit,
    proposed_number,
    purpose,
  }
}

///|
/// Resolve a target witness to the node it still identifies in `doc`: the
/// unique node whose binding token is exactly the projected span.
fn resolve_target(
  journal : SourceJournal,
  doc : @graph_dsl.GraphDoc,
  target : ProposalTarget,
) -> @graph_dsl.GraphNode raise BlockReason {
  let span = match
    journal.project(target.binding_span, target.basis, owner=target.binding) {
    Ok(span) => span
    Err(loss) => raise TargetContinuity(loss)
  }
  guard doc.nodes().filter(node => binding_span_of(node) == span) is [node] else {
    raise TargetMissing
  }
  guard node.binding() == target.binding &&
    node.constructor_name() == target.constructor_name &&
    single_node_with_binding(doc, target.binding) is Some(_) else {
    raise TargetChanged
  }
  node
}

///|
fn check_dependency(
  doc : @graph_dsl.GraphDoc,
  target_binding : String,
  purpose : ProposalPurpose,
) -> String? raise BlockReason {
  match purpose {
    FieldOnly => None
    FeedsInput(consumer~, port~) => {
      let references = if single_node_with_binding(doc, consumer) is Some(node) &&
        params_named(node, port) is [param] {
        param_token_texts(param, @graph_dsl.InputReference)
      } else {
        []
      }
      guard references == [target_binding] else {
        raise DependencyBroken(consumer~, port~, actual=references)
      }
      Some("\{consumer}.\{port} references \{target_binding}")
    }
  }
}

///|
fn check_pins(
  journal : SourceJournal,
  doc : @graph_dsl.GraphDoc,
  pins : ArrayView[ReviewPin],
  target : @graph_dsl.GraphNode,
  parameter : String,
  changes : @text_change.ChangeSet,
) -> Unit raise BlockReason {
  for index, pin in pins {
    match pin {
      RangePin(span~, basis~) =>
        match journal.project(span, basis) {
          Err(loss) => raise PinLost(index, loss)
          Ok(current) => {
            // A pin outside the document no longer names live characters.
            let pinned = changes.overlaps(current.start, current.end) catch {
              _ => raise PinLost(index, RangeEdited)
            }
            if pinned {
              raise RangePinned(index)
            }
          }
        }
      DomainPin(target=pinned, parameter=pinned_parameter) => {
        let pinned_node = resolve_target(journal, doc, pinned) catch {
          // A pin that lost its node is never dropped silently and never
          // authorizes anything: it blocks until a human reviews it.
          TargetContinuity(loss) => raise PinLost(index, loss)
          _ => raise PinLost(index, TargetAbsent)
        }
        if binding_span_of(pinned_node) == binding_span_of(target) &&
          pinned_parameter == parameter {
          raise DomainPinned(index)
        }
      }
    }
  }
}

///|
fn same_output_tokens(
  a : ArrayView[@graph_dsl.GraphToken],
  b : ArrayView[@graph_dsl.GraphToken],
) -> Bool {
  for xs = a, ys = b {
    match (xs, ys) {
      ([], []) => break true
      ([x, .. x_tail], [y, .. y_tail]) =>
        if x.role() == y.role() && x.text() == y.text() {
          continue x_tail, y_tail
        } else {
          break false
        }
      _ => break false
    }
  }
}

///|
fn match_param_tokens(
  a : ArrayView[@graph_dsl.GraphToken],
  b : ArrayView[@graph_dsl.GraphToken],
  expected_number : String?,
) -> Int32? {
  for xs = a, ys = b, overrides = 0 {
    match (xs, ys) {
      ([], []) => break Some(overrides)
      ([x, .. x_tail], [y, .. y_tail]) =>
        match (expected_number, x.role()) {
          (Some(num), @graph_dsl.NumericParameter) =>
            if x.role() == y.role() && y.text() == num {
              continue x_tail, y_tail, overrides + 1
            } else {
              break None
            }
          _ =>
            if x.role() == y.role() && x.text() == y.text() {
              continue x_tail, y_tail, overrides
            } else {
              break None
            }
        }
      _ => break None
    }
  }
}

///|
fn match_node_params(
  a : ArrayView[@graph_dsl.GraphParam],
  b : ArrayView[@graph_dsl.GraphParam],
  numeric_override : (String, String)?,
) -> Int32? {
  for xs = a, ys = b, overrides = 0 {
    match (xs, ys) {
      ([], []) => break Some(overrides)
      ([x, .. x_tail], [y, .. y_tail]) => {
        let expected_number = match numeric_override {
          Some((param_name, proposed_number)) if x.name() == param_name =>
            Some(proposed_number)
          _ => None
        }
        guard x.name() == y.name() && x.value_kind() == y.value_kind() else {
          break None
        }
        match
          match_param_tokens(
            x.value_tokens()[:],
            y.value_tokens()[:],
            expected_number,
          ) {
          Some(count) => continue x_tail, y_tail, overrides + count
          None => break None
        }
      }
      _ => break None
    }
  }
}

///|
/// Compare two graphs by binding, constructor, parameters (names, value kinds,
/// and token roles/texts), and outputs (ignoring offsets and ids). When
/// `numeric_override` is provided, requires exactly one matching numeric token
/// on the target `(binding, parameter)` to equal `proposed_number`.
fn graph_docs_match(
  before : @graph_dsl.GraphDoc,
  after : @graph_dsl.GraphDoc,
  numeric_override? : (String, String, String),
) -> Bool {
  let expected_overrides = match numeric_override {
    Some(_) => 1
    None => 0
  }
  for xs = before.nodes()[:], ys = after.nodes()[:], overrides = 0 {
    match (xs, ys) {
      ([], []) => break overrides == expected_overrides
      ([x, .. x_tail], [y, .. y_tail]) => {
        let param_override = match numeric_override {
          Some((binding, parameter, proposed_number)) if x.binding() == binding =>
            Some((parameter, proposed_number))
          _ => None
        }
        guard x.binding() == y.binding() &&
          x.constructor_name() == y.constructor_name() &&
          same_output_tokens(x.output_tokens()[:], y.output_tokens()[:]) else {
          break false
        }
        match match_node_params(x.params()[:], y.params()[:], param_override) {
          Some(count) => continue x_tail, y_tail, overrides + count
          None => break false
        }
      }
      _ => break false
    }
  }
}

///|
/// Evaluate the candidate speculatively via `LiveGraph::preview_changes`
/// without mutating the live graph. The candidate must differ from the current
/// graph only in the target numeric token.
fn evaluate_candidate(
  live : @graph_dsl.LiveGraph,
  live_doc : @graph_dsl.GraphDoc,
  proposal : NumericEditProposal,
  changes : @text_change.ChangeSet,
) -> Unit raise BlockReason {
  let preview_state = live.preview_changes(changes) catch {
    @loom.SourceMismatch =>
      raise CandidateRejected("live parser source diverged from graph document")
  }
  let candidate = match preview_state {
    Current(doc) => doc
    Rejected(reason~, ..) =>
      raise CandidateRejected(graph_rejection_messages(reason).join("; "))
  }
  guard graph_docs_match(
    live_doc,
    candidate,
    numeric_override=(
      proposal.target.binding,
      proposal.parameter,
      proposal.proposed_number,
    ),
  ) else {
    raise CandidateRejected("candidate changes more than the target")
  }
  ignore(check_dependency(candidate, proposal.target.binding, proposal.purpose))
}

///|
/// Resolve `proposal` against the live session and evaluate its candidate.
/// Pure with respect to live state: it reads the live graph, journal and pins
/// and mutates nothing.
fn SourceBackedGraph::evaluate_proposal(
  self : SourceBackedGraph,
  proposal : NumericEditProposal,
) -> NumericEditReview raise BlockReason {
  guard proposal.source_id == self.source_id else { raise WrongSession }
  guard self.parser is Live(_) else {
    raise GraphInvalid("the graph parser stopped")
  }
  // Last-good data may render, but only the current valid graph authorizes.
  let doc = self.require_valid_doc()
  let node = resolve_target(self.journal, doc, proposal.target)
  let matched_params = params_named(node, proposal.parameter)
  guard matched_params is [param] else {
    raise ParameterCount(matched_params.length())
  }
  guard param_numeric_token(param) is Some(number_token) else {
    raise ParameterNotNumeric
  }
  guard number_token.text() == proposal.expected_number else {
    raise ValueChanged(
      expected=proposal.expected_number,
      actual=number_token.text(),
    )
  }
  guard number_token.text() != proposal.proposed_number else { raise NoChange }
  let units = param_token_texts(param, @graph_dsl.Unit)
  let unit_matches = match proposal.expected_unit {
    Some(unit) => units == [unit]
    None => units.is_empty()
  }
  guard unit_matches else {
    raise UnitChanged(expected=proposal.expected_unit, actual=units)
  }
  let dependency = check_dependency(
    doc,
    proposal.target.binding,
    proposal.purpose,
  )
  // Always lower from the current GraphDoc; a stale lowered edit is never
  // execution authority.
  guard doc.set_number(
      node=proposal.target.binding,
      param=proposal.parameter,
      value=proposal.proposed_number,
    )
    is Some(lowered) else {
    raise LoweringFailed
  }
  guard lowered.replacements() is [replacement] else {
    raise CandidateRejected("source diff has several ranges")
  }
  guard replacement.start() == number_token.start() &&
    replacement.old_end() == number_token.end() &&
    replacement.new_text() == proposal.proposed_number else {
    raise CandidateRejected("source diff is not the target token")
  }
  let changes = lowered.change_set()
  check_pins(
    self.journal,
    doc,
    self.review.pins[:],
    node,
    proposal.parameter,
    changes,
  )
  evaluate_candidate(self.live, doc, proposal, changes)
  {
    proposal,
    revision: self.journal.revision,
    protection_generation: self.review.protection_generation,
    source_before: doc.source(),
    change: {
      from: replacement.start(),
      to: replacement.old_end(),
      insert: replacement.new_text(),
      source_after: lowered.new_source(),
    },
    target_node_id: node.id(),
    previous_number: number_token.text(),
    dependency,
  }
}

///|
/// Replace the session's pending proposal. Open reviews belong to the
/// previous proposal and are closed.
fn SourceBackedGraph::set_pending_proposal(
  self : SourceBackedGraph,
  proposal : NumericEditProposal?,
) -> Unit {
  self.review.proposal = proposal
  self.review.reviews.clear()
}

///|
/// Evaluate the pending proposal and open a review on success.
fn SourceBackedGraph::preview_pending_proposal(
  self : SourceBackedGraph,
) -> (Int32, NumericEditReview)? raise BlockReason {
  guard self.review.proposal is Some(proposal) else { return None }
  let review = self.evaluate_proposal(proposal)
  let id = self.review.next_review_id
  self.review.next_review_id = id + 1
  self.review.reviews.set(id, review)
  Some((id, review))
}

///|
fn SourceBackedGraph::discard_review(
  self : SourceBackedGraph,
  review_id : Int32,
) -> Unit {
  self.review.reviews.remove(review_id)
}

///|
/// Authorize one open review against the editor buffer `editor_doc`, read in
/// the same synchronous turn that will dispatch the returned change.
///
/// The review is closed first, so it can never apply twice. Acceptance needs
/// the live revision and protection generation the human reviewed, an editor
/// buffer equal to the reviewed source, and a fresh evaluation that reproduces
/// exactly the reviewed edit. The returned change is committed by the editor,
/// the authoritative mutation path; the adapter follows through the ordinary
/// editor-change path like any human edit.
fn SourceBackedGraph::accept_review(
  self : SourceBackedGraph,
  review_id : Int32,
  editor_doc : String,
) -> AcceptOutcome {
  guard self.review.reviews.get(review_id) is Some(review) else {
    return NeedsReview(ReviewClosed)
  }
  self.review.reviews.remove(review_id)
  if review.revision != self.journal.revision {
    return NeedsReview(SourceChanged)
  }
  if review.protection_generation != self.review.protection_generation {
    return NeedsReview(ProtectionChanged)
  }
  if editor_doc != review.source_before || editor_doc != self.source {
    return NeedsReview(EditorDiverged)
  }
  try self.evaluate_proposal(review.proposal) catch {
    reason => Refused(reason)
  } noraise {
    fresh =>
      if fresh != review {
        NeedsReview(CandidateChanged)
      } else {
        Accepted(fresh.change)
      }
  }
}
