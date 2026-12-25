///|
const REVIEW_SOURCE = "osc = sine(freq: 440Hz)\nsub = sine(freq: 440Hz)\nbus = lowpass(input: osc, cutoff: 1800Hz) -> audio"

///|
const OSC_LINE = "osc = sine(freq: 440Hz)\n"

///|
const SUB_LINE = "sub = sine(freq: 440Hz)\n"

///|
fn review_fixture(source : String) -> (Int32, SourceBackedGraph) {
  let handle = create_source_graph(source)
  match source_graph_by_handle(handle) {
    Some(graph) => (handle, graph)
    None => abort("expected source graph handle")
  }
}

///|
/// Apply one editor batch (changes in pre-batch coordinates) the way the
/// CodeMirror listener does.
fn editor_edit(
  graph : SourceBackedGraph,
  changes : Array[@codemirror.ChangeDelta],
) -> Unit {
  let edits : Array[@text_change.Edit] = changes.map(change => {
    start: change.from,
    end: change.to,
    text: change.insert,
  })
  let final_doc = @text_change.ChangeSet(source=graph.source(), edits~).apply(
    graph.source(),
  ) catch {
    error => abort("editor batch does not fit: \{error}")
  }
  ignore(graph.apply_codemirror_changes(changes, final_doc)) catch {
    error => abort("editor change failed: " + error.to_string())
  }
}

///|
fn change(from : Int32, to : Int32, insert : String) -> @codemirror.ChangeDelta {
  @codemirror.ChangeDelta::new(from, to, insert)
}

///|
fn osc_proposal(
  graph : SourceBackedGraph,
  purpose : ProposalPurpose,
) -> NumericEditProposal {
  graph.propose_numeric_edit("osc", "freq", "880", purpose) catch {
    reason => abort("expected proposal: " + reason.describe())
  }
}

///|
fn feeding_bus() -> ProposalPurpose {
  FeedsInput(consumer="bus", port="input")
}

///|
fn evaluate_ready(
  graph : SourceBackedGraph,
  proposal : NumericEditProposal,
) -> NumericEditReview {
  graph.evaluate_proposal(proposal) catch {
    reason => abort("expected Ready, got: " + reason.describe())
  }
}

///|
fn evaluate_blocked(
  graph : SourceBackedGraph,
  proposal : NumericEditProposal,
) -> BlockReason {
  try graph.evaluate_proposal(proposal) catch {
    reason => reason
  } noraise {
    review =>
      abort("expected Blocked, got Ready: " + review.change.source_after)
  }
}

///|
/// Open a review for `proposal` the way the host does.
fn open_review(
  graph : SourceBackedGraph,
  proposal : NumericEditProposal,
) -> (Int32, NumericEditReview) {
  if graph.review.proposal != Some(proposal) {
    graph.set_pending_proposal(Some(proposal))
  }
  try graph.preview_pending_proposal() catch {
    reason => abort("expected review: " + reason.describe())
  } noraise {
    Some(opened) => opened
    None => abort("expected pending proposal")
  }
}

///|
/// Accept through the editor: authorize against the editor buffer, then let
/// the editor commit the change and echo it back as an ordinary change.
fn accept_through_editor(
  graph : SourceBackedGraph,
  review_id : Int32,
) -> AcceptOutcome {
  let outcome = graph.accept_review(review_id, graph.source())
  match outcome {
    Accepted(reviewed) =>
      editor_edit(graph, [change(reviewed.from, reviewed.to, reviewed.insert)])
    _ => ()
  }
  outcome
}

///|
fn osc_freq_of(graph : SourceBackedGraph) -> String {
  let doc = ok_current_graph_doc(graph.current_result())
  match doc.find_node("osc") {
    Some(node) =>
      match params_named(node, "freq") {
        [param] =>
          param_token_texts(param, @graph_dsl.NumericParameter).join("")
        _ => abort("expected one osc.freq")
      }
    None => abort("expected osc")
  }
}

///|
test "reviewed edit: unmodified graph is Ready with the exact numeric diff" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  for purpose in [feeding_bus(), FieldOnly] {
    let review = evaluate_ready(graph, osc_proposal(graph, purpose))
    inspect(review.previous_number, content="440")
    inspect(review.change.from, content="17")
    inspect(review.change.to - review.change.from, content="3")
    inspect(review.change.insert, content="880")
    inspect(
      review.change.source_after,
      content="osc = sine(freq: 880Hz)\nsub = sine(freq: 440Hz)\nbus = lowpass(input: osc, cutoff: 1800Hz) -> audio",
    )
  }
  let review = evaluate_ready(graph, osc_proposal(graph, feeding_bus()))
  @debug.assert_eq(review.dependency, Some("bus.input references osc"))
  destroy_source_graph(handle)
}

///|
test "reviewed edit: unrelated text inserted before osc keeps the target" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, feeding_bus())
  editor_edit(graph, [change(0, 0, "lfo = sine(freq: 2Hz)\n")])
  let review = evaluate_ready(graph, proposal)
  inspect(
    review.change.source_after,
    content="lfo = sine(freq: 2Hz)\nosc = sine(freq: 880Hz)\nsub = sine(freq: 440Hz)\nbus = lowpass(input: osc, cutoff: 1800Hz) -> audio",
  )
  destroy_source_graph(handle)
}

///|
test "reviewed edit: moving another line above osc preserves the target" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, feeding_bus())
  let sub_start = OSC_LINE.length()
  let sub_end = sub_start + SUB_LINE.length()
  // One transaction: delete the sub line and re-insert it at the top.
  editor_edit(graph, [change(0, 0, SUB_LINE), change(sub_start, sub_end, "")])
  inspect(
    graph.source(),
    content="sub = sine(freq: 440Hz)\nosc = sine(freq: 440Hz)\nbus = lowpass(input: osc, cutoff: 1800Hz) -> audio",
  )
  // Continuity rests on the untouched binding span, not on Loom's id, which
  // is display-only evidence in either direction.
  let review = evaluate_ready(graph, proposal)
  inspect(review.target_node_id, content="node#0:osc")
  // The fresh edit follows osc to its new offset instead of the old one.
  inspect(review.change.from, content="41")
  inspect(
    review.change.source_after,
    content="sub = sine(freq: 440Hz)\nosc = sine(freq: 880Hz)\nbus = lowpass(input: osc, cutoff: 1800Hz) -> audio",
  )
  destroy_source_graph(handle)
}

///|
test "reviewed edit: in-place equal-length swap of osc and sub never edits the old offset" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, FieldOnly)
  let stale = evaluate_ready(graph, proposal)
  let sub_start = OSC_LINE.length()
  editor_edit(graph, [
    change(0, 3, "sub"),
    change(sub_start, sub_start + 3, "osc"),
  ])
  inspect(
    graph.source(),
    content="sub = sine(freq: 440Hz)\nosc = sine(freq: 440Hz)\nbus = lowpass(input: osc, cutoff: 1800Hz) -> audio",
  )
  // The stale lowered edit is still structurally applicable, and applying it
  // would now change sub.freq: a valid patch is not authorization.
  let doc = ok_current_graph_doc(graph.current_result())
  inspect(
    graph
    .source()
    .exact_view(start=stale.change.from, end=stale.change.to)
    .to_owned(),
    content="440",
  )
  @debug.assert_eq(
    doc
    .nodes()
    .filter(node => {
      node.start() <= stale.change.from && stale.change.from < node.end()
    })
    .map(node => node.binding()),
    ["sub"],
  )
  @debug.assert_eq(
    evaluate_blocked(graph, proposal),
    TargetContinuity(RangeEdited),
  )
  destroy_source_graph(handle)
}

///|
test "reviewed edit: moving osc itself below sub loses continuity" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, FieldOnly)
  let sub_end = OSC_LINE.length() + SUB_LINE.length()
  editor_edit(graph, [
    change(0, OSC_LINE.length(), ""),
    change(sub_end, sub_end, OSC_LINE),
  ])
  inspect(
    graph.source(),
    content="sub = sine(freq: 440Hz)\nosc = sine(freq: 440Hz)\nbus = lowpass(input: osc, cutoff: 1800Hz) -> audio",
  )
  @debug.assert_eq(
    evaluate_blocked(graph, proposal),
    TargetContinuity(RangeEdited),
  )
  destroy_source_graph(handle)
}

///|
test "reviewed edit: changed expected value or unit blocks" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, feeding_bus())
  editor_edit(graph, [change(17, 20, "660")])
  @debug.assert_eq(
    evaluate_blocked(graph, proposal),
    ValueChanged(expected="440", actual="660"),
  )
  editor_edit(graph, [change(17, 20, "440"), change(20, 22, "kHz")])
  @debug.assert_eq(
    evaluate_blocked(graph, proposal),
    UnitChanged(expected=Some("Hz"), actual=["kHz"]),
  )
  editor_edit(graph, [change(20, 23, "Hz")])
  inspect(graph.source().has_prefix(OSC_LINE), content="true")
  // Restoring the expected value and unit keeps the original target valid.
  ignore(evaluate_ready(graph, proposal))
  destroy_source_graph(handle)
}

///|
test "reviewed edit: deletion, and deletion followed by identical recreation, invalidate" {
  // bus reads sub, so the graph stays valid while osc is gone.
  let source = "osc = sine(freq: 440Hz)\nsub = sine(freq: 440Hz)\nbus = lowpass(input: sub, cutoff: 1800Hz) -> audio"
  let (handle, graph) = review_fixture(source)
  let proposal = osc_proposal(graph, FieldOnly)
  editor_edit(graph, [change(0, OSC_LINE.length(), "")])
  inspect(graph.current_result() is Ok(_), content="true")
  @debug.assert_eq(
    evaluate_blocked(graph, proposal),
    TargetContinuity(RangeEdited),
  )
  editor_edit(graph, [change(0, 0, OSC_LINE)])
  inspect(graph.source(), content=source)
  inspect(graph.current_result() is Ok(_), content="true")
  @debug.assert_eq(
    evaluate_blocked(graph, proposal),
    TargetContinuity(RangeEdited),
  )
  destroy_source_graph(handle)
}

///|
test "reviewed edit: a binding that left the graph cannot resurrect without touching its span" {
  let prefix = "sub = sine(freq: 440Hz)\nbus = lowpass(input: sub, cutoff: 1800Hz) -> audio\n"
  let source = prefix + "osc = sine(freq: 440Hz)"
  let at = prefix.length()
  let (handle, graph) = review_fixture(source)
  let proposal = osc_proposal(graph, FieldOnly)
  // `alias = osc(freq: 440Hz)` is graph-valid and has no osc binding, yet no
  // edit touches the original `osc` characters.
  editor_edit(graph, [change(at, at, "alias = "), change(at + 3, at + 10, "")])
  @debug.assert_eq(graph.source(), prefix + "alias = osc(freq: 440Hz)")
  inspect(graph.current_result() is Ok(_), content="true")
  // Reversing both edits restores the exact source and a valid graph.
  editor_edit(graph, [
    change(at, at + 8, ""),
    change(at + 11, at + 11, " = sine"),
  ])
  @debug.assert_eq(graph.source(), source)
  inspect(graph.current_result() is Ok(_), content="true")
  @debug.assert_eq(
    evaluate_blocked(graph, proposal),
    TargetContinuity(TargetAbsent),
  )
  destroy_source_graph(handle)
}

///|
test "reviewed edit: a binding renamed away and restored byte-for-byte cannot resurrect" {
  let source = "osc = sine(freq: 440Hz)\nsub = sine(freq: 440Hz)\nbus = lowpass(input: sub, cutoff: 1800Hz) -> audio"
  let (handle, graph) = review_fixture(source)
  let proposal = osc_proposal(graph, FieldOnly)
  editor_edit(graph, [change(0, 0, "alias = "), change(3, 10, "")])
  inspect(
    graph.source().has_prefix("alias = osc(freq: 440Hz)\n"),
    content="true",
  )
  // The intermediate text is graph-valid and binds no osc, so the session
  // observes osc leaving the graph.
  @debug.assert_eq(
    graph.current_result().map(doc => doc.find_node("osc") is None),
    Ok(true),
  )
  editor_edit(graph, [change(0, 8, ""), change(11, 11, " = sine")])
  @debug.assert_eq(graph.source(), source)
  // Rewriting the sub line lets the live attachment recover.
  editor_edit(graph, [change(24, 47, "sub = sine(freq: 441Hz)")])
  inspect(graph.current_result() is Ok(_), content="true")
  @debug.assert_eq(
    evaluate_blocked(graph, proposal),
    TargetContinuity(TargetAbsent),
  )
  destroy_source_graph(handle)
}

///|
test "reviewed edit: a multi-range lowered edit keeps continuity of untouched ranges" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let osc = osc_proposal(graph, FieldOnly)
  let sub = graph.propose_numeric_edit("sub", "freq", "880", FieldOnly) catch {
    reason => abort("expected proposal: " + reason.describe())
  }
  // Renaming osc replaces its binding and the bus input reference: two ranges.
  let doc = ok_current_graph_doc(graph.current_result())
  let changes = doc.rename_node(from="osc", to="oscillator")
  inspect(changes.iter().collect().length(), content="2")
  match graph.apply_source_edit(changes) {
    Ok(_) => ()
    Err(message) => abort("rename failed: " + message)
  }
  // The renamed binding token was edited; the sub line only shifted.
  @debug.assert_eq(evaluate_blocked(graph, osc), TargetContinuity(RangeEdited))
  ignore(evaluate_ready(graph, sub))
  destroy_source_graph(handle)
}

///|
test "reviewed edit: only the state after a whole editor batch is observed" {
  let source = "osc = sine(freq: 440Hz)"
  let (handle, graph) = review_fixture(source)
  let proposal = osc_proposal(graph, FieldOnly)
  // Applied one edit at a time, `xosc = sine(freq: 440Hz)` would be a
  // graph-valid state without osc. As one batch it never exists: the session
  // sees only the invalid `xosc = sine(freq: )`.
  editor_edit(graph, [change(0, 0, "x"), change(17, 22, "")])
  @debug.assert_eq(graph.source(), "xosc = sine(freq: )")
  inspect(graph.current_result() is Ok(_), content="false")
  editor_edit(graph, [change(0, 1, ""), change(18, 18, "440Hz")])
  @debug.assert_eq(graph.source(), source)
  // osc's binding characters were never edited and no observed valid state
  // lacked osc, so continuity holds.
  ignore(evaluate_ready(graph, proposal))
  destroy_source_graph(handle)
}

///|
test "reviewed edit: whole-source reset with identical text invalidates continuity" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, FieldOnly)
  let original_id = handle_token_str(handle, "osc")
  ignore(set_source_graph_source_checked(handle, REVIEW_SOURCE)) catch {
    error => abort(error.to_string())
  }
  inspect(graph.source(), content=REVIEW_SOURCE)
  // The reset re-issues the very same id string: ids are not continuity.
  @debug.assert_eq(handle_token_str(handle, "osc"), original_id)
  @debug.assert_eq(
    evaluate_blocked(graph, proposal),
    TargetContinuity(SourceReset),
  )
  // A new proposal from the reset source is evaluated normally.
  ignore(evaluate_ready(graph, osc_proposal(graph, FieldOnly)))
  destroy_source_graph(handle)
}

///|
test "reviewed edit: duplicate freq parameter blocks" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, FieldOnly)
  editor_edit(graph, [change(22, 22, ", freq: 440Hz")])
  inspect(
    graph.source().has_prefix("osc = sine(freq: 440Hz, freq: 440Hz)\n"),
    content="true",
  )
  @debug.assert_eq(evaluate_blocked(graph, proposal), ParameterCount(2))
  let err = try {
    ignore(graph.propose_numeric_edit("osc", "freq", "880", FieldOnly))
    None
  } catch {
    reason => Some(reason)
  }
  @debug.assert_eq(err, Some(ParameterCount(2)))
  destroy_source_graph(handle)
}

///|
test "reviewed edit: incomplete number blocks while last-good keeps rendering" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, FieldOnly)
  editor_edit(graph, [change(17, 22, "")])
  inspect(graph.source().has_prefix("osc = sine(freq: )\n"), content="true")
  match evaluate_blocked(graph, proposal) {
    GraphInvalid(_) => ()
    other => abort("expected GraphInvalid, got " + other.describe())
  }
  // Rendering falls back to last-good, which still shows the old value.
  match source_graph_doc_for_render(graph) {
    Some(doc) =>
      match doc.find_node("osc") {
        Some(node) =>
          match params_named(node, "freq") {
            [param] =>
              @debug.assert_eq(
                param_token_texts(param, @graph_dsl.NumericParameter),
                ["440"],
              )
            _ => abort("expected one last-good freq")
          }
        None => abort("expected last-good osc")
      }
    None => abort("expected last-good doc")
  }
  // A unit with no number is graph-valid but no longer numeric.
  editor_edit(graph, [change(17, 17, "Hz")])
  @debug.assert_eq(evaluate_blocked(graph, proposal), ParameterNotNumeric)
  destroy_source_graph(handle)
}

///|
test "reviewed edit: semantic errors make acceptance a zero-write refusal" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let (review_id, _) = open_review(graph, osc_proposal(graph, FieldOnly))
  let bus_input = REVIEW_SOURCE.length() -
    "osc, cutoff: 1800Hz) -> audio".length()
  editor_edit(graph, [change(bus_input, bus_input + 3, "nope")])
  let source_before = graph.source()
  let revision_before = graph.journal.revision
  match evaluate_blocked(graph, osc_proposal_unchecked(graph)) {
    GraphInvalid(_) => ()
    other => abort("expected GraphInvalid, got " + other.describe())
  }
  @debug.assert_eq(
    accept_through_editor(graph, review_id),
    NeedsReview(SourceChanged),
  )
  @debug.assert_eq(graph.source(), source_before)
  @debug.assert_eq(graph.journal.revision, revision_before)
  destroy_source_graph(handle)
}

///|
/// The original-basis proposal, reused when the current graph is invalid and a
/// new proposal cannot be captured.
fn osc_proposal_unchecked(graph : SourceBackedGraph) -> NumericEditProposal {
  match graph.review.proposal {
    Some(proposal) => proposal
    None => abort("expected pending proposal")
  }
}

///|
test "reviewed edit: bus.input switching to sub holds output purpose only" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let audible = osc_proposal(graph, feeding_bus())
  let field_only = osc_proposal(graph, FieldOnly)
  let bus_input = REVIEW_SOURCE.length() -
    "osc, cutoff: 1800Hz) -> audio".length()
  editor_edit(graph, [change(bus_input, bus_input + 3, "sub")])
  @debug.assert_eq(
    evaluate_blocked(graph, audible),
    DependencyBroken(consumer="bus", port="input", actual=["sub"]),
  )
  let review = evaluate_ready(graph, field_only)
  // Field-only still targets the original osc, never sub.
  inspect(
    review.change.source_after,
    content="osc = sine(freq: 880Hz)\nsub = sine(freq: 440Hz)\nbus = lowpass(input: sub, cutoff: 1800Hz) -> audio",
  )
  destroy_source_graph(handle)
}

///|
test "reviewed edit: range pin blocks overlap and allows edits at its edges" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, FieldOnly)
  // Pins ending exactly at the number, and starting exactly after it.
  graph.pin_range(11, 17)
  graph.pin_range(20, 22)
  ignore(evaluate_ready(graph, proposal))
  // Partial overlap with the number.
  graph.pin_range(18, 21)
  @debug.assert_eq(evaluate_blocked(graph, proposal), RangePinned(2))
  graph.review.clear_pins()
  // Complete containment of the number.
  graph.pin_range(0, 23)
  @debug.assert_eq(evaluate_blocked(graph, proposal), RangePinned(0))
  destroy_source_graph(handle)
}

///|
test "reviewed edit: range pin follows unrelated edits and fails closed when lost" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, FieldOnly)
  graph.pin_range(17, 20)
  editor_edit(graph, [change(0, 0, "lfo = sine(freq: 2Hz)\n")])
  @debug.assert_eq(evaluate_blocked(graph, proposal), RangePinned(0))
  // Pinning sub's number does not protect osc's.
  graph.review.clear_pins()
  let sub_number = "lfo = sine(freq: 2Hz)\n".length() + OSC_LINE.length() + 17
  graph.pin_range(sub_number, sub_number + 3)
  ignore(evaluate_ready(graph, proposal))
  // A human edit to the pinned characters loses the pin; it keeps blocking.
  editor_edit(graph, [change(sub_number, sub_number + 3, "441")])
  @debug.assert_eq(evaluate_blocked(graph, proposal), PinLost(0, RangeEdited))
  destroy_source_graph(handle)
}

///|
test "reviewed edit: domain pin protects osc.freq wherever it moves" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, FieldOnly)
  graph.pin_field("sub", "freq")
  graph.pin_field("osc", "wave")
  ignore(evaluate_ready(graph, proposal))
  graph.pin_field("osc", "freq")
  editor_edit(graph, [change(0, 0, "lfo = sine(freq: 2Hz)\n\n")])
  @debug.assert_eq(evaluate_blocked(graph, proposal), DomainPinned(2))
  // Losing the pinned node's continuity keeps the pin blocking.
  graph.review.clear_pins()
  graph.pin_field("sub", "freq")
  set_source_graph_source(handle, graph.source()) catch {
    error => abort(error.to_string())
  }
  @debug.assert_eq(
    evaluate_blocked(graph, osc_proposal(graph, FieldOnly)),
    PinLost(0, SourceReset),
  )
  destroy_source_graph(handle)
}

///|
test "reviewed edit: pin added after preview refuses the old acceptance" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, FieldOnly)
  let (first, _) = open_review(graph, proposal)
  graph.pin_range(17, 20)
  @debug.assert_eq(
    accept_through_editor(graph, first),
    NeedsReview(ProtectionChanged),
  )
  // Adding and removing a pin still invalidates an approval given before.
  graph.review.clear_pins()
  let (second, _) = open_review(graph, proposal)
  graph.pin_range(0, 3)
  graph.review.clear_pins()
  @debug.assert_eq(
    accept_through_editor(graph, second),
    NeedsReview(ProtectionChanged),
  )
  inspect(graph.source(), content=REVIEW_SOURCE)
  destroy_source_graph(handle)
}

///|
test "reviewed edit: stale review after a human edit, refresh, accept, undo" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let (stale_id, _) = open_review(graph, osc_proposal(graph, feeding_bus()))
  editor_edit(graph, [change(0, 0, "lfo = sine(freq: 2Hz)\n")])
  let before_accept = graph.source()
  @debug.assert_eq(
    accept_through_editor(graph, stale_id),
    NeedsReview(SourceChanged),
  )
  @debug.assert_eq(graph.source(), before_accept)
  let (fresh_id, fresh) = try graph.preview_pending_proposal() catch {
    reason => abort("expected a fresh review, got: " + reason.describe())
  } noraise {
    Some(opened) => opened
    None => abort("expected a fresh review")
  }
  inspect(fresh_id != stale_id, content="true")
  let outcome = accept_through_editor(graph, fresh_id)
  inspect(outcome is Accepted(_), content="true")
  inspect(
    graph.source(),
    content="lfo = sine(freq: 2Hz)\nosc = sine(freq: 880Hz)\nsub = sine(freq: 440Hz)\nbus = lowpass(input: osc, cutoff: 1800Hz) -> audio",
  )
  @debug.assert_eq(graph.source(), fresh.change.source_after)
  // Repeated acceptance cannot apply twice.
  @debug.assert_eq(
    accept_through_editor(graph, fresh_id),
    NeedsReview(ReviewClosed),
  )
  inspect(osc_freq_of(graph), content="880")
  // Replay the editor's inverse change (the browser test exercises real Undo).
  let from = match outcome {
    Accepted(reviewed) => reviewed.from
    _ => abort("expected Accepted")
  }
  editor_edit(graph, [change(from, from + 3, "440")])
  @debug.assert_eq(graph.source(), before_accept)
  destroy_source_graph(handle)
}

///|
test "reviewed edit: a late review cannot overwrite newer work" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, FieldOnly)
  let (late, _) = open_review(graph, proposal)
  let (current, _) = open_review(graph, proposal)
  inspect(accept_through_editor(graph, current) is Accepted(_), content="true")
  editor_edit(graph, [change(17, 20, "990")])
  let newer = graph.source()
  @debug.assert_eq(
    accept_through_editor(graph, late),
    NeedsReview(SourceChanged),
  )
  @debug.assert_eq(graph.source(), newer)
  // An editor buffer that moved ahead of the adapter also refuses.
  let proposal = osc_proposal(graph, FieldOnly)
  let (diverged, _) = open_review(graph, { ..proposal, expected_number: "990", })
  @debug.assert_eq(
    graph.accept_review(diverged, newer + "\n"),
    NeedsReview(EditorDiverged),
  )
  @debug.assert_eq(graph.source(), newer)
  destroy_source_graph(handle)
}

///|
test "reviewed edit: proposals from another session are blocked" {
  let (first_handle, first) = review_fixture(REVIEW_SOURCE)
  let (second_handle, second) = review_fixture(REVIEW_SOURCE)
  @debug.assert_eq(
    evaluate_blocked(second, osc_proposal(first, FieldOnly)),
    WrongSession,
  )
  destroy_source_graph(first_handle)
  destroy_source_graph(second_handle)
}

///|
test "reviewed edit: UTF-16 surrogate pairs, whitespace, and disjoint edits" {
  let source = "lfo = sine(freq: 2Hz, wave: \"🎵\")\nosc  =  sine( freq:   440Hz )\nbus = lowpass(input: osc, cutoff: 1800Hz) -> audio"
  let (handle, graph) = review_fixture(source)
  let proposal = osc_proposal(graph, feeding_bus())
  // One transaction: another surrogate pair before osc and a disjoint edit
  // after it, both in pre-transaction UTF-16 offsets.
  // Offset 31 lies just after the 🎵 surrogate pair.
  let cutoff = source.length() - "800Hz) -> audio".length()
  editor_edit(graph, [change(31, 31, "🎹"), change(cutoff, cutoff + 1, "9")])
  inspect(
    graph.source(),
    content="lfo = sine(freq: 2Hz, wave: \"🎵🎹\")\nosc  =  sine( freq:   440Hz )\nbus = lowpass(input: osc, cutoff: 1900Hz) -> audio",
  )
  let review = evaluate_ready(graph, proposal)
  inspect(
    review.change.source_after,
    content="lfo = sine(freq: 2Hz, wave: \"🎵🎹\")\nosc  =  sine( freq:   880Hz )\nbus = lowpass(input: osc, cutoff: 1900Hz) -> audio",
  )
  destroy_source_graph(handle)
}

///|
/// Everything a discarded preview must leave untouched.
#derive(Eq, Debug)
priv struct LiveStateProbe {
  source : String
  revision : Int32
  current : Result[@graph_dsl.GraphDoc, String]
  last_good : @graph_dsl.GraphDoc?
  diagnostics : Array[String]
  selected_nodes : Array[String]
  action_log : Int32
  render : String
  protection_generation : Int32
  pins : Int32
  open_reviews : Int32
}

///|
fn probe_live_state(
  handle : Int32,
  graph : SourceBackedGraph,
) -> LiveStateProbe {
  {
    source: graph.source(),
    revision: graph.journal.revision,
    current: graph.current_result(),
    last_good: graph.last_good(),
    diagnostics: graph.diagnostics(),
    selected_nodes: graph.interaction.selected_nodes.map(id => id.to_string()),
    action_log: graph.action_log.length(),
    render: get_source_graph_render_state(handle),
    protection_generation: graph.review.protection_generation,
    pins: graph.review.pins.length(),
    open_reviews: graph.review.reviews.length(),
  }
}

///|
test "reviewed edit: discarded and repeated previews leave live state unchanged" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let (control_handle, control) = review_fixture(REVIEW_SOURCE)
  let notifications = Ref(0)
  let subscription = graph.subscribe(() => notifications.val += 1)
  let osc = handle_token_str(handle, "osc")
  source_graph_pointer_down(handle, osc, 0.0, 0.0)
  source_graph_pointer_up(handle, osc, "", false)
  let proposal = osc_proposal(graph, feeding_bus())
  let before = probe_live_state(handle, graph)
  let first = evaluate_ready(graph, proposal)
  for _ in 0..<3 {
    let (review_id, review) = open_review(graph, proposal)
    // The same candidate evaluates to an equivalent result every time.
    assert_true(review == first)
    graph.discard_review(review_id)
    @debug.assert_eq(probe_live_state(handle, graph), before)
  }
  inspect(notifications.val, content="0")
  // The next real edit produces the same graph, ids included, as a control
  // session that never evaluated a candidate.
  let insertion = [change(0, 0, "lfo = sine(freq: 2Hz)\n")]
  editor_edit(graph, insertion)
  editor_edit(control, insertion)
  @debug.assert_eq(graph.current_result(), control.current_result())
  subscription.unsubscribe()
  destroy_source_graph(handle)
  destroy_source_graph(control_handle)
}

///|
test "reviewed edit: isolated candidate agrees with a fresh live attachment" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let proposal = osc_proposal(graph, feeding_bus())
  let review = evaluate_ready(graph, proposal)
  let preview_state = graph.live.preview_changes(
    @text_change.ChangeSet(source=review.source_before, edits=[
      {
        start: review.change.from,
        end: review.change.to,
        text: review.change.insert,
      },
    ]),
  ) catch {
    err => abort((err : Error).to_string())
  }
  let isolated = match preview_state {
    Current(doc) => doc
    Rejected(reason~, ..) => abort(graph_rejection_messages(reason).join("; "))
  }
  let reference = SourceBackedGraph(
    @diagnostic.SourceId("canopy-test:canvas:review-reference"),
    review.change.source_after,
  )
  let fresh = ok_current_graph_doc(reference.current_result())
  assert_graph_docs_match(isolated, fresh)
  reference.dispose()
  // After acceptance the live, incrementally updated attachment agrees too.
  let (review_id, _) = open_review(graph, proposal)
  inspect(
    accept_through_editor(graph, review_id) is Accepted(_),
    content="true",
  )
  assert_graph_docs_match(
    ok_current_graph_doc(graph.current_result()),
    isolated,
  )
  destroy_source_graph(handle)
}

///|
fn assert_graph_docs_match(
  actual : @graph_dsl.GraphDoc,
  expected : @graph_dsl.GraphDoc,
) -> Unit {
  if !graph_docs_match(actual, expected) {
    abort(
      "graph docs diverged:\nactual: \{@debug.to_string(actual)}\nexpected: \{@debug.to_string(expected)}",
    )
  }
}

///|
test "reviewed edit: candidate preview rejects SourceMismatch without mutating live state" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  defer destroy_source_graph(handle)
  let proposal = osc_proposal(graph, feeding_bus())
  let doc = ok_current_graph_doc(graph.current_result())
  let before = probe_live_state(handle, graph)
  let stale_changes = @text_change.ChangeSet(source="osc = sine(freq: 110Hz)", edits=[
    { start: 17, end: 20, text: "880", },
  ])
  let err = try {
    ignore(evaluate_candidate(graph.live, doc, proposal, stale_changes))
    None
  } catch {
    reason => Some(reason)
  }
  @debug.assert_eq(
    err,
    Some(CandidateRejected("live parser source diverged from graph document")),
  )
  @debug.assert_eq(probe_live_state(handle, graph), before)
}

///|
test "reviewed edit: graph_docs_match enforces single numeric override semantics" {
  let parse = fn(source : String) -> @graph_dsl.GraphDoc {
    match
      @graph_dsl.project_graph_source(
        @diagnostic.SourceId("canopy-test:canvas:graph-docs-match"),
        source,
      ) {
      Ok(doc) => doc
      Err(messages) => abort(messages.join("; "))
    }
  }
  let base = parse(REVIEW_SOURCE)
  assert_true(graph_docs_match(base, base))
  // Vacuous overrides (missing binding or parameter) are rejected.
  assert_false(
    graph_docs_match(base, base, numeric_override=("missing", "freq", "880")),
  )
  assert_false(
    graph_docs_match(base, base, numeric_override=("osc", "missing", "880")),
  )
  // Only osc.freq changed (440 -> 880).
  let only_osc = parse(
    "osc = sine(freq: 880Hz)\nsub = sine(freq: 440Hz)\nbus = lowpass(input: osc, cutoff: 1800Hz) -> audio",
  )
  assert_true(
    graph_docs_match(base, only_osc, numeric_override=("osc", "freq", "880")),
  )
  // Both osc.freq and sub.freq changed to 880.
  let both_osc_and_sub = parse(
    "osc = sine(freq: 880Hz)\nsub = sine(freq: 880Hz)\nbus = lowpass(input: osc, cutoff: 1800Hz) -> audio",
  )
  assert_false(
    graph_docs_match(
      base,
      both_osc_and_sub,
      numeric_override=("osc", "freq", "880"),
    ),
  )
  // osc.freq changed to 880 alongside bus.input change.
  let osc_and_bus = parse(
    "osc = sine(freq: 880Hz)\nsub = sine(freq: 440Hz)\nbus = lowpass(input: sub, cutoff: 1800Hz) -> audio",
  )
  assert_false(
    graph_docs_match(base, osc_and_bus, numeric_override=("osc", "freq", "880")),
  )
  // Different digit width (440 -> 1200) shifts downstream offsets but matches structurally.
  let wider_number = parse(
    "osc = sine(freq: 1200Hz)\nsub = sine(freq: 440Hz)\nbus = lowpass(input: osc, cutoff: 1800Hz) -> audio",
  )
  assert_true(
    graph_docs_match(
      base,
      wider_number,
      numeric_override=("osc", "freq", "1200"),
    ),
  )
}

///|
test "reviewed edit: proposing the current value is refused, so accept adds no empty Undo step" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let err = try {
    ignore(graph.propose_numeric_edit("osc", "freq", "440", FieldOnly))
    None
  } catch {
    reason => Some(reason)
  }
  @debug.assert_eq(err, Some(NoChange))
  let proposal = osc_proposal(graph, FieldOnly)
  let (review_id, _) = open_review(graph, proposal)
  inspect(
    accept_through_editor(graph, review_id) is Accepted(_),
    content="true",
  )
  // The same field, re-proposed against the accepted value, is a no-op.
  @debug.assert_eq(
    evaluate_blocked(graph, { ..proposal, expected_number: "880", }),
    NoChange,
  )
  destroy_source_graph(handle)
}

///|
test "reviewed edit: a live parser that diverged from its text stops for good" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let revision = graph.journal.revision
  let insert = "lfo = sine(freq: 2Hz)\n"
  let stale_changes = @text_change.ChangeSet(source=REVIEW_SOURCE, edits=[
    { start: 0, end: 0, text: insert, },
  ])
  // The live graph's parser no longer holds the text `stale_changes` targets.
  graph.live.replace_source("x")
  let stopped = try {
    graph.attachment_apply_changes(
      stale_changes,
      expected_source=insert + REVIEW_SOURCE,
    )
    false
  } catch {
    Failure(_) => true
  }
  inspect(stopped, content="true")
  inspect(graph.is_stopped(), content="true")
  // The editor's text is canonical and the attempted transition is recorded.
  @debug.assert_eq(graph.source(), insert + REVIEW_SOURCE)
  @debug.assert_eq(graph.journal.revision, revision + 1)
  // Every later write refuses before recording anything.
  let refused = try {
    ignore(
      graph.apply_codemirror_changes(
        [change(0, 0, "y")],
        "y" + insert + REVIEW_SOURCE,
      ),
    )
    false
  } catch {
    Failure(_) => true
  }
  inspect(refused, content="true")
  @debug.assert_eq(graph.journal.revision, revision + 1)
  destroy_source_graph(handle)
}

///|
test "reviewed edit: a stopped parser refuses graph operations before any write" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  let revision = graph.journal.revision
  graph.parser = Stopped(
    failure=Failure("test parser failure"),
    source=REVIEW_SOURCE,
  )
  let refused = try {
    ignore(graph.insert_unique_result("reverb", "plate"))
    false
  } catch {
    Failure(_) => true
  }
  inspect(refused, content="true")
  @debug.assert_eq(graph.source(), REVIEW_SOURCE)
  @debug.assert_eq(graph.journal.revision, revision)
  // The whole-source reset entry point refuses before writing too.
  let reset_refused = try {
    ignore(set_source_graph_source_checked(handle, "other = sine()"))
    false
  } catch {
    Failure(_) => true
  }
  inspect(reset_refused, content="true")
  @debug.assert_eq(graph.source(), REVIEW_SOURCE)
  @debug.assert_eq(graph.journal.revision, revision)
  destroy_source_graph(handle)
}

///|
test "reviewed edit: sessions without a binding witness skip identity observation" {
  let source = "osc = sine(freq: 440Hz)\nsub = sine(freq: 440Hz)\nbus = lowpass(input: sub, cutoff: 1800Hz) -> audio"
  let (handle, graph) = review_fixture(source)
  let settled = fn() {
    match graph.journal.entries.last() {
      Some(entry) => entry.settled_nodes is Some(_)
      None => false
    }
  }
  editor_edit(graph, [change(0, 0, "lfo = sine(freq: 2Hz)\n")])
  inspect(settled(), content="false")
  ignore(osc_proposal(graph, FieldOnly))
  editor_edit(graph, [change(0, 0, "\n")])
  inspect(settled(), content="true")
  destroy_source_graph(handle)
}

///|
test "review panel: an outcome or discard for an older review leaves the shown review open" {
  let shown = {
    ..ReviewPanel::empty(),
    review_id: Some(2),
    diff: "@@ [39, 42) @@\n-440\n+880",
  }
  inspect(
    source_review_after_accept(shown, 1, NeedsReview(ReviewClosed)) == shown,
    content="true",
  )
  // A specific block on screen is not replaced by a stale outcome either.
  let blocked_panel = {
    ..ReviewPanel::empty(),
    message: "Proposal blocked: the value changed from 440 to 123",
  }
  inspect(
    source_review_after_accept(blocked_panel, 1, NeedsReview(ReviewClosed)) ==
    blocked_panel,
    content="true",
  )
  let (handle, _) = review_fixture(REVIEW_SOURCE)
  @debug.assert_eq(source_review_discard(handle, shown, 1).review_id, Some(2))
  @debug.assert_eq(source_review_discard(handle, shown, 2).review_id, None)
  destroy_source_graph(handle)
}

///|
test "a queued editor delta after backing failure keeps editable text without mutating the stopped graph" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  defer destroy_source_graph(handle)
  let initial = source_demo_test_model(handle)
  let emit = @cmd.Emit(_ => @rabbita.none)
  let revision = graph.journal.revision
  let typed = "x" + REVIEW_SOURCE
  // The backing has failed, but the source host has not processed ParserStopped yet.
  graph.parser = Stopped(
    failure=Failure("test parser failure"),
    source=REVIEW_SOURCE,
  )
  let (_, synced) = source_demo_update(emit, EditorSynced(typed), initial)
  let (_, stopped) = source_demo_update(
    emit,
    SourceChanged([change(0, 0, "x")]),
    synced,
  )
  assert_true(stopped.parser_failed)
  assert_eq(stopped.editor, typed)
  assert_eq(graph.journal.revision, revision)
  assert_eq(graph.source(), REVIEW_SOURCE)
}

///|
test "apply_source_edit rejects invalid edit via preview without mutating journal or source" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  defer destroy_source_graph(handle)
  let proposal = osc_proposal(graph, FieldOnly)
  let revision_before = graph.journal.revision
  let source_before = graph.source()
  let freq_pos = source_before.find("440").unwrap()
  let broken_changes = @text_change.ChangeSet(source=source_before, edits=[
    { start: freq_pos, end: freq_pos + 3, text: "(((", },
  ])
  match graph.apply_source_edit(broken_changes) {
    Ok(_) => fail("expected broken edit to be rejected")
    Err(_) => ()
  }
  @debug.assert_eq(graph.source(), source_before)
  @debug.assert_eq(graph.journal.revision, revision_before)
  // Positional continuity survives because no Reset rollback occurred.
  ignore(evaluate_ready(graph, proposal))
}

///|
test "DeleteNodes lowers to ChangeSet and preserves continuity of surviving nodes" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  defer destroy_source_graph(handle)
  let osc = osc_proposal(graph, FieldOnly)
  let doc = ok_current_graph_doc(graph.current_result())
  let sub_id = required_canvas_id_for_binding(doc, "sub")
  let changes = match lower_delete_nodes(doc, [sub_id]) {
    Ok(changes) => changes
    Err(message) => fail("expected DeleteNodes lowering: " + message)
  }
  match graph.apply_source_edit(changes) {
    Ok(_) => ()
    Err(message) => fail("expected DeleteNodes apply: " + message)
  }
  // Deleting unrelated `sub` preserves positional continuity for `osc`.
  ignore(evaluate_ready(graph, osc))
}

///|
test "lower_source_operation surfaces structured LoweringError details" {
  let (handle, graph) = review_fixture(REVIEW_SOURCE)
  defer destroy_source_graph(handle)
  let doc = ok_current_graph_doc(graph.current_result())
  let osc_id = required_canvas_id_for_binding(doc, "osc")
  match lower_rename_node(doc, osc_id, "sub") {
    Ok(_) => fail("expected duplicate binding error")
    Err(message) =>
      assert_true(message.contains("binding 'sub' already exists"))
  }
}
