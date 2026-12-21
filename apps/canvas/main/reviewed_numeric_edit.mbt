///|
/// Reviewed numeric parameter edits for the source-backed Graph DSL canvas.
///
/// A proposal names its semantic target and the facts it depends on. It never
/// carries a lowered edit as authority: every preview and every acceptance
/// re-resolves the proposal against the live, graph-valid source, lowers a
/// fresh edit from the current `GraphDoc`, and evaluates the resulting
/// candidate in an isolated projection before anything is committed.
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
#derive(Eq, Debug)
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
#derive(Eq, Debug)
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
priv enum BlockReason {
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
      "the original target can no longer be identified: " + loss.describe()
    GraphInvalid(message) => "the current source is not graph-valid: " + message
    TargetMissing => "the original target is no longer in the graph"
    TargetChanged => "the target's binding or constructor changed"
    ParameterCount(count) =>
      "expected exactly one matching parameter, found " + count.to_string()
    ParameterNotNumeric => "the parameter is no longer numeric"
    ValueChanged(expected~, actual~) =>
      "the value changed from " + expected + " to " + actual
    NoChange => "the parameter already has the proposed value"
    UnitChanged(expected~, actual~) =>
      "the unit changed from " +
      expected.unwrap_or("(none)") +
      " to " +
      (if actual.is_empty() { "(none)" } else { actual.join(" ") })
    DependencyBroken(consumer~, port~, actual~) =>
      consumer +
      "." +
      port +
      " no longer references the target (now " +
      (if actual.is_empty() { "(missing)" } else { actual.join(", ") }) +
      ")"
    LoweringFailed => "the edit could not be lowered from the current graph"
    RangePinned(index) =>
      "range pin #" + index.to_string() + " protects the edited text"
    DomainPinned(index) =>
      "domain pin #" + index.to_string() + " protects this field"
    PinLost(index, loss) =>
      "pin #" +
      index.to_string() +
      " can no longer be located (" +
      loss.describe() +
      "); review or remove it"
    CandidateRejected(message) => "the candidate failed evaluation: " + message
  }
}

///|
/// The exact change shown to the human. Acceptance requires the freshly
/// lowered edit to equal `lowered` at the same `revision`.
#derive(Eq, Debug)
priv struct NumericEditReview {
  proposal : NumericEditProposal
  revision : Int32
  protection_generation : Int32
  source_before : String
  lowered : @graph_dsl.LoweredGraphEdit
  target_node_id : String
  previous_number : String
  dependency : String?
}

///|
#derive(Eq, Debug)
#warnings("-unused_value")
priv enum ProposalDecision {
  Ready(NumericEditReview)
  Blocked(BlockReason)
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
    Refused(reason) => "Proposal blocked: " + reason.describe()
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
/// Pin one field of the node currently bound to `binding`.
#warnings("-unused_value")
fn SourceBackedGraph::pin_field(
  self : SourceBackedGraph,
  binding : String,
  parameter : String,
) -> Result[Unit, BlockReason] {
  let doc = match self.current_result() {
    Ok(doc) => doc
    Err(message) => return Err(GraphInvalid(message))
  }
  let node = match single_node_with_binding(doc, binding) {
    Some(node) => node
    None => return Err(TargetMissing)
  }
  self.review.add_pin(DomainPin(target=self.capture_target(node), parameter~))
  Ok(())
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
) -> Result[NumericEditProposal, BlockReason] {
  let doc = match self.current_result() {
    Ok(doc) => doc
    Err(message) => return Err(GraphInvalid(message))
  }
  let node = match single_node_with_binding(doc, binding) {
    Some(node) => node
    None => return Err(TargetMissing)
  }
  let param = match params_named(node, parameter) {
    [param] => param
    params => return Err(ParameterCount(params.length()))
  }
  let number = match param_numeric_token(param) {
    Some(token) => token.text()
    None => return Err(ParameterNotNumeric)
  }
  if number == proposed_number {
    return Err(NoChange)
  }
  let expected_unit = match param_token_texts(param, @graph_dsl.Unit) {
    [] => None
    [unit] => Some(unit)
    units => return Err(UnitChanged(expected=None, actual=units))
  }
  Ok({
    source_id: self.source_id,
    target: self.capture_target(node),
    parameter,
    expected_number: number,
    expected_unit,
    proposed_number,
    purpose,
  })
}

///|
/// Resolve a target witness to the node it still identifies in `doc`: the
/// unique node whose binding token is exactly the projected span.
fn resolve_target(
  journal : SourceJournal,
  doc : @graph_dsl.GraphDoc,
  target : ProposalTarget,
) -> Result[@graph_dsl.GraphNode, BlockReason] {
  let span = match
    journal.project(target.binding_span, target.basis, owner=target.binding) {
    Ok(span) => span
    Err(loss) => return Err(TargetContinuity(loss))
  }
  let node = match doc.nodes().filter(node => binding_span_of(node) == span) {
    [node] => node
    _ => return Err(TargetMissing)
  }
  if node.binding() != target.binding ||
    node.constructor_name() != target.constructor_name ||
    single_node_with_binding(doc, target.binding) is None {
    return Err(TargetChanged)
  }
  Ok(node)
}

///|
fn check_dependency(
  doc : @graph_dsl.GraphDoc,
  target_binding : String,
  purpose : ProposalPurpose,
) -> Result[String?, BlockReason] {
  match purpose {
    FieldOnly => Ok(None)
    FeedsInput(consumer~, port~) => {
      let references = match single_node_with_binding(doc, consumer) {
        Some(node) =>
          match params_named(node, port) {
            [param] => param_token_texts(param, @graph_dsl.InputReference)
            _ => []
          }
        None => []
      }
      if references == [target_binding] {
        Ok(Some(consumer + "." + port + " references " + target_binding))
      } else {
        Err(DependencyBroken(consumer~, port~, actual=references))
      }
    }
  }
}

///|
fn check_pins(
  journal : SourceJournal,
  doc : @graph_dsl.GraphDoc,
  pins : Array[ReviewPin],
  target : @graph_dsl.GraphNode,
  parameter : String,
  changes : @text_change.ChangeSet,
) -> BlockReason? {
  for index, pin in pins {
    match pin {
      RangePin(span~, basis~) =>
        match journal.project(span, basis) {
          Err(loss) => return Some(PinLost(index, loss))
          Ok(current) => {
            // A pin outside the document no longer names live characters.
            let pinned = changes.overlaps(current.start, current.end) catch {
              _ => return Some(PinLost(index, RangeEdited))
            }
            if pinned {
              return Some(RangePinned(index))
            }
          }
        }
      DomainPin(target=pinned, parameter=pinned_parameter) =>
        match resolve_target(journal, doc, pinned) {
          // A pin that lost its node is never dropped silently and never
          // authorizes anything: it blocks until a human reviews it.
          Err(TargetContinuity(loss)) => return Some(PinLost(index, loss))
          Err(_) => return Some(PinLost(index, TargetAbsent))
          Ok(pinned_node) =>
            if binding_span_of(pinned_node) == binding_span_of(target) &&
              pinned_parameter == parameter {
              return Some(DomainPinned(index))
            }
        }
    }
  }
  None
}

///|
/// Text-and-role shape of a graph, independent of offsets and ids, used to
/// compare isolated projections.
#derive(Eq, Debug)
#warnings("-unused_value")
priv struct NodeShape {
  binding : String
  constructor_name : String
  params : Array[(String, Array[(String, String)])]
  outputs : Array[String]
}

///|
fn graph_shape(doc : @graph_dsl.GraphDoc) -> Array[NodeShape] {
  doc
  .nodes()
  .iter()
  .map(node => {
    binding: node.binding(),
    constructor_name: node.constructor_name(),
    params: node
    .params()
    .iter()
    .map(param => {
      (
        param.name(),
        param
        .value_tokens()
        .iter()
        .map(token => ("\{token.role()}", token.text()))
        .collect(),
      )
    })
    .collect(),
    outputs: node.output_tokens().iter().map(token => token.text()).collect(),
  })
  .collect()
}

///|
/// Expected candidate shape: `before` with only the target parameter's numeric
/// token replaced.
fn expected_candidate_shape(
  before : Array[NodeShape],
  binding : String,
  parameter : String,
  proposed_number : String,
) -> Array[NodeShape] {
  before.map(node => {
    if node.binding != binding {
      return node
    }
    {
      ..node,
      params: node.params.map(param => {
        let (name, tokens) = param
        if name != parameter {
          return param
        }
        (
          name,
          tokens.map(token => {
            let (role, text) = token
            if role == "\{@graph_dsl.NumericParameter}" {
              (role, proposed_number)
            } else {
              (role, text)
            }
          }),
        )
      }),
    }
  })
}

///|
/// Project `source` with a fresh parser that shares no state with the live
/// attachment.
fn isolated_projection(
  source_id : @diagnostic.SourceId,
  source : String,
) -> Result[@graph_dsl.GraphDoc, String] {
  match @graph_dsl.project_graph_source(source_id, source) {
    Ok(doc) => Ok(doc)
    Err(messages) => Err(messages.join("; "))
  }
}

///|
/// Evaluate the candidate without touching the live attachment: the current
/// source and the candidate are each projected by a fresh, isolated parser
/// (the pinned Loom has no speculative `preview_changes`). The candidate must
/// differ from the current graph only in the target numeric token, and the
/// source diff must be exactly that token's replacement.
fn evaluate_candidate(
  source_id : @diagnostic.SourceId,
  live_doc : @graph_dsl.GraphDoc,
  proposal : NumericEditProposal,
  number_token : @graph_dsl.GraphToken,
  lowered : @graph_dsl.LoweredGraphEdit,
) -> BlockReason? {
  let source = live_doc.source()
  match lowered.replacements() {
    [replacement] =>
      if replacement.start() != number_token.start() ||
        replacement.old_end() != number_token.end() ||
        replacement.new_text() != proposal.proposed_number {
        return Some(CandidateRejected("source diff is not the target token"))
      }
    _ => return Some(CandidateRejected("source diff has several ranges"))
  }
  let expected_source = source.exact_view(end=number_token.start()).to_owned() +
    proposal.proposed_number +
    source.exact_view(start=number_token.end()).to_owned()
  if lowered.new_source() != expected_source {
    return Some(CandidateRejected("source diff changes other text"))
  }
  let before = match isolated_projection(source_id, source) {
    Ok(doc) => doc
    Err(message) => return Some(CandidateRejected(message))
  }
  // The isolated reference and the live attachment must agree on the
  // baseline before the candidate is compared against it.
  if graph_shape(before) != graph_shape(live_doc) {
    return Some(CandidateRejected("live and isolated projections disagree"))
  }
  let candidate = match isolated_projection(source_id, lowered.new_source()) {
    Ok(doc) => doc
    Err(message) => return Some(CandidateRejected(message))
  }
  if graph_shape(candidate) !=
    expected_candidate_shape(
      graph_shape(before),
      proposal.target.binding,
      proposal.parameter,
      proposal.proposed_number,
    ) {
    return Some(CandidateRejected("candidate changes more than the target"))
  }
  match check_dependency(candidate, proposal.target.binding, proposal.purpose) {
    Ok(_) => None
    Err(reason) => Some(reason)
  }
}

///|
/// Resolve `proposal` against the live session and evaluate its candidate.
/// Pure with respect to live state: it reads the attachment, journal and pins
/// and mutates nothing.
fn SourceBackedGraph::evaluate_proposal(
  self : SourceBackedGraph,
  proposal : NumericEditProposal,
) -> ProposalDecision {
  if proposal.source_id != self.source_id {
    return Blocked(WrongSession)
  }
  if self.parser_failure is Some(_) {
    return Blocked(GraphInvalid("the graph parser stopped"))
  }
  // Last-good data may render, but only the current valid graph authorizes.
  let doc = match self.current_result() {
    Ok(doc) => doc
    Err(message) => return Blocked(GraphInvalid(message))
  }
  let node = match resolve_target(self.journal, doc, proposal.target) {
    Ok(node) => node
    Err(reason) => return Blocked(reason)
  }
  let param = match params_named(node, proposal.parameter) {
    [param] => param
    params => return Blocked(ParameterCount(params.length()))
  }
  let number_token = match param_numeric_token(param) {
    Some(token) => token
    None => return Blocked(ParameterNotNumeric)
  }
  if number_token.text() != proposal.expected_number {
    return Blocked(
      ValueChanged(
        expected=proposal.expected_number,
        actual=number_token.text(),
      ),
    )
  }
  if number_token.text() == proposal.proposed_number {
    return Blocked(NoChange)
  }
  let units = param_token_texts(param, @graph_dsl.Unit)
  let unit_matches = match proposal.expected_unit {
    Some(unit) => units == [unit]
    None => units.is_empty()
  }
  if !unit_matches {
    return Blocked(UnitChanged(expected=proposal.expected_unit, actual=units))
  }
  let dependency = match
    check_dependency(doc, proposal.target.binding, proposal.purpose) {
    Ok(dependency) => dependency
    Err(reason) => return Blocked(reason)
  }
  // Always lower from the current GraphDoc; a stale lowered edit is never
  // execution authority.
  let lowered = match
    doc.set_number(
      node=proposal.target.binding,
      param=proposal.parameter,
      value=proposal.proposed_number,
    ) {
    Some(lowered) => lowered
    None => return Blocked(LoweringFailed)
  }
  guard lowered.replacements() is [_] else {
    return Blocked(CandidateRejected("source diff has several ranges"))
  }
  match
    check_pins(
      self.journal,
      doc,
      self.review.pins,
      node,
      proposal.parameter,
      lowered.change_set(),
    ) {
    Some(reason) => return Blocked(reason)
    None => ()
  }
  match
    evaluate_candidate(self.source_id, doc, proposal, number_token, lowered) {
    Some(reason) => return Blocked(reason)
    None => ()
  }
  Ready({
    proposal,
    revision: self.journal.revision,
    protection_generation: self.review.protection_generation,
    source_before: doc.source(),
    lowered,
    target_node_id: node.id(),
    previous_number: number_token.text(),
    dependency,
  })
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
/// Evaluate the pending proposal and open a review for a Ready decision.
fn SourceBackedGraph::preview_pending_proposal(
  self : SourceBackedGraph,
) -> Result[(Int32, NumericEditReview), BlockReason]? {
  let proposal = match self.review.proposal {
    Some(proposal) => proposal
    None => return None
  }
  match self.evaluate_proposal(proposal) {
    Ready(review) => {
      let id = self.review.next_review_id
      self.review.next_review_id = id + 1
      self.review.reviews.set(id, review)
      Some(Ok((id, review)))
    }
    Blocked(reason) => Some(Err(reason))
  }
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
  let review = match self.review.reviews.get(review_id) {
    Some(review) => review
    None => return NeedsReview(ReviewClosed)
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
  let fresh = match self.evaluate_proposal(review.proposal) {
    Ready(fresh) => fresh
    Blocked(reason) => return Refused(reason)
  }
  if fresh != review {
    return NeedsReview(CandidateChanged)
  }
  match fresh.lowered.replacements() {
    [replacement] =>
      Accepted({
        from: replacement.start(),
        to: replacement.old_end(),
        insert: replacement.new_text(),
        source_after: fresh.lowered.new_source(),
      })
    _ => Refused(CandidateRejected("source diff has several ranges"))
  }
}
