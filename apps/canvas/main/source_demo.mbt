///|
using @rabbita {type Cmd, type Emit, type Html}

///|
using @html {a, aside, button, div, h2, nothing, p, span, text}

///|
/// URL encoding stays with the browser; the source-mode policy stays in MoonBit.
#cfg(target="js")
extern "js" fn browser_url_with_query(
  href : String,
  key : String,
  value : String,
) -> String =
  #| (href, key, value) => {
  #|   const url = new URL(href);
  #|   url.searchParams.set(key, value);
  #|   return url.toString();
  #| }

///|
#cfg(target="js")
extern "js" fn browser_url_without_query(href : String, key : String) -> String =
  #| (href, key) => {
  #|   const url = new URL(href);
  #|   url.searchParams.delete(key);
  #|   return url.toString();
  #| }

///|
#cfg(target="js")
fn source_mode_url(href : String, enabled : Bool) -> String {
  if enabled {
    browser_url_with_query(href, "source", "1")
  } else {
    browser_url_without_query(href, "source")
  }
}

///|
/// Run `run` on a browser microtask. This is load-bearing for the
/// source-graph settle subscription: settle fires synchronously inside the
/// attachment mutation, before `SourceBackedGraph.source` has been updated, so
/// `SyncFromGraph` must run only after that mutation returns (see
/// `source_graph_change_sub`).
///
/// There is deliberately no `#cfg(not(target="js"))` fallback: the source demo
/// package is pinned to `supported_targets = "js"`, so widening that target set
/// must first provide a defer primitive with this post-mutation ordering.
#cfg(target="js")
fn defer_sync(run : () -> Unit) -> Unit {
  @dom.window().queue_microtask(run)
}

///|
/// CodeMirror's own history is the source editor's only Undo stack. A
/// replacement without a user event (graph operations, accepted reviews)
/// becomes its own Undo step instead of merging with adjacent typing.
#cfg(target="js")
extern "js" fn source_editor_history_raw(cm : @js.Value) -> @js.Value =
  #| (cm) => [
  #|   cm.history(),
  #|   cm.keymap.of(cm.historyKeymap),
  #|   cm.EditorState.transactionExtender.of((tr) =>
  #|     tr.docChanged && tr.annotation(cm.Transaction.userEvent) === undefined
  #|       ? { annotations: cm.isolateHistory.of("full") }
  #|       : null),
  #| ]

///|
#cfg(target="js")
fn source_editor_extension(cm : @js.Value) -> @cm_js.Extension {
  @cm_js.js_extension_combine([
    @cm_js.raw_extension(source_editor_history_raw(cm)),
    review_editor_capture(cm),
  ])
}

///|
priv struct SourceDemoModel {
  handle : Int32
  editor : String
  // `dirty` is true while the editor's current text is not graph-valid. The
  // source always tracks the editor buffer (see `apply_codemirror_changes`), so
  // `dirty` is purely a status/validity signal; it also gates `SyncFromGraph`
  // as a guard against pushing an out-of-band source over invalid typing.
  dirty : Bool
  parser_failed : Bool
  mounted : Bool
  status : String
  status_tone : @status.Tone
  review_open : Bool
  review : ReviewPanel
  on_change : () -> Unit
  on_terminal : () -> Unit
}

///|
/// The callback is a stable mount capability, not reactive state. Exclude it
/// from equality so the current Rabbita state API can retain the model without
/// comparing function values.
impl Eq for SourceDemoModel with fn equal(self, other) {
  self.handle == other.handle &&
  self.editor == other.editor &&
  self.dirty == other.dirty &&
  self.parser_failed == other.parser_failed &&
  self.mounted == other.mounted &&
  self.status == other.status &&
  self.status_tone == other.status_tone &&
  self.review_open == other.review_open &&
  self.review == other.review
}

///|
/// Element id of the source-panel CodeMirror editor. It serves as both the
/// host DOM element id (the `view` renders an empty `div` with this id) and the
/// binding's logical editor id, so `mount` and `listen` address the same view.
const SOURCE_CM_EDITOR_ID = "source-editor-cm"

///|
priv enum SourceNoticeOperation {
  Renamed
  ParameterUpdated(String)
  Inserted(String)
  Deleted
  ContextOperation
}

///|
priv enum SourceDemoMsg {
  // Full post-change CodeMirror document; tracks the editor's text so `Apply`
  // and `SyncFromGraph` reason against what the user actually sees, even when
  // a change was rolled back by the graph.
  EditorSynced(String)
  // Ordered per-change deltas of one CodeMirror transaction; lowered into the
  // graph-dsl source through `apply_edit`.
  SourceChanged(Array[@codemirror.ChangeDelta])
  ApplySource
  ConnectSample
  InsertReverb
  SyncFromGraph
  Mounted
  MountFailed(String)
  CanvasOperation(CanvasSourceMessage)
  ToggleReview
  PrepareReview(ProposalPurpose)
  RefreshReview
  // Review ids come from the rendered button, so a click always names the
  // review the human actually saw, even before the next repaint.
  AcceptReview(Int32)
  DiscardReview(Int32)
  ReviewAcceptFinished(Int32, AcceptOutcome)
}

///|
fn source_toggle_view(enabled : Bool, href : String) -> Html {
  a(
    id="source-mode-toggle",
    class="mode-toggle",
    href~,
    title=if enabled {
      "Reload the demo with the local canvas runtime adapter"
    } else {
      "Reload the demo with graph-dsl source as the backing store"
    },
    if enabled {
      "Return to canvas runtime"
    } else {
      "Open source-backed demo"
    },
  )
}

///|
fn source_demo_notify(model : SourceDemoModel) -> Cmd {
  @rabbita.effect(fn() { (model.on_change)() })
}

///|
/// Mount the source-panel CodeMirror editor into the `SOURCE_CM_EDITOR_ID`
/// host and report readiness through `Mounted`. The per-change `listen`
/// subscription only attaches once `mounted` is true, because the binding's
/// sub loader is a no-op until the editor exists in its registry.
fn mount_source_cm_cmd(
  emit : Emit[SourceDemoMsg],
  model : SourceDemoModel,
) -> Cmd {
  @codemirror.mount(
    SOURCE_CM_EDITOR_ID,
    SOURCE_CM_EDITOR_ID,
    init_doc=model.editor,
    source="global:__canopy_codemirror",
    initial_extension=Some(cm => source_editor_extension(cm)),
    on_mounted=emit(Mounted),
    failed=emit.map(message => MountFailed(message)),
  )
}

///|
fn source_demo_status_from_result(
  result : SourceGraphOperationResultJson,
  success_message : String,
  failure_prefix : String,
) -> (String, @status.Tone) {
  if result.applied {
    (success_message, @status.Success)
  } else {
    let detail = match result.message {
      Some(message) => message
      None =>
        if result.diagnostics.is_empty() {
          "operation was rejected"
        } else {
          result.diagnostics.join("; ")
        }
    }
    (failure_prefix + ": " + detail, @status.Error)
  }
}

///|
fn source_demo_external_status(
  result : SourceGraphOperationResultJson,
  operation : SourceNoticeOperation,
) -> (String, @status.Tone) {
  let (success_message, failure_prefix) = match operation {
    Renamed =>
      (
        "Renamed node binding through graph-dsl source.", "Source rename rejected",
      )
    ParameterUpdated(detail) =>
      (
        "Updated \{detail} through graph-dsl source.",
        "Source parameter edit rejected",
      )
    Inserted(detail) =>
      ("Inserted \{detail} through graph-dsl source.", "Source insert rejected")
    Deleted =>
      (
        result.message.unwrap_or("Deleted selection through graph-dsl source."),
        "Source delete rejected",
      )
    ContextOperation =>
      (
        result.message.unwrap_or(
          "Source synchronized from graph-dsl backing store.",
        ),
        "Source context operation rejected",
      )
  }
  source_demo_status_from_result(result, success_message, failure_prefix)
}

///|
/// Fold a graph-side operation result (Connect / Insert / Apply) into the next
/// command and model. On success the canonical `result.source` is pushed back
/// into CodeMirror via `set_doc` (echo-suppressed, skip-equal) and the editor
/// is marked clean.
///
/// `dirty_on_reject` is the dirty flag to set when the operation is rejected.
/// `dirty` means "the editor's current text is not graph-valid". A rejected
/// Apply leaves the editor holding the invalid source it tried to apply, so it
/// passes `true`. Connect / Insert never touch the editor (and can be rejected
/// for an already-invalid current source, before any rollback), so they must
/// PRESERVE the prior `dirty` by passing `model.dirty` — not force it `false`,
/// which would wrongly clear dirtiness the editor still has.
fn source_demo_result_step(
  model : SourceDemoModel,
  result : SourceGraphOperationResultJson,
  status : String,
  status_tone : @status.Tone,
  dirty_on_reject~ : Bool,
) -> (Cmd, SourceDemoModel) {
  if result.applied {
    (
      @rabbita.batch([
        source_demo_notify(model),
        @codemirror.set_doc(SOURCE_CM_EDITOR_ID, result.source),
      ]),
      { ..model, editor: result.source, dirty: false, status, status_tone, },
    )
  } else {
    (
      source_demo_notify(model),
      { ..model, dirty: dirty_on_reject, status, status_tone, },
    )
  }
}

///|
fn source_demo_update_healthy(
  emit : Emit[SourceDemoMsg],
  msg : SourceDemoMsg,
  model : SourceDemoModel,
) -> (Cmd, SourceDemoModel) raise Failure {
  match msg {
    EditorSynced(source) => (@rabbita.none, { ..model, editor: source, })
    CanvasOperation(ParserStopped) => raise Failure("graph parser stopped")
    SourceChanged(changes) => {
      // The editor is the source of truth for text. Lower the change
      // incrementally, passing the editor's post-change buffer (`model.editor`,
      // set by the preceding `EditorSynced`) as the authoritative target: the
      // adapter keeps its source equal to the editor and reconciles editor-wins
      // if an out-of-band graph mutation diverged them, so a transiently-invalid
      // edit recovers incrementally with stable node identity (no whole-source
      // churn). We never `set_doc` here — CodeMirror already holds the text; the
      // canvas keeps rendering the last-good graph while the source is invalid,
      // and `dirty` only records that validity.
      let result = apply_source_graph_codemirror_changes(
        model.handle,
        changes,
        model.editor,
      )
      let success_message = "Editor changes lowered into graph-dsl source."
      let failure_prefix = "Editor change rejected; canvas is rendering last-good graph"
      let (status, status_tone) = source_demo_status_from_result(
        result, success_message, failure_prefix,
      )
      (
        source_demo_notify(model),
        { ..model, dirty: !result.applied, status, status_tone, },
      )
    }
    ApplySource => {
      let result = set_source_graph_source_checked(model.handle, model.editor)
      let success_message = "Source applied; render state is reparsed from Loom GraphDoc."
      let failure_prefix = "Current source is invalid; canvas is rendering last-good graph"
      let (status, status_tone) = source_demo_status_from_result(
        result, success_message, failure_prefix,
      )
      // Apply lowers the editor's own text, so a rejection leaves the editor
      // holding invalid source → dirty.
      source_demo_result_step(
        model,
        result,
        status,
        status_tone,
        dirty_on_reject=true,
      )
    }
    ConnectSample => {
      let result = source_graph_connect_sample_result(model.handle)
      let success_message = "Connected meter.input to osc.out through graph-dsl source."
      let (status, status_tone) = source_demo_status_from_result(
        result, success_message, "Source operation rejected",
      )
      // A rejected connect never edits the editor, so its validity is unchanged.
      source_demo_result_step(
        model,
        result,
        status,
        status_tone,
        dirty_on_reject=model.dirty,
      )
    }
    InsertReverb => {
      let result = source_graph_insert_unique_result(
        model.handle,
        "reverb",
        "plate",
      )
      let success_message = "Inserted reverb = plate() from canonical source."
      let (status, status_tone) = source_demo_status_from_result(
        result, success_message, "Source operation rejected",
      )
      // A rejected insert never edits the editor, so its validity is unchanged.
      source_demo_result_step(
        model,
        result,
        status,
        status_tone,
        dirty_on_reject=model.dirty,
      )
    }
    CanvasOperation(Completed(operation, result)) =>
      source_demo_canvas_result(model, operation, result)
    CanvasOperation(Request(request, reply)) => {
      let (operation, result) = apply_canvas_source_request(
        model.handle,
        request,
      )
      let (command, next) = source_demo_canvas_result(model, operation, result)
      (
        @rabbita.batch([
          command,
          canvas_source_reply_cmd(
            reply,
            if result.applied {
              Applied
            } else {
              Rejected
            },
          ),
        ]),
        next,
      )
    }
    SyncFromGraph => {
      // Like external operation notices, graph synchronization must preserve
      // invalid editor text until an editor-originated operation resolves it.
      if model.dirty {
        return (@rabbita.none, model)
      }
      let source = get_source_graph_source(model.handle)
      if source == model.editor {
        (@rabbita.none, model)
      } else {
        (
          @codemirror.set_doc(SOURCE_CM_EDITOR_ID, source),
          {
            ..model,
            editor: source,
            status: "Source synchronized from graph-dsl backing store.",
            status_tone: @status.Success,
          },
        )
      }
    }
    ToggleReview =>
      (@rabbita.none, { ..model, review_open: !model.review_open, })
    PrepareReview(purpose) =>
      (
        @rabbita.none,
        { ..model, review: source_review_prepare(model.handle, purpose), },
      )
    RefreshReview =>
      (
        @rabbita.none,
        { ..model, review: source_review_refresh(model.handle, model.review), },
      )
    DiscardReview(review_id) =>
      (
        @rabbita.none,
        {
          ..model,
          review: source_review_discard(model.handle, model.review, review_id),
        },
      )
    AcceptReview(review_id) =>
      (
        source_review_accept_cmd(model.handle, review_id, outcome => {
          emit(ReviewAcceptFinished(review_id, outcome))
        }),
        model,
      )
    ReviewAcceptFinished(review_id, outcome) =>
      (
        source_demo_notify(model),
        {
          ..model,
          review: source_review_after_accept(model.review, review_id, outcome),
        },
      )
    Mounted => (@rabbita.none, { ..model, mounted: true, })
    MountFailed(message) =>
      // `mounted` stays at its prior value (false): mount fires once via
      // the init command, so a failure can only arrive while `mounted` is still
      // false. No need to set it here.
      (
        @rabbita.none,
        {
          ..model,
          status: "CodeMirror failed to mount: " + message,
          status_tone: @status.Error,
        },
      )
  }
}

///|
fn source_demo_canvas_result(
  model : SourceDemoModel,
  operation : SourceNoticeOperation,
  result : SourceGraphOperationResultJson,
) -> (Cmd, SourceDemoModel) {
  let (status, status_tone) = source_demo_external_status(result, operation)
  // Delayed canvas results must not replace newer invalid editor text.
  if model.dirty && result.applied {
    return (source_demo_notify(model), { ..model, status, status_tone, })
  }
  source_demo_result_step(
    model,
    result,
    status,
    status_tone,
    dirty_on_reject=model.dirty,
  )
}

///|
/// Keep a Loom parser Failure distinct from graph syntax rejection. The source
/// text remains editable and synchronized in the model, but every operation
/// touching the terminal attachment is stopped.
fn source_demo_update(
  emit : Emit[SourceDemoMsg],
  msg : SourceDemoMsg,
  model : SourceDemoModel,
) -> (Cmd, SourceDemoModel) {
  if model.parser_failed {
    return match msg {
      EditorSynced(source) => (@rabbita.none, { ..model, editor: source, })
      CanvasOperation(Request(_, reply)) =>
        (canvas_source_reply_cmd(reply, ParserStopped), model)
      _ => (@rabbita.none, model)
    }
  }
  source_demo_update_healthy(emit, msg, model) catch {
    Failure::Failure(_) =>
      (
        @rabbita.batch([
          @rabbita.effect(() => (model.on_terminal)()),
          match msg {
            CanvasOperation(Request(_, reply)) =>
              canvas_source_reply_cmd(reply, ParserStopped)
            _ => @rabbita.none
          },
        ]),
        {
          ..model,
          dirty: true,
          parser_failed: true,
          status: "The graph parser stopped. Source text remains available; reload to recover.",
          status_tone: @status.Error,
        },
      )
  }
}

///|
/// Payload for the reactive source-graph change subscription. Carries the
/// graph handle (which graph to observe) and the tagger that turns a settle
/// ping into a `SyncFromGraph` message.
priv suberror SourceGraphSub {
  GraphChanged(Int32, @rabbita.Emit[Unit])
}

///|
/// Reactive replacement for the former `@sub.every(250, SyncFromGraph)` poll:
/// bridges the `GraphAttachment` settle-observer (via `source_graph_subscribe`)
/// into an `Emit`. It pings on every settle regardless of origin; the
/// `SyncFromGraph` handler pulls the source and dedupes (`dirty` /
/// `source == editor` guards), so panel-origin echoes are no-ops.
///
/// The ping is delivered on a microtask (see `defer_sync` in the loader): the
/// settle fires synchronously inside the attachment mutation, before the
/// `SourceBackedGraph.source` wrapper finishes updating, so a same-tick pull
/// would read stale source. Deferring also means `scheduler.add` never runs
/// inside an in-progress drain, so there is no reentrancy to reason about.
fn source_graph_change_sub(
  handle : Int32,
  tagger : @rabbita.Emit[Unit],
) -> @sub.Sub {
  // Key on the handle only (not the tagger identity) so re-renders rebind the
  // tagger via `update_tagger` rather than reinstalling the subscription.
  @sub.custom_sub(
    "source_graph.changed(handle=\{handle})",
    @sub.Scope::Local,
    GraphChanged(handle, tagger),
    @sub.SubLoader(source_graph_change_sub_loader),
  )
}

///|
fn source_graph_change_sub_loader(
  payload : Error,
  scheduler : &@cmd.Scheduler,
) -> @sub.RunningSub? {
  match payload {
    GraphChanged(handle, tagger) => {
      let mut current_tagger = tagger
      // Coalesce a burst of settle pings into a single sync. One turn can
      // settle the attachment several times (a rejected graph operation settles
      // its edit and then its rollback; several editor batches can land before
      // the deferred sync runs), each firing this observer; but `SyncFromGraph`
      // only pulls the *final* source, so all but one ping per turn are
      // redundant TEA cycles. Hold `sync_pending` from the first ping until the
      // deferred sync actually runs, so one turn schedules just one
      // `SyncFromGraph`.
      let mut sync_pending = false
      let mut active = true
      match
        source_graph_subscribe(handle, fn() {
          guard active && !sync_pending else { return }
          sync_pending = true
          // Deliver on a microtask: the settle ping fires *inside* the
          // attachment mutation, before `SourceBackedGraph.source` (what
          // `SyncFromGraph` pulls via `get_source_graph_source`) is updated for
          // a canvas-origin op. Deferring lets that synchronous mutation finish
          // so the sync reads the canonical post-mutation source — and keeps
          // `scheduler.add` out of any in-progress drain (no reentrancy).
          //
          // Clear `sync_pending` *before* `scheduler.add` so that if draining
          // the sync somehow provokes a fresh settle, it re-arms and is not
          // swallowed; settles that merely piled up before this microtask are
          // already coalesced into this one run.
          defer_sync(fn() {
            sync_pending = false
            if active {
              scheduler.add(current_tagger(()))
            }
          })
        }) {
        Some(subscription) =>
          Some({
            unload: fn(_) {
              active = false
              subscription.unsubscribe()
            },
            update_tagger: fn(payload) {
              guard payload is GraphChanged(_, new_tagger) else { return }
              current_tagger = new_tagger
            },
          })
        None => None
      }
    }
    _ => None
  }
}

///|
priv suberror CanvasSourceSub {
  CanvasSourceBinding(
    ((CanvasSourceMessage) -> Unit) -> Unit,
    @rabbita.Emit[CanvasSourceMessage],
  )
}

///|
fn canvas_source_sub(
  register : ((CanvasSourceMessage) -> Unit) -> Unit,
  tagger : @rabbita.Emit[CanvasSourceMessage],
) -> @sub.Sub {
  @sub.custom_sub(
    "source_demo.canvas",
    @sub.Scope::Local,
    CanvasSourceBinding(register, tagger),
    @sub.SubLoader(canvas_source_sub_loader),
  )
}

///|
fn canvas_source_sub_loader(
  payload : Error,
  scheduler : &@cmd.Scheduler,
) -> @sub.RunningSub? {
  match payload {
    CanvasSourceBinding(register, tagger) => {
      let mut current_tagger = tagger
      let mut active = true
      register(fn(message) {
        if active {
          scheduler.add(current_tagger(message))
        }
      })
      Some({
        unload: fn(_) { active = false },
        update_tagger: fn(payload) {
          guard payload is CanvasSourceBinding(_, new_tagger) else { return }
          current_tagger = new_tagger
        },
      })
    }
    _ => None
  }
}

///|
fn source_demo_subscriptions(
  model : SourceDemoModel,
  emit : Emit[SourceDemoMsg],
  register : ((CanvasSourceMessage) -> Unit) -> Unit,
) -> @sub.Sub {
  let ingress = canvas_source_sub(
    register,
    emit.map(message => CanvasOperation(message)),
  )
  // Canvas requests are independent of CodeMirror mount readiness.
  guard model.mounted else { return ingress }
  @sub.batch([
    ingress,
    if model.parser_failed {
      @sub.none
    } else {
      source_graph_change_sub(model.handle, emit.map(_ => SyncFromGraph))
    },
    @codemirror.listen(
      SOURCE_CM_EDITOR_ID,
      doc=emit.map(source => EditorSynced(source)),
      on_change=emit.map(changes => SourceChanged(changes)),
    ),
  ])
}

///|
fn source_demo_view(
  emit : Emit[SourceDemoMsg],
  model : SourceDemoModel,
) -> Html {
  aside(
    id="source-panel",
    class="panel source-panel",
    attrs=@html.Attrs::build().aria_label("Graph DSL source"),
    [
      div(class="panel-title", [h2("Graph source"), span("Canonical DSL")]),
      // CodeMirror mounts into this host imperatively; the `nothing` child
      // keeps rabbita's vdom from reconciling (and clearing) the editor DOM.
      div(
        id=SOURCE_CM_EDITOR_ID,
        class="source-editor source-editor-cm",
        nothing,
      ),
      div(class="source-actions", [
        button(
          id="source-apply",
          type_="button",
          on_click=emit(ApplySource),
          "Apply source",
        ),
        button(
          id="source-connect",
          type_="button",
          on_click=emit(ConnectSample),
          "Connect osc → meter",
        ),
        button(
          id="source-insert",
          type_="button",
          on_click=emit(InsertReverb),
          "Insert reverb",
        ),
        source_review_toggle(emit, model.review_open),
      ]),
      p(
        id="source-status",
        class="hint source-status",
        attrs=model.status_tone.attrs(),
        style=["margin-top: 12px"],
        [text(model.status)],
      ),
      source_review_view(emit, model.review_open, model.review),
    ],
  )
}

///|
#warnings("-alert_unstable")
#cfg(target="js")
fn mount_source_demo(
  handle : Int32,
  enabled : Bool,
  on_change : () -> Unit,
  register : ((CanvasSourceMessage) -> Unit) -> Unit,
  on_terminal : () -> Unit,
) -> Unit {
  let href = source_mode_url(@dom.window().current_url(), !enabled)
  @rabbita.new(() => @rabbita.Val::constant(source_toggle_view(enabled, href))).mount(
    "source-mode-root",
  )
  guard enabled else { return }
  @rabbita.new(fn() {
    let model = {
      handle,
      editor: get_source_graph_source(handle),
      dirty: false,
      parser_failed: false,
      mounted: false,
      status: "Source mode active: operations lower into graph-dsl text.",
      status_tone: @status.Info,
      review_open: false,
      review: ReviewPanel::empty(),
      on_change,
      on_terminal,
    }
    let (cell, emit) = @rabbita.create_state_with_init(
      init=fn(emit) { (model, mount_source_cm_cmd(emit, model)) },
      update=fn(model, msg, emit) {
        let (command, next) = source_demo_update(emit, msg, model)
        (next, command)
      },
      subscriptions=fn(model, emit) {
        source_demo_subscriptions(model, emit, register)
      },
    )
    cell.view(model => source_demo_view(emit, model))
  }).mount("source-panel-root")
}
