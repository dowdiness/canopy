///| Deterministic Promise/Abort transport shell for browser lifecycle tests.

///|
/// The driver owns transport state and one cognition lifecycle. Candidate
/// validation, dry-run, DOM application, and revision mutation remain in the
/// existing replay/session boundary.
extern "js" fn async_transport_deferred(
  signal : @js_async.AbortSignal,
) -> @js.Any =
  #|(signal) => {
  #|  let resolveNative;
  #|  let rejectNative;
  #|  const promise = new Promise((resolve, reject) => {
  #|    resolveNative = resolve;
  #|    rejectNative = reject;
  #|  });
  #|  if (signal && typeof signal.addEventListener === 'function') {
  #|    signal.addEventListener('abort', () => {
  #|      rejectNative(new Error('AbortError'));
  #|    });
  #|  }
  #|  return { promise, resolve: resolveNative, reject: rejectNative };
  #|}

///|
extern "js" fn async_transport_resolve(deferred : @js.Any) -> Unit =
  #|(deferred) => { deferred.resolve(); }

///|
extern "js" fn async_transport_reject(deferred : @js.Any) -> Unit =
  #|(deferred) => { deferred.reject(new Error('ProviderRejected')); }

///|
priv enum AsyncPendingKind {
  Chunk(payload~ : String)
  Final
  Failure(code~ : String, message~ : String)
}

///|
priv enum AsyncPendingStatus {
  Open
  Settled
  Aborted
}

///|
priv struct AsyncPending {
  id : Int32
  generation_id : @cognition_genui.GenerativeUiGenerationId
  base_revision : @cognition_genui.GenerativeUiRevision
  sequence : Int32
  kind : AsyncPendingKind
  deferred : @js.Any
  promise : @js_async.Promise[Unit]
  controller : @js_async.AbortController
  mut status : AsyncPendingStatus
}

///|
priv enum AsyncProviderStatus {
  Open
  Resolved(payload~ : String)
  Rejected(code~ : String, message~ : String)
  Aborted
}

///|
/// Opaque handle to a pending async provider delivery attached to an
/// `AsyncDriver`.
priv struct AsyncProvider {
  driver : AsyncDriver
  generation_id : @cognition_genui.GenerativeUiGenerationId
  base_revision : @cognition_genui.GenerativeUiRevision
  sequence : Int32
  deferred : @js.Any
  promise : @js_async.Promise[Unit]
  controller : @js_async.AbortController
  mut status : AsyncProviderStatus
}

///|
priv enum DriverPhase {
  Active(current_pending~ : AsyncPending?)
  Closed
}

///|
/// Opaque handle to an async generation driver bound to a `JsxSession`.
priv struct AsyncDriver {
  session : @genui_internal.SessionHandle
  lifecycle : @cognition_genui.GenerativeUiLifecycle
  mut generation_id : @cognition_genui.GenerativeUiGenerationId
  generation_ids : Map[Int32, @cognition_genui.GenerativeUiGenerationId]
  mut base_revision : @cognition_genui.GenerativeUiRevision
  mut next_sequence : Int32
  mut next_pending_id : Int32
  pending : @queue.Queue[AsyncPending]
  mut phase : DriverPhase
  providers : Array[AsyncProvider]
  mut commit_count : Int32
  mut abort_observed : Bool
}

///|
fn async_transition_js(
  transition : @cognition_genui.GenerativeUiTransition,
) -> @js.Any {
  let json = match transition {
    @cognition_genui.GenerativeUiTransition::Started(generation_id~) =>
      Json::object({
        "kind": Json::string("started"),
        "generationId": Json::number(generation_id.to_int().to_double()),
      })
    @cognition_genui.GenerativeUiTransition::ChunkAccepted(sequence~) =>
      Json::object({
        "kind": Json::string("chunk_accepted"),
        "sequence": Json::number(sequence.to_double()),
      })
    @cognition_genui.GenerativeUiTransition::DuplicateChunk(sequence~) =>
      Json::object({
        "kind": Json::string("duplicate_chunk"),
        "sequence": Json::number(sequence.to_double()),
      })
    @cognition_genui.GenerativeUiTransition::Finalized =>
      Json::object({ "kind": Json::string("finalized") })
    @cognition_genui.GenerativeUiTransition::DryRunStarted =>
      Json::object({ "kind": Json::string("dry_run_started") })
    @cognition_genui.GenerativeUiTransition::ApplyStarted =>
      Json::object({ "kind": Json::string("apply_started") })
    @cognition_genui.GenerativeUiTransition::Committed(revision~) =>
      Json::object({
        "kind": Json::string("committed"),
        "revision": Json::number(revision.to_int().to_double()),
      })
    @cognition_genui.GenerativeUiTransition::Cancelled =>
      Json::object({ "kind": Json::string("cancelled") })
    @cognition_genui.GenerativeUiTransition::Rejected(reason~) =>
      Json::object({
        "kind": Json::string("rejected"),
        "reason": Json::string(async_rejection_code(reason)),
      })
    @cognition_genui.GenerativeUiTransition::Failed(reason~) =>
      Json::object({
        "kind": Json::string("failed"),
        "reason": Json::string(async_rejection_code(reason)),
      })
    @cognition_genui.GenerativeUiTransition::Ignored(reason~) =>
      Json::object({
        "kind": Json::string("ignored"),
        "reason": Json::string(async_ignore_code(reason)),
      })
  }
  @genui_internal.json_to_js(json)
}

///|
fn async_error_js(code : String, message : String) -> @js.Any {
  @genui_internal.json_to_js(
    Json::object({
      "kind": Json::string("provider_failed"),
      "code": Json::string(code),
      "reason": Json::string(message),
    }),
  )
}

///|
fn async_aborted_js() -> @js.Any {
  @genui_internal.json_to_js(Json::object({ "kind": Json::string("aborted") }))
}

///|
fn async_unexpected_provider_js(message : String) -> @js.Any {
  @genui_internal.json_to_js(
    Json::object({
      "kind": Json::string("provider_failed"),
      "code": Json::string("unexpected_rejection"),
      "reason": Json::string(message),
    }),
  )
}

///|
fn async_action_ok() -> @js.Any {
  let result = @js.object()
  result.set("success", @js.any(true))
  result
}

///|
fn async_rejection_code(
  reason : @cognition_genui.GenerativeUiRejection,
) -> String {
  match reason {
    @cognition_genui.GenerativeUiRejection::InvalidSequence(..) =>
      "invalid_sequence"
    @cognition_genui.GenerativeUiRejection::SequenceGap(..) => "sequence_gap"
    @cognition_genui.GenerativeUiRejection::ConflictingDuplicate(..) =>
      "conflicting_duplicate"
    @cognition_genui.GenerativeUiRejection::InputLimitExceeded(..) =>
      "input_limit_exceeded"
    @cognition_genui.GenerativeUiRejection::BaseRevisionMismatch(..) =>
      "base_revision_mismatch"
    @cognition_genui.GenerativeUiRejection::InvalidCandidate(..) =>
      "invalid_candidate"
    @cognition_genui.GenerativeUiRejection::DryRunFailed(..) => "dry_run_failed"
    @cognition_genui.GenerativeUiRejection::ApplyFailed(..) => "apply_failed"
    @cognition_genui.GenerativeUiRejection::ApplyRevisionMismatch(..) =>
      "apply_revision_mismatch"
  }
}

///|
fn async_ignore_code(
  reason : @cognition_genui.GenerativeUiIgnoreReason,
) -> String {
  match reason {
    @cognition_genui.GenerativeUiIgnoreReason::StaleGeneration =>
      "stale_generation"
    @cognition_genui.GenerativeUiIgnoreReason::TerminalState => "terminal_state"
    @cognition_genui.GenerativeUiIgnoreReason::EventNotAcceptedInPhase =>
      "event_not_accepted_in_phase"
    @cognition_genui.GenerativeUiIgnoreReason::CancellationTooLate =>
      "cancellation_too_late"
  }
}

///|
fn async_new_pending(
  driver : AsyncDriver,
  generation_id : @cognition_genui.GenerativeUiGenerationId,
  base_revision : @cognition_genui.GenerativeUiRevision,
  sequence : Int32,
  kind : AsyncPendingKind,
) -> AsyncPending {
  let id = driver.next_pending_id
  driver.next_pending_id += 1
  let controller = @js_async.AbortController::new()
  let deferred = async_transport_deferred(controller.signal())
  let promise : @js_async.Promise[Unit] = deferred.get("promise").cast()
  {
    id,
    generation_id,
    base_revision,
    sequence,
    kind,
    deferred,
    promise,
    controller,
    status: Open,
  }
}

///|
fn async_start_driver(
  session : @genui_internal.SessionHandle,
  base_revision : Int32,
) -> AsyncDriver {
  let revision = @cognition_genui.GenerativeUiRevision::GenerativeUiRevision(
    base_revision,
  )
  let lifecycle = @cognition_genui.GenerativeUiLifecycle::GenerativeUiLifecycle()
  let generation_id = match
    lifecycle.dispatch(
      @cognition_genui.GenerativeUiEvent::Start(base_revision=revision),
    ) {
    @cognition_genui.GenerativeUiTransition::Started(generation_id~) =>
      generation_id
    _ => abort("async lifecycle did not start")
  }
  let generation_ids : Map[Int32, @cognition_genui.GenerativeUiGenerationId] = Map([],
  )
  generation_ids[generation_id.to_int()] = generation_id
  {
    session,
    lifecycle,
    generation_id,
    generation_ids,
    base_revision: revision,
    next_sequence: 0,
    next_pending_id: 1,
    pending: @queue.Queue([]),
    phase: Active(current_pending=None),
    providers: [],
    commit_count: 0,
    abort_observed: false,
  }
}

///|
/// Create a new async generation driver bound to a `JsxSession`.
fn async_driver_handle_js(driver : AsyncDriver) -> @js.Any {
  let handle = @js.object()
  handle.set("start", @js.fn0(() => async_driver_start(driver)))
  handle.set(
    "queueChunk",
    @js.fn1((options : @js.Any) => {
      try {
        let obj = @genui_internal.js_require_object(
          options, "queueChunk options",
        )
        let generation_id = @genui_internal.js_require_int(obj, "generationId")
        let base_revision = @genui_internal.js_require_int(obj, "baseRevision")
        let sequence = @genui_internal.js_require_int(obj, "sequence")
        let payload = @genui_internal.js_require_string(obj, "payload")
        async_driver_queue_chunk(
          driver, generation_id, base_revision, sequence, payload,
        )
      } catch {
        @genui_internal.OptionsError(message) =>
          @genui_internal.api_error_js("InvalidOptions", message)
      }
    }),
  )
  handle.set(
    "queueFinal",
    @js.fn1((options : @js.Any) => {
      try {
        let obj = @genui_internal.js_require_object(
          options, "queueFinal options",
        )
        let generation_id = @genui_internal.js_require_int(obj, "generationId")
        let base_revision = @genui_internal.js_require_int(obj, "baseRevision")
        let sequence = @genui_internal.js_require_int(obj, "sequence")
        async_driver_queue_final(driver, generation_id, base_revision, sequence)
      } catch {
        @genui_internal.OptionsError(message) =>
          @genui_internal.api_error_js("InvalidOptions", message)
      }
    }),
  )
  handle.set(
    "queueFailure",
    @js.fn1((options : @js.Any) => {
      try {
        let obj = @genui_internal.js_require_object(
          options, "queueFailure options",
        )
        let generation_id = @genui_internal.js_require_int(obj, "generationId")
        let base_revision = @genui_internal.js_require_int(obj, "baseRevision")
        let sequence = @genui_internal.js_require_int(obj, "sequence")
        let code = @genui_internal.js_require_string(obj, "code")
        let message = @genui_internal.js_require_string(obj, "message")
        async_driver_queue_failure(
          driver, generation_id, base_revision, sequence, code, message,
        )
      } catch {
        @genui_internal.OptionsError(message) =>
          @genui_internal.api_error_js("InvalidOptions", message)
      }
    }),
  )
  handle.set("waitNext", @js.fn0(() => async_driver_wait_next(driver)))
  handle.set(
    "resolveCurrent",
    @js.fn0(() => async_driver_resolve_current(driver)),
  )
  handle.set("resolveNext", @js.fn0(() => async_driver_resolve_next(driver)))
  handle.set("cancel", @js.fn0(() => async_driver_cancel(driver)))
  handle.set(
    "restart",
    @js.fn1((base_revision : Int32) => {
      async_driver_restart(driver, base_revision)
    }),
  )
  handle.set(
    "commit",
    @js.fn1((capabilities : @js.Any) => {
      async_driver_commit(driver, @genui_internal.js_to_json(capabilities))
    }),
  )
  handle.set("stats", @js.fn0(() => async_driver_stats(driver)))
  handle.set("close", @js.fn0(() => close_async_driver(driver)))
  handle.set(
    "createProvider",
    @js.fn1((options : @js.Any) => {
      try {
        let obj = @genui_internal.js_require_object(
          options, "createProvider options",
        )
        let generation_id = @genui_internal.js_require_int(obj, "generationId")
        let base_revision = @genui_internal.js_require_int(obj, "baseRevision")
        let sequence = @genui_internal.js_require_int(obj, "sequence")
        create_async_provider(driver, generation_id, base_revision, sequence)
      } catch {
        @genui_internal.OptionsError(message) =>
          @genui_internal.api_error_js("InvalidOptions", message)
      }
    }),
  )
  handle
}

///|
fn async_provider_handle_js(provider : AsyncProvider) -> @js.Any {
  let handle = @js.object()
  handle.set("wait", @js.fn0(() => async_provider_wait(provider)))
  handle.set(
    "resolve",
    @js.fn1((payload : String) => async_provider_resolve(provider, payload)),
  )
  handle.set(
    "reject",
    @js.fn2((code : String, message : String) => {
      async_provider_reject(provider, code, message)
    }),
  )
  handle.set("abort", @js.fn0(() => async_provider_abort(provider)))
  handle
}

///|
fn create_async_driver(
  session : @genui_internal.SessionHandle,
  base_revision : Int32,
) -> @js.Any {
  let driver = async_start_driver(session, base_revision)
  let result = @js.object()
  result.set("success", @js.any(true))
  result.set("driver", async_driver_handle_js(driver))
  result.set("generationId", @js.any(driver.generation_id.to_int()))
  result.set("revision", @js.any(base_revision))
  result
}

///|
/// Exported JS entrypoint for creating an async generation driver attached to
/// a `JsxSession` handle without coupling driver methods onto the session itself.
#export_name("createAsyncDriver")
pub fn create_async_driver_js(
  session_handle : @js.Any,
  base_revision : Int32,
) -> @js.Any {
  try {
    let session = @genui_internal.extract_session_handle(session_handle)
    create_async_driver(session, base_revision)
  } catch {
    @genui_internal.OptionsError(message) =>
      @genui_internal.api_error_js("InvalidOptions", message)
  }
}

///|
fn async_driver_start(driver : AsyncDriver) -> @js.Any {
  guard driver.phase is Active(..) else {
    return @genui_internal.api_error_js(
      "DriverClosed", "async driver is closed",
    )
  }
  @genui_internal.json_to_js(
    Json::object({
      "kind": Json::string("started"),
      "generationId": Json::number(driver.generation_id.to_int().to_double()),
    }),
  )
}

///|
fn async_driver_queue_chunk(
  driver : AsyncDriver,
  generation_id : Int32,
  base_revision : Int32,
  sequence : Int32,
  payload : String,
) -> @js.Any {
  guard driver.phase is Active(..) else {
    return @genui_internal.api_error_js(
      "DriverClosed", "async driver is closed",
    )
  }
  guard driver.generation_ids.get(generation_id) is Some(id) else {
    return @genui_internal.api_error_js(
      "GenerationUnavailable", "async generation is unavailable",
    )
  }
  let pending = async_new_pending(
    driver,
    id,
    @cognition_genui.GenerativeUiRevision::GenerativeUiRevision(base_revision),
    sequence,
    Chunk(payload~),
  )
  driver.pending.push(pending)
  if generation_id == driver.generation_id.to_int() &&
    sequence >= driver.next_sequence {
    driver.next_sequence = sequence + 1
  }
  async_action_ok()
}

///|
fn async_driver_queue_final(
  driver : AsyncDriver,
  generation_id : Int32,
  base_revision : Int32,
  sequence : Int32,
) -> @js.Any {
  guard driver.phase is Active(..) else {
    return @genui_internal.api_error_js(
      "DriverClosed", "async driver is closed",
    )
  }
  guard driver.generation_ids.get(generation_id) is Some(id) else {
    return @genui_internal.api_error_js(
      "GenerationUnavailable", "async generation is unavailable",
    )
  }
  let pending = async_new_pending(
    driver,
    id,
    @cognition_genui.GenerativeUiRevision::GenerativeUiRevision(base_revision),
    sequence,
    Final,
  )
  driver.pending.push(pending)
  async_action_ok()
}

///|
fn async_driver_queue_failure(
  driver : AsyncDriver,
  generation_id : Int32,
  base_revision : Int32,
  sequence : Int32,
  code : String,
  message : String,
) -> @js.Any {
  guard driver.phase is Active(..) else {
    return @genui_internal.api_error_js(
      "DriverClosed", "async driver is closed",
    )
  }
  guard driver.generation_ids.get(generation_id) is Some(id) else {
    return @genui_internal.api_error_js(
      "GenerationUnavailable", "async generation is unavailable",
    )
  }
  let pending = async_new_pending(
    driver,
    id,
    @cognition_genui.GenerativeUiRevision::GenerativeUiRevision(base_revision),
    sequence,
    Failure(code~, message~),
  )
  driver.pending.push(pending)
  async_action_ok()
}

///|
fn async_cancel_generation(
  driver : AsyncDriver,
  generation_id : @cognition_genui.GenerativeUiGenerationId,
  base_revision : @cognition_genui.GenerativeUiRevision,
  sequence : Int32,
) -> Unit {
  let input = @cognition_genui.GenerativeUiInput::cancel(
    generation_id~,
    base_revision~,
    sequence~,
  )
  let _ = driver.lifecycle.dispatch(
    @cognition_genui.GenerativeUiEvent::Input(input),
  )
}

///|
fn async_dispatch_pending(
  driver : AsyncDriver,
  pending : AsyncPending,
) -> @js.Any {
  guard driver.phase is Active(..) else {
    return @genui_internal.api_error_js(
      "DriverClosed", "async driver is closed",
    )
  }
  match pending.kind {
    Chunk(payload~) => {
      let input = @cognition_genui.GenerativeUiInput::chunk(
        generation_id=pending.generation_id,
        base_revision=pending.base_revision,
        sequence=pending.sequence,
        payload~,
      )
      async_transition_js(
        driver.lifecycle.dispatch(
          @cognition_genui.GenerativeUiEvent::Input(input),
        ),
      )
    }
    Final => {
      let input = @cognition_genui.GenerativeUiInput::finalize(
        generation_id=pending.generation_id,
        base_revision=pending.base_revision,
        sequence=pending.sequence,
      )
      async_transition_js(
        driver.lifecycle.dispatch(
          @cognition_genui.GenerativeUiEvent::Input(input),
        ),
      )
    }
    Failure(code~, message~) => {
      async_cancel_generation(
        driver,
        pending.generation_id,
        pending.base_revision,
        pending.sequence,
      )
      async_error_js(code, message)
    }
  }
}

///|
fn async_clear_current_if_same(
  driver : AsyncDriver,
  pending : AsyncPending,
) -> Unit {
  match driver.phase {
    Active(current_pending=Some(current)) if current.id == pending.id =>
      driver.phase = Active(current_pending=None)
    _ => ()
  }
}

///|
fn async_start_next_pending(
  driver : AsyncDriver,
  auto_resolve~ : Bool,
) -> @js_async.Promise[@js.Any] {
  match driver.phase {
    Closed =>
      @js_async.Promise::from_async(fn() {
        @genui_internal.api_error_js("DriverClosed", "async driver is closed")
      })
    Active(current_pending=Some(_)) =>
      @js_async.Promise::from_async(fn() {
        @genui_internal.api_error_js(
          "WaitAlreadyPending", "async driver wait already pending",
        )
      })
    Active(current_pending=None) => {
      guard driver.pending.pop() is Some(pending) else {
        return @js_async.Promise::from_async(fn() {
          @genui_internal.api_error_js(
            "QueueEmpty", "async driver queue is empty",
          )
        })
      }
      driver.phase = Active(current_pending=Some(pending))
      if auto_resolve {
        pending.status = Settled
        async_transport_resolve(pending.deferred)
      }
      @js_async.Promise::from_async(async fn() {
        defer async_clear_current_if_same(driver, pending)
        pending.promise.wait(abort_controller=pending.controller)
        async_dispatch_pending(driver, pending)
      })
    }
  }
}

///|
fn async_driver_wait_next(driver : AsyncDriver) -> @js_async.Promise[@js.Any] {
  async_start_next_pending(driver, auto_resolve=false)
}

///|
fn async_driver_resolve_current(driver : AsyncDriver) -> Unit {
  match driver.phase {
    Active(current_pending=Some(pending)) =>
      match pending.status {
        Open => {
          pending.status = Settled
          async_transport_resolve(pending.deferred)
        }
        Settled | Aborted => ()
      }
    _ => ()
  }
}

///|
fn async_driver_resolve_next(
  driver : AsyncDriver,
) -> @js_async.Promise[@js.Any] {
  async_start_next_pending(driver, auto_resolve=true)
}

///|
fn async_abort_current(driver : AsyncDriver) -> Bool {
  match driver.phase {
    Active(current_pending=Some(pending)) => {
      driver.phase = Active(current_pending=None)
      match pending.status {
        Open => {
          pending.status = Aborted
          pending.controller.abort()
          true
        }
        Settled | Aborted => false
      }
    }
    _ => false
  }
}

///|
fn async_driver_cancel(driver : AsyncDriver) -> @js.Any {
  guard driver.phase is Active(..) else {
    return @genui_internal.api_error_js(
      "DriverClosed", "async driver is closed",
    )
  }
  let input = @cognition_genui.GenerativeUiInput::cancel(
    generation_id=driver.generation_id,
    base_revision=driver.base_revision,
    sequence=driver.next_sequence,
  )
  let transition = driver.lifecycle.dispatch(
    @cognition_genui.GenerativeUiEvent::Input(input),
  )
  if async_abort_current(driver) {
    driver.abort_observed = true
  }
  async_transition_js(transition)
}

///|
fn async_driver_restart(driver : AsyncDriver, base_revision : Int32) -> @js.Any {
  guard driver.phase is Active(..) else {
    return @genui_internal.api_error_js(
      "DriverClosed", "async driver is closed",
    )
  }
  let revision = @cognition_genui.GenerativeUiRevision::GenerativeUiRevision(
    base_revision,
  )
  if async_abort_current(driver) {
    driver.abort_observed = true
  }
  let transition = driver.lifecycle.restart(revision)
  match transition {
    @cognition_genui.GenerativeUiTransition::Started(generation_id~) => {
      driver.generation_id = generation_id
      driver.generation_ids[generation_id.to_int()] = generation_id
      driver.base_revision = revision
      driver.phase = Active(current_pending=None)
      driver.next_sequence = 0
      @genui_internal.json_to_js(
        Json::object({
          "kind": Json::string("started"),
          "generationId": Json::number(generation_id.to_int().to_double()),
        }),
      )
    }
    other => async_transition_js(other)
  }
}

///|
fn async_driver_commit(driver : AsyncDriver, capabilities : Json) -> @js.Any {
  guard driver.phase is Active(..) else {
    return @genui_internal.session_error_js(
      0,
      [],
      [],
      "DriverClosed",
      "async driver is closed",
    )
  }
  let (current_revision, mounted_ids) = match driver.session.inspect() {
    Open(revision~, mounted_ids~) => (revision, mounted_ids)
    Closed => return @genui_internal.closed_session_error_js()
    Invalid(message) =>
      return @genui_internal.session_protocol_error_js(message)
  }
  let outcome = @genui_internal.commit_candidate_with_lifecycle(
    driver.session,
    driver.base_revision,
    current_revision~,
    mounted_ids~,
    driver.lifecycle,
    driver.generation_id,
    capabilities,
  )
  if outcome is Committed(..) {
    driver.commit_count += 1
  }
  outcome.raw()
}

///|
fn async_driver_stats(driver : AsyncDriver) -> @js.Any {
  guard driver.phase is Active(..) else {
    return @genui_internal.api_error_js(
      "DriverClosed", "async driver is closed",
    )
  }
  let result = @js.object()
  result.set("success", @js.any(true))
  result.set("abortObserved", @js.any(driver.abort_observed))
  result.set("commitCount", @js.any(driver.commit_count))
  result
}

///|
fn close_async_driver(driver : AsyncDriver) -> Unit {
  guard driver.phase is Active(..) else { return }
  let _ = async_abort_current(driver)
  driver.phase = Closed
  for provider in driver.providers {
    match provider.status {
      Open => {
        provider.status = Aborted
        provider.controller.abort()
      }
      _ => ()
    }
  }
  driver.providers.clear()
}

///|
fn async_provider_outcome(
  driver : AsyncDriver,
  provider : AsyncProvider,
) -> @js.Any {
  guard driver.phase is Active(..) else {
    return @genui_internal.api_error_js(
      "DriverClosed", "async driver is closed",
    )
  }
  match provider.status {
    Resolved(payload~) => {
      let input = @cognition_genui.GenerativeUiInput::chunk(
        generation_id=provider.generation_id,
        base_revision=provider.base_revision,
        sequence=provider.sequence,
        payload~,
      )
      async_transition_js(
        driver.lifecycle.dispatch(
          @cognition_genui.GenerativeUiEvent::Input(input),
        ),
      )
    }
    Rejected(..) =>
      async_unexpected_provider_js(
        "provider rejection bypassed Promise::wait catch",
      )
    Aborted => async_aborted_js()
    Open => async_unexpected_provider_js("provider outcome was not settled")
  }
}

///|
/// Create a new async provider delivery bound to an `AsyncDriver`.
fn create_async_provider(
  driver : AsyncDriver,
  generation_id : Int32,
  base_revision : Int32,
  sequence : Int32,
) -> @js.Any {
  guard driver.phase is Active(..) else {
    return @genui_internal.api_error_js(
      "DriverClosed", "async driver is closed",
    )
  }
  guard driver.generation_ids.get(generation_id) is Some(id) else {
    return @genui_internal.api_error_js(
      "GenerationUnavailable", "async generation is unavailable",
    )
  }
  let controller = @js_async.AbortController::new()
  let deferred = async_transport_deferred(controller.signal())
  let promise : @js_async.Promise[Unit] = deferred.get("promise").cast()
  let provider : AsyncProvider = {
    driver,
    generation_id: id,
    base_revision: @cognition_genui.GenerativeUiRevision::GenerativeUiRevision(
      base_revision,
    ),
    sequence,
    deferred,
    promise,
    controller,
    status: Open,
  }
  driver.providers.push(provider)
  let result = @js.object()
  result.set("success", @js.any(true))
  result.set("provider", async_provider_handle_js(provider))
  result
}

///|
fn async_provider_wait(provider : AsyncProvider) -> @js_async.Promise[@js.Any] {
  @js_async.Promise::from_async(async fn() {
    provider.promise.wait(abort_controller=provider.controller) catch {
      _ =>
        match provider.status {
          Aborted => return async_aborted_js()
          Rejected(code~, message~) => {
            if provider.driver.phase is Active(..) {
              async_cancel_generation(
                provider.driver,
                provider.generation_id,
                provider.base_revision,
                provider.sequence,
              )
            }
            return async_error_js(code, message)
          }
          _ => return async_unexpected_provider_js("provider promise rejected")
        }
    }
    async_provider_outcome(provider.driver, provider)
  })
}

///|
fn async_provider_resolve(provider : AsyncProvider, payload : String) -> Unit {
  match provider.status {
    Open => {
      provider.status = Resolved(payload~)
      async_transport_resolve(provider.deferred)
    }
    _ => ()
  }
}

///|
fn async_provider_reject(
  provider : AsyncProvider,
  code : String,
  message : String,
) -> Unit {
  match provider.status {
    Open => {
      provider.status = Rejected(code~, message~)
      async_transport_reject(provider.deferred)
    }
    _ => ()
  }
}

///|
fn async_provider_abort(provider : AsyncProvider) -> Unit {
  match provider.status {
    Open => {
      provider.status = Aborted
      provider.controller.abort()
      if provider.driver.phase is Active(..) {
        provider.driver.abort_observed = true
      }
    }
    _ => ()
  }
}
