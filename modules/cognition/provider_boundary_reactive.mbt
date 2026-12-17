///|
/// Thin `@incr` reactive adapter over the pure `ProviderRequestState` state machine.
///
/// Decoupled from `CognitionStore`: callers opt into reactive planning by
/// driving a `ProviderPlanningGraph` alongside a store, without imposing
/// duplicate state synchronization on synchronous store operations.
pub struct ProviderPlanningGraph {
  priv scope : @incr.Scope
  priv current_request : @incr.Input[ProviderRequestDescriptor?]
  priv request_states : @incr.Input[Array[ProviderRequestState]]
  priv now_ms : @incr.Input[Int32]
  priv dependency_fingerprint_watch : @incr.Watch[
    ProviderDependencyFingerprint?,
  ]
  priv status_watch : @incr.Watch[ProviderStatusDescriptor?]
  priv retry_classification_watch : @incr.Watch[ProviderRetryClassification?]
  priv next_driver_action_watch : @incr.Watch[ProviderDriverAction]
}

///|
pub fn ProviderPlanningGraph::new(
  runtime~ : @incr.Runtime = @incr.Runtime(),
) -> ProviderPlanningGraph {
  let scope = @incr.Scope::new(runtime)
  let current_request : @incr.Input[ProviderRequestDescriptor?] = scope.input(
    None,
    label="cognition_provider_current_request",
  )
  let request_states : @incr.Input[Array[ProviderRequestState]] = scope.input(
    [],
    label="cognition_provider_request_states",
  )
  let now_ms = scope.input(0, label="cognition_provider_now_ms")
  let dependency_fingerprint_cell = scope.derived(
    fn() {
      match current_request.get() {
        Some(request) => Some(request.dependency_fingerprint())
        None => None
      }
    },
    label="cognition_provider_dependency_fingerprint",
  )
  let status_cell = scope.derived(
    fn() {
      match current_request.get() {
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
  // Register mapped cell for deterministic scope disposal.
  scope.add_cell_ids([retry_classification_cell.id()])
  let next_driver_action_cell = scope.derived(
    fn() {
      provider_next_driver_action_for_states(request_states.get(), now_ms.get())
    },
    label="cognition_provider_next_driver_action",
  )
  {
    scope,
    current_request,
    request_states,
    now_ms,
    dependency_fingerprint_watch: scope.add_watch(
      dependency_fingerprint_cell.watch(),
    ),
    status_watch: scope.add_watch(status_cell.watch()),
    retry_classification_watch: scope.add_watch(
      retry_classification_cell.watch(),
    ),
    next_driver_action_watch: scope.add_watch(next_driver_action_cell.watch()),
  }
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
  self.current_request.set(Some(request))
  self.request_states.set(
    provider_request_states_ensure(self.request_states.peek(), request),
  )
  match store.get_provider_result(request.id()) {
    Some(result) => self.record_completion(request, result)
    None =>
      // If the store reopened a retryable request as pending, reset only when
      // the graph still holds a completed state (preserve InFlight start ack).
      match provider_state_for_request(self.request_states.peek(), request) {
        Some({ phase: Completed(..), .. }) =>
          self.request_states.set(
            provider_request_states_upsert(
              self.request_states.peek(),
              ProviderRequestState::pending(request),
            ),
          )
        _ => ()
      }
  }
  request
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
fn ProviderPlanningGraph::record_cancellation(
  self : ProviderPlanningGraph,
  request : ProviderRequestDescriptor,
) -> Unit {
  self.request_states.set(
    provider_request_states_record_cancellation(
      self.request_states.peek(),
      request,
      self.now_ms.peek(),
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
      self.now_ms.peek(),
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
      self.now_ms.peek(),
    ),
  )
}

///|
pub fn ProviderPlanningGraph::set_time_ms(
  self : ProviderPlanningGraph,
  now_ms : Int32,
) -> Unit {
  self.now_ms.set(now_ms)
}

///|
pub fn ProviderPlanningGraph::next_driver_action_at(
  self : ProviderPlanningGraph,
  now_ms : Int32,
) -> ProviderDriverAction {
  self.now_ms.set(now_ms)
  self.next_driver_action()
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
