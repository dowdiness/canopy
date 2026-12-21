///|
/// Host wiring for the reviewed `osc.freq` proposal in the source panel.
///
/// The panel exposes the demonstration workflow only: prepare a proposal for
/// one of two purposes, show the exact change, refresh the preview, accept or
/// discard it. The decision model lives in `reviewed_numeric_edit.mbt`.

///|
const REVIEW_BINDING = "osc"

///|
const REVIEW_PARAMETER = "freq"

///|
const REVIEW_PROPOSED = "880"

///|
/// What the panel shows. `review_id` is set only while an exact change is
/// open for acceptance.
#derive(Eq)
priv struct ReviewPanel {
  review_id : Int32?
  target : String
  diff : String
  dependency : String
  message : String
}

///|
fn ReviewPanel::empty() -> ReviewPanel {
  {
    review_id: None,
    target: "",
    diff: "",
    dependency: "",
    message: "No proposal.",
  }
}

///|
fn review_panel_for(
  opened : Result[(Int32, NumericEditReview), BlockReason]?,
) -> ReviewPanel {
  match opened {
    None => ReviewPanel::empty()
    Some(Err(reason)) =>
      {
        ..ReviewPanel::empty(),
        message: "Proposal blocked: " + reason.describe(),
      }
    Some(Ok((id, review))) => {
      let proposal = review.proposal
      let diff = match review.lowered.replacements() {
        [replacement] =>
          "@@ [\{replacement.start()}, \{replacement.old_end()}) @@\n-" +
          review.previous_number +
          "\n+" +
          replacement.new_text()
        _ => ""
      }
      let unit = proposal.expected_unit.unwrap_or("")
      {
        review_id: Some(id),
        target: "\{proposal.target.binding}.\{proposal.parameter} (\{review.target_node_id}): " +
        review.previous_number +
        unit +
        " → " +
        proposal.proposed_number +
        unit,
        diff,
        dependency: review.dependency.unwrap_or("field only: no dependency"),
        message: "Review the exact change, then accept or discard it.",
      }
    }
  }
}

///|
fn source_review_prepare(
  handle : Int32,
  purpose : ProposalPurpose,
) -> ReviewPanel {
  guard source_graph_by_handle(handle) is Some(graph) else {
    return { ..ReviewPanel::empty(), message: "source graph handle not found", }
  }
  match
    graph.propose_numeric_edit(
      REVIEW_BINDING,
      REVIEW_PARAMETER,
      REVIEW_PROPOSED,
      purpose,
    ) {
    Ok(proposal) => {
      graph.set_pending_proposal(Some(proposal))
      review_panel_for(graph.preview_pending_proposal())
    }
    Err(reason) => {
      graph.set_pending_proposal(None)
      review_panel_for(Some(Err(reason)))
    }
  }
}

///|
fn source_review_refresh(handle : Int32, panel : ReviewPanel) -> ReviewPanel {
  guard source_graph_by_handle(handle) is Some(graph) else { return panel }
  match panel.review_id {
    Some(id) => graph.discard_review(id)
    None => ()
  }
  review_panel_for(graph.preview_pending_proposal())
}

///|
fn source_review_discard(
  handle : Int32,
  panel : ReviewPanel,
  review_id : Int32,
) -> ReviewPanel {
  match source_graph_by_handle(handle) {
    Some(graph) => graph.discard_review(review_id)
    None => ()
  }
  if panel.review_id == Some(review_id) {
    { ..ReviewPanel::empty(), message: "Review discarded; nothing changed.", }
  } else {
    panel
  }
}

///|
/// An outcome for a review other than the one on screen only reports its
/// message; the newer review stays open.
fn source_review_after_accept(
  panel : ReviewPanel,
  review_id : Int32,
  outcome : AcceptOutcome,
) -> ReviewPanel {
  if panel.review_id is Some(shown) && shown != review_id {
    return { ..panel, message: outcome.describe(), }
  }
  match outcome {
    Accepted(_) => { ..ReviewPanel::empty(), message: outcome.describe(), }
    _ => { ..panel, review_id: None, message: outcome.describe(), }
  }
}

///|
/// Accept in one synchronous turn: read the editor buffer, authorize against
/// it, and let the editor commit the single reviewed change. No queued message
/// can run between the check and the commit. The adapter then follows through
/// the editor's ordinary change listener.
#cfg(target="js")
fn source_review_accept_cmd(
  handle : Int32,
  review_id : Int32,
  finished : (AcceptOutcome) -> @rabbita.Cmd,
) -> @rabbita.Cmd {
  @cmd.custom_cmd(kind=Immediately, scheduler => {
    let outcome = match source_graph_by_handle(handle) {
      Some(graph) if review_editor_ready() =>
        graph.accept_review(review_id, review_editor_doc())
      Some(_) => NeedsReview(EditorDiverged)
      None => NeedsReview(ReviewClosed)
    }
    match outcome {
      Accepted(change) =>
        review_editor_dispatch(change.from, change.to, change.insert)
      _ => ()
    }
    scheduler.add(finished(outcome))
  })
}

///|
const REVIEW_EDITOR_SLOT = "dowdiness.canopy_canvas.review_editor"

///|
/// Capture the source editor's view so review acceptance can read and change
/// the buffer synchronously, in the same turn as its revalidation.
#cfg(target="js")
extern "js" fn review_editor_capture_raw(
  cm : @js.Value,
  slot_key : String,
) -> @js.Value =
  #| (cm, slotKey) => {
  #|   const key = Symbol.for(slotKey);
  #|   const slot = globalThis[key] ?? (globalThis[key] = { view: null, cm: null });
  #|   slot.cm = cm;
  #|   return cm.ViewPlugin.define((view) => {
  #|     slot.view = view;
  #|     return { destroy() { if (slot.view === view) slot.view = null; } };
  #|   });
  #| }

///|
#cfg(target="js")
fn review_editor_capture(cm : @js.Value) -> @cm_js.Extension {
  @cm_js.raw_extension(review_editor_capture_raw(cm, REVIEW_EDITOR_SLOT))
}

///|
#cfg(target="js")
extern "js" fn review_editor_ready_raw(slot_key : String) -> Bool =
  #| (slotKey) => globalThis[Symbol.for(slotKey)]?.view != null

///|
#cfg(target="js")
fn review_editor_ready() -> Bool {
  review_editor_ready_raw(REVIEW_EDITOR_SLOT)
}

///|
#cfg(target="js")
extern "js" fn review_editor_doc_raw(slot_key : String) -> String =
  #| (slotKey) => globalThis[Symbol.for(slotKey)].view.state.doc.toString()

///|
#cfg(target="js")
fn review_editor_doc() -> String {
  review_editor_doc_raw(REVIEW_EDITOR_SLOT)
}

///|
#cfg(target="js")
extern "js" fn review_editor_dispatch_raw(
  slot_key : String,
  from : Int32,
  to : Int32,
  insert : String,
) -> Unit =
  #| (slotKey, from, to, insert) => {
  #|   const slot = globalThis[Symbol.for(slotKey)];
  #|   slot.view.dispatch({
  #|     changes: { from, to, insert },
  #|     annotations: [
  #|       slot.cm.isolateHistory.of("full"),
  #|       slot.cm.Transaction.userEvent.of("review.accept"),
  #|     ],
  #|   });
  #| }

///|
#cfg(target="js")
fn review_editor_dispatch(from : Int32, to : Int32, insert : String) -> Unit {
  review_editor_dispatch_raw(REVIEW_EDITOR_SLOT, from, to, insert)
}

///|
/// The review section floats over the canvas with the source panel, so it
/// stays collapsed behind one toggle until requested.
fn source_review_toggle(
  emit : @rabbita.Emit[SourceDemoMsg],
  open : Bool,
) -> @rabbita.Html {
  @html.button(
    id="review-toggle",
    type_="button",
    on_click=emit(ToggleReview),
    attrs=@html.Attrs::build().aria_expanded(open.to_string()),
    if open {
      "Hide review"
    } else {
      "Review proposal"
    },
  )
}

///|
fn source_review_view(
  emit : @rabbita.Emit[SourceDemoMsg],
  open : Bool,
  panel : ReviewPanel,
) -> @rabbita.Html {
  guard open else { return @html.nothing }
  @html.div(id="review-panel", class="review-panel", [
    @html.div(class="source-actions", [
      @html.button(
        id="review-prepare-audible",
        type_="button",
        on_click=emit(PrepareReview(FeedsInput(consumer="bus", port="input"))),
        "Propose osc.freq 880 (feeding bus)",
      ),
      @html.button(
        id="review-prepare-field",
        type_="button",
        on_click=emit(PrepareReview(FieldOnly)),
        "Propose osc.freq 880 (field only)",
      ),
      @html.button(
        id="review-refresh",
        type_="button",
        on_click=emit(RefreshReview),
        "Refresh preview",
      ),
      @html.button(
        id="review-accept",
        type_="button",
        disabled=panel.review_id is None,
        on_click?=panel.review_id.map(id => emit(AcceptReview(id))),
        "Accept reviewed change",
      ),
      @html.button(
        id="review-discard",
        type_="button",
        disabled=panel.review_id is None,
        on_click?=panel.review_id.map(id => emit(DiscardReview(id))),
        "Discard",
      ),
    ]),
    @html.p(id="review-target", class="hint", [@html.text(panel.target)]),
    @html.pre(id="review-diff", class="hint", [@html.text(panel.diff)]),
    @html.p(id="review-dependency", class="hint", [@html.text(panel.dependency)]),
    @html.p(id="review-status", class="hint", [@html.text(panel.message)]),
  ])
}
