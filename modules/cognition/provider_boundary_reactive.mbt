///|
/// Request intent fed into the reactive provider-planning adapter.
#derive(Eq)
priv struct ProviderPlanningIntent {
  target : CognitionKey
  options : ProviderOptionProvenance
  snapshot : ProviderPlanningSnapshot
}

///|
/// Graph snapshot observed while planning one provider request.
#derive(Eq)
priv struct ProviderPlanningSnapshot {
  context : Array[ContextItem]
  source_revisions : Array[ProviderSourceSnapshot]
  dependencies : Array[CognitionKey]
}

///|
/// Thin `@incr` reactive adapter over the pure `ProviderRequestState` state machine.
///
/// Decoupled from `CognitionStore`: callers opt into reactive planning by
/// driving a `ProviderPlanningGraph` alongside a store, without imposing
/// duplicate state synchronization on synchronous store operations.
pub struct ProviderPlanningGraph {
  priv runtime : @incr.Runtime
  priv scope : @incr.Scope
  priv intent : @incr.Input[ProviderPlanningIntent?]
  priv request_states : @incr.Input[Array[ProviderRequestState]]
  priv fake_time_ms : @incr.Input[Int32]
  priv dependency_fingerprint_cell_id : @incr.CellId
  priv request_cell_id : @incr.CellId
  priv status_cell_id : @incr.CellId
  priv retry_classification_cell_id : @incr.CellId
  priv next_driver_action_cell_id : @incr.CellId
  priv dependency_fingerprint_watch : @incr.Watch[
    ProviderDependencyFingerprint?,
  ]
  priv request_watch : @incr.Watch[ProviderRequestDescriptor?]
  priv status_watch : @incr.Watch[ProviderStatusDescriptor?]
  priv retry_classification_watch : @incr.Watch[ProviderRetryClassification?]
  priv next_driver_action_watch : @incr.Watch[ProviderDriverAction]
}

///|
pub fn ProviderPlanningGraph::new(
  runtime~ : @incr.Runtime = @incr.Runtime(),
) -> ProviderPlanningGraph {
  let scope = @incr.Scope::new(runtime)
  let intent : @incr.Input[ProviderPlanningIntent?] = scope.input(
    None,
    label="cognition_provider_request_intent",
  )
  let request_states : @incr.Input[Array[ProviderRequestState]] = scope.input(
    [],
    label="cognition_provider_request_states",
  )
  let fake_time_ms = scope.input(0, label="cognition_provider_fake_time_ms")
  let dependency_fingerprint_cell = scope.derived(
    fn() {
      match intent.get() {
        Some(intent) =>
          Some(
            provider_dependency_fingerprint_for_snapshots(
              intent.snapshot.dependencies,
              intent.snapshot.source_revisions,
            ),
          )
        None => None
      }
    },
    label="cognition_provider_dependency_fingerprint",
  )
  let request_cell = scope.derived(
    fn() {
      match (intent.get(), dependency_fingerprint_cell.get_or_abort()) {
        (Some(intent), Some(dependency_fingerprint)) =>
          Some(
            ProviderRequestDescriptor::new(
              id=provider_request_id_for(
                intent.target,
                intent.options,
                dependency_fingerprint,
              ),
              target=intent.target,
              options=intent.options,
              context=intent.snapshot.context,
              source_revisions=intent.snapshot.source_revisions,
              dependencies=intent.snapshot.dependencies,
              dependency_fingerprint~,
            ),
          )
        _ => None
      }
    },
    label="cognition_provider_request_descriptor",
  )
  let status_cell = request_cell.map(
    request => {
      match request {
        Some(request) => {
          let state = provider_state_for_request(request_states.get(), request).unwrap_or(
            ProviderRequestState::pending(request),
          )
          Some(
            ProviderStatusDescriptor::new(
              request_id=request.id(),
              target=request.target(),
              status=state.status(),
            ),
          )
        }
        None => None
      }
    },
    label="cognition_provider_status",
  )
  let retry_classification_cell = status_cell.map(
    status => {
      match status {
        Some(status) =>
          match status.status() {
            ProviderRequestStatus::Failed(error) =>
              Some(error.retry_classification())
            _ => None
          }
        None => None
      }
    },
    label="cognition_provider_retry_classification",
  )
  // Register mapped cells for deterministic scope disposal.
  scope.add_cell_ids([status_cell.id(), retry_classification_cell.id()])
  let next_driver_action_cell = scope.derived(
    fn() {
      provider_next_driver_action_for_states(
        request_states.get(),
        fake_time_ms.get(),
      )
    },
    label="cognition_provider_next_driver_action",
  )
  let graph = {
    runtime,
    scope,
    intent,
    request_states,
    fake_time_ms,
    dependency_fingerprint_cell_id: dependency_fingerprint_cell.id(),
    request_cell_id: request_cell.id(),
    status_cell_id: status_cell.id(),
    retry_classification_cell_id: retry_classification_cell.id(),
    next_driver_action_cell_id: next_driver_action_cell.id(),
    dependency_fingerprint_watch: scope.add_watch(
      dependency_fingerprint_cell.watch(),
    ),
    request_watch: scope.add_watch(request_cell.watch()),
    status_watch: scope.add_watch(status_cell.watch()),
    retry_classification_watch: scope.add_watch(
      retry_classification_cell.watch(),
    ),
    next_driver_action_watch: scope.add_watch(next_driver_action_cell.watch()),
  }
  let _ = graph.watched_cells_are_rooted()
  graph
}

///|
/// Plan a request against `store` and mirror its current store status into the
/// reactive planning graph.
pub fn ProviderPlanningGraph::plan_from_store(
  self : ProviderPlanningGraph,
  store : CognitionStore,
  target~ : CognitionKey,
  options~ : ProviderOptionProvenance,
) -> ProviderRequestDescriptor {
  let request = store.plan_provider_request(target~, options~)
  let planned = self.plan_request(
    target=request.target(),
    options=request.options(),
    context=request.context(),
    source_revisions=request.source_revisions(),
    dependencies=request.dependencies(),
  )
  match store.get_provider_result(planned.id()) {
    Some(result) => self.record_completion(planned, result)
    None =>
      // If the store reopened a retryable request as pending, reset only when
      // the graph still holds a completed state (preserve InFlight start ack).
      match provider_state_for_request(self.request_states.peek(), planned) {
        Some({ phase: Completed(..), .. }) => self.clear_events()
        _ => ()
      }
  }
  planned
}

///|
/// Cancel a request in `store` and record the cancellation in this planning graph.
pub fn ProviderPlanningGraph::cancel_in_store(
  self : ProviderPlanningGraph,
  store : CognitionStore,
  request_id : ProviderRequestId,
) -> ProviderStatusDescriptor? {
  let status = store.cancel_provider_request(request_id)
  match (status, store.get_provider_request(request_id)) {
    (Some(desc), Some(request)) =>
      if desc.status() ==
        ProviderRequestStatus::Failed(ProviderError::Cancelled) {
        self.record_cancellation(request)
      }
    _ => ()
  }
  status
}

///|
/// Complete a request in `store` and record the accepted/rejected result in this
/// planning graph.
pub fn ProviderPlanningGraph::complete_in_store(
  self : ProviderPlanningGraph,
  store : CognitionStore,
  completion : ProviderResultDescriptor,
) -> ProviderStatusDescriptor {
  let status = store.complete_provider_request(completion)
  match
    (
      store.get_provider_request(completion.request_id()),
      store.get_provider_result(completion.request_id()),
    ) {
    (Some(request), Some(stored_result)) =>
      self.record_completion(request, stored_result)
    _ => ()
  }
  status
}

///|
fn ProviderPlanningGraph::plan_request(
  self : ProviderPlanningGraph,
  target~ : CognitionKey,
  options~ : ProviderOptionProvenance,
  context~ : Array[ContextItem],
  source_revisions~ : Array[ProviderSourceSnapshot],
  dependencies~ : Array[CognitionKey],
) -> ProviderRequestDescriptor {
  self.intent.set(
    Some({
      target,
      options,
      snapshot: {
        context: context.copy(),
        source_revisions: source_revisions.copy(),
        dependencies: dependencies.copy(),
      },
    }),
  )
  let request = self.current_request_or_abort()
  self.request_states.set(
    provider_request_states_ensure(self.request_states.peek(), request),
  )
  request
}

///|
fn ProviderPlanningGraph::clear_events(self : ProviderPlanningGraph) -> Unit {
  match self.current_request() {
    Some(request) =>
      self.request_states.set(
        provider_request_states_upsert(
          self.request_states.peek(),
          ProviderRequestState::pending(request),
        ),
      )
    None => ()
  }
}

///|
fn ProviderPlanningGraph::record_cancellation(
  self : ProviderPlanningGraph,
  request : ProviderRequestDescriptor,
) -> Unit {
  self.request_states.set(
    provider_request_states_record_cancellation(
      self.request_states.peek(),
      request,
      self.fake_time_ms.peek(),
    ),
  )
}

///|
pub fn ProviderPlanningGraph::acknowledge_cancellation(
  self : ProviderPlanningGraph,
  request_id : ProviderRequestId,
) -> Unit {
  self.request_states.set(
    provider_request_states_acknowledge_cancellation(
      self.request_states.peek(),
      request_id,
    ),
  )
}

///|
pub fn ProviderPlanningGraph::acknowledge_start(
  self : ProviderPlanningGraph,
  request_id : ProviderRequestId,
) -> Unit {
  self.request_states.set(
    provider_request_states_acknowledge_start(
      self.request_states.peek(),
      request_id,
      self.fake_time_ms.peek(),
    ),
  )
}

///|
fn ProviderPlanningGraph::record_completion(
  self : ProviderPlanningGraph,
  request : ProviderRequestDescriptor,
  completion : ProviderResultDescriptor,
) -> Unit {
  self.request_states.set(
    provider_request_states_record_completion(
      self.request_states.peek(),
      request,
      completion,
      self.fake_time_ms.peek(),
    ),
  )
}

///|
pub fn ProviderPlanningGraph::set_fake_time_ms(
  self : ProviderPlanningGraph,
  now_ms : Int32,
) -> Unit {
  self.fake_time_ms.set(now_ms)
}

///|
pub fn ProviderPlanningGraph::next_driver_action_at(
  self : ProviderPlanningGraph,
  now_ms : Int32,
) -> ProviderDriverAction {
  self.fake_time_ms.set(now_ms)
  self.next_driver_action()
}

///|
fn ProviderPlanningGraph::current_request(
  self : ProviderPlanningGraph,
) -> ProviderRequestDescriptor? {
  self.ensure_scope_live()
  self.request_watch.read_or_abort()
}

///|
fn ProviderPlanningGraph::current_request_or_abort(
  self : ProviderPlanningGraph,
) -> ProviderRequestDescriptor {
  match self.current_request() {
    Some(request) => request
    None => abort("provider planning graph produced no request")
  }
}

///|
pub fn ProviderPlanningGraph::dependency_fingerprint(
  self : ProviderPlanningGraph,
) -> ProviderDependencyFingerprint? {
  self.ensure_scope_live()
  self.dependency_fingerprint_watch.read_or_abort()
}

///|
pub fn ProviderPlanningGraph::status(
  self : ProviderPlanningGraph,
) -> ProviderStatusDescriptor? {
  self.ensure_scope_live()
  self.status_watch.read_or_abort()
}

///|
pub fn ProviderPlanningGraph::retry_classification(
  self : ProviderPlanningGraph,
) -> ProviderRetryClassification? {
  self.ensure_scope_live()
  self.retry_classification_watch.read_or_abort()
}

///|
pub fn ProviderPlanningGraph::next_driver_action(
  self : ProviderPlanningGraph,
) -> ProviderDriverAction {
  self.ensure_scope_live()
  self.next_driver_action_watch.read_or_abort()
}

///|
fn ProviderPlanningGraph::watched_cells_are_rooted(
  self : ProviderPlanningGraph,
) -> Bool {
  self.runtime.gc_root_count(self.dependency_fingerprint_cell_id) > 0 &&
  self.runtime.gc_root_count(self.request_cell_id) > 0 &&
  self.runtime.gc_root_count(self.status_cell_id) > 0 &&
  self.runtime.gc_root_count(self.retry_classification_cell_id) > 0 &&
  self.runtime.gc_root_count(self.next_driver_action_cell_id) > 0
}

///|
fn ProviderPlanningGraph::ensure_scope_live(
  self : ProviderPlanningGraph,
) -> Unit {
  guard !self.scope.is_disposed() else {
    abort("provider planning graph scope is disposed")
  }
}

///|
pub impl Default for ProviderPlanningGraph with fn default() {
  ProviderPlanningGraph::new()
}

///|
/// Dispose the underlying `@incr.Scope` and unroot all watched cells.
pub fn ProviderPlanningGraph::dispose(self : ProviderPlanningGraph) -> Unit {
  self.scope.dispose()
}
