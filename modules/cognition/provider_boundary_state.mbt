///|
/// Pure lifecycle phase of one planned provider request.
///
/// Illegal combinations (e.g. simultaneously in-flight and completed, or
/// acknowledging a cancellation that never occurred) are unrepresentable.
#derive(Eq)
priv enum ProviderRequestPhase {
  Pending
  InFlight(started_at_ms~ : Int32)
  Cancelled(cancelled_at_ms~ : Int32, driver_acknowledged~ : Bool)
  Completed(completion~ : ProviderResultDescriptor, completed_at_ms~ : Int32)
}

///|
/// Pure state machine entry for one planned provider request (no `@incr` dependency).
#derive(Eq)
priv struct ProviderRequestState {
  request : ProviderRequestDescriptor
  phase : ProviderRequestPhase
}

///|
fn ProviderRequestState::pending(
  request : ProviderRequestDescriptor,
) -> ProviderRequestState {
  { request, phase: Pending, }
}

///|
fn ProviderRequestState::acknowledge_start(
  self : ProviderRequestState,
  started_at_ms : Int32,
) -> ProviderRequestState {
  match self.phase {
    Pending => { request: self.request, phase: InFlight(started_at_ms~), }
    Completed(completion~, ..) =>
      match completion.status() {
        ProviderRequestStatus::Failed(error) =>
          match error.retry_classification() {
            ProviderRetryClassification::RetryableLater(_) =>
              { request: self.request, phase: InFlight(started_at_ms~), }
            _ => self
          }
        _ => self
      }
    InFlight(..) | Cancelled(..) => self
  }
}

///|
fn ProviderRequestState::record_cancellation(
  self : ProviderRequestState,
  cancelled_at_ms : Int32,
) -> ProviderRequestState {
  match self.phase {
    Pending | InFlight(..) =>
      {
        request: self.request,
        phase: Cancelled(cancelled_at_ms~, driver_acknowledged=false),
      }
    Completed(completed_at_ms~, ..) =>
      if cancelled_at_ms <= completed_at_ms {
        {
          request: self.request,
          phase: Cancelled(cancelled_at_ms~, driver_acknowledged=false),
        }
      } else {
        self
      }
    Cancelled(..) => self
  }
}

///|
fn ProviderRequestState::acknowledge_cancellation(
  self : ProviderRequestState,
) -> ProviderRequestState {
  match self.phase {
    Cancelled(cancelled_at_ms~, driver_acknowledged=false) =>
      {
        request: self.request,
        phase: Cancelled(cancelled_at_ms~, driver_acknowledged=true),
      }
    _ => self
  }
}

///|
fn ProviderRequestState::record_completion(
  self : ProviderRequestState,
  completion : ProviderResultDescriptor,
  completed_at_ms : Int32,
) -> ProviderRequestState {
  match self.phase {
    Pending | InFlight(..) | Completed(..) =>
      {
        request: self.request,
        phase: Completed(completion~, completed_at_ms~),
      }
    Cancelled(cancelled_at_ms~, ..) =>
      if completed_at_ms < cancelled_at_ms {
        {
          request: self.request,
          phase: Completed(completion~, completed_at_ms~),
        }
      } else {
        self
      }
  }
}

///|
fn ProviderRequestState::status(
  self : ProviderRequestState,
) -> ProviderRequestStatus {
  match self.phase {
    Pending | InFlight(..) => ProviderRequestStatus::Pending
    Cancelled(..) => ProviderRequestStatus::Failed(ProviderError::Cancelled)
    Completed(completion~, ..) => completion.status()
  }
}

///|
fn ProviderRequestState::driver_action(
  self : ProviderRequestState,
  now_ms : Int32,
) -> ProviderDriverAction {
  match self.phase {
    Pending => ProviderDriverAction::StartProviderRequest(self.request)
    InFlight(..) => ProviderDriverAction::NoDriverAction
    Cancelled(driver_acknowledged~, ..) =>
      if !driver_acknowledged {
        ProviderDriverAction::CancelProviderRequest(self.request.id())
      } else {
        ProviderDriverAction::NoDriverAction
      }
    Completed(completion~, completed_at_ms~) =>
      match completion.status() {
        ProviderRequestStatus::Failed(error) =>
          provider_retry_driver_action(
            self.request,
            error,
            completed_at_ms,
            now_ms,
          )
        _ => ProviderDriverAction::NoDriverAction
      }
  }
}

///|
/// Deterministic next action for a provider driver to interpret outside `@incr`.
#derive(Debug, Eq)
pub(all) enum ProviderDriverAction {
  NoDriverAction
  StartProviderRequest(ProviderRequestDescriptor)
  CancelProviderRequest(ProviderRequestId)
  WaitProviderRetry(ProviderRequestId, Int32)
  RetryProviderRequest(ProviderRequestDescriptor)
}

///|
fn provider_request_states_ensure(
  states : Array[ProviderRequestState],
  request : ProviderRequestDescriptor,
) -> Array[ProviderRequestState] {
  if provider_state_for_request(states, request) is Some(_) {
    states.copy()
  } else {
    let next = states.copy()
    next.push(ProviderRequestState::pending(request))
    next
  }
}

///|
fn provider_request_states_upsert(
  states : Array[ProviderRequestState],
  state : ProviderRequestState,
) -> Array[ProviderRequestState] {
  let next : Array[ProviderRequestState] = []
  let mut replaced = false
  for existing in states {
    if existing.request.id() == state.request.id() {
      next.push(state)
      replaced = true
    } else {
      next.push(existing)
    }
  }
  if !replaced {
    next.push(state)
  }
  next
}

///|
fn provider_request_states_record_cancellation(
  states : Array[ProviderRequestState],
  request : ProviderRequestDescriptor,
  cancelled_at_ms : Int32,
) -> Array[ProviderRequestState] {
  match provider_state_for_request(states, request) {
    Some(state) =>
      provider_request_states_upsert(
        states,
        state.record_cancellation(cancelled_at_ms),
      )
    None => states.copy()
  }
}

///|
fn provider_request_states_record_completion(
  states : Array[ProviderRequestState],
  request : ProviderRequestDescriptor,
  completion : ProviderResultDescriptor,
  completed_at_ms : Int32,
) -> Array[ProviderRequestState] {
  match provider_state_for_request(states, request) {
    Some(state) =>
      provider_request_states_upsert(
        states,
        state.record_completion(completion, completed_at_ms),
      )
    None => states.copy()
  }
}

///|
fn provider_request_states_acknowledge_cancellation(
  states : Array[ProviderRequestState],
  request_id : ProviderRequestId,
) -> Array[ProviderRequestState] {
  let next : Array[ProviderRequestState] = []
  for state in states {
    if state.request.id() == request_id {
      next.push(state.acknowledge_cancellation())
    } else {
      next.push(state)
    }
  }
  next
}

///|
fn provider_request_states_acknowledge_start(
  states : Array[ProviderRequestState],
  request_id : ProviderRequestId,
  started_at_ms : Int32,
) -> Array[ProviderRequestState] {
  let next : Array[ProviderRequestState] = []
  for state in states {
    if state.request.id() == request_id {
      next.push(state.acknowledge_start(started_at_ms))
    } else {
      next.push(state)
    }
  }
  next
}

///|
fn provider_state_for_request(
  states : Array[ProviderRequestState],
  request : ProviderRequestDescriptor,
) -> ProviderRequestState? {
  for state in states {
    if state.request.id() == request.id() {
      return Some(state)
    }
  }
  None
}

///|
fn provider_next_driver_action_for_states(
  states : Array[ProviderRequestState],
  now_ms : Int32,
) -> ProviderDriverAction {
  let mut cancellation_action : ProviderDriverAction? = None
  let mut pending_start_action : ProviderDriverAction? = None
  let mut retry_action : ProviderDriverAction? = None
  let mut delayed_action : ProviderDriverAction? = None
  for state in states {
    let action = state.driver_action(now_ms)
    match action {
      ProviderDriverAction::CancelProviderRequest(request_id) =>
        if cancellation_action is None {
          cancellation_action = Some(
            ProviderDriverAction::CancelProviderRequest(request_id),
          )
        }
      _ =>
        if !provider_request_is_superseded_by_later_target(
            states,
            state.request,
          ) {
          match action {
            ProviderDriverAction::NoDriverAction => ()
            ProviderDriverAction::WaitProviderRetry(request_id, ready_at_ms) =>
              match delayed_action {
                Some(
                  ProviderDriverAction::WaitProviderRetry(
                    _,
                    current_ready_at_ms,
                  ),
                ) =>
                  if current_ready_at_ms > ready_at_ms {
                    delayed_action = Some(
                      ProviderDriverAction::WaitProviderRetry(
                        request_id, ready_at_ms,
                      ),
                    )
                  }
                _ =>
                  delayed_action = Some(
                    ProviderDriverAction::WaitProviderRetry(
                      request_id, ready_at_ms,
                    ),
                  )
              }
            ProviderDriverAction::CancelProviderRequest(_) => ()
            ProviderDriverAction::StartProviderRequest(request) =>
              if pending_start_action is None {
                pending_start_action = Some(
                  ProviderDriverAction::StartProviderRequest(request),
                )
              }
            ProviderDriverAction::RetryProviderRequest(request) =>
              if retry_action is None {
                retry_action = Some(
                  ProviderDriverAction::RetryProviderRequest(request),
                )
              }
          }
        }
    }
  }
  match cancellation_action {
    Some(action) => action
    None =>
      match pending_start_action {
        Some(action) => action
        None =>
          match retry_action {
            Some(action) => action
            None =>
              delayed_action.unwrap_or(ProviderDriverAction::NoDriverAction)
          }
      }
  }
}

///|
fn provider_request_is_superseded_by_later_target(
  states : Array[ProviderRequestState],
  request : ProviderRequestDescriptor,
) -> Bool {
  let mut seen_request = false
  for state in states {
    if state.request.id() == request.id() {
      seen_request = true
    } else if seen_request && state.request.target() == request.target() {
      return true
    }
  }
  false
}

///|
fn provider_retry_driver_action(
  request : ProviderRequestDescriptor,
  error : ProviderError,
  completed_at_ms : Int32,
  now_ms : Int32,
) -> ProviderDriverAction {
  match error.retry_classification() {
    ProviderRetryClassification::RetryableLater(retry_after_ms~) => {
      let ready_at_ms = completed_at_ms + retry_after_ms.unwrap_or(0)
      if now_ms >= ready_at_ms {
        ProviderDriverAction::RetryProviderRequest(request)
      } else {
        ProviderDriverAction::WaitProviderRetry(request.id(), ready_at_ms)
      }
    }
    _ => ProviderDriverAction::NoDriverAction
  }
}
