///|
/// One-shot run-to-quiescence runner that drives a pure `Workspace` over
/// `StorageDriver` and `TransportDriver` without relying on autosave timers.
pub struct Runner {
  priv mut workspace : @core.Workspace
  priv storage : &@core.StorageDriver
  priv transport : &@core.TransportDriver
  priv ids : @core.IdGen
  priv max_steps : Int32
  priv mut halted : HaltReason?
}

///|
/// Open persistent storage, resolve the active account, run discovery/fetch and
/// pending WAL deliveries, flush any remaining dirty documents, and drain all
/// follow-up I/O effects to quiescence.
///
/// `max_steps` bounds executed storage/transport I/O effects per invocation
/// (default `4096`, enough for ~2,000 remote updates while guaranteeing
/// termination on misbehaving servers).
pub async fn Runner::open(
  storage~ : &@core.StorageDriver,
  transport~ : &@core.TransportDriver,
  ids~ : @core.IdGen,
  max_steps~ : Int32 = 4096,
) -> Result[(Runner, RunReport), @core.OpenFailure] noraise {
  let docs = match storage.open() {
    Err(failure) => return Err(failure)
    Ok(docs) => docs
  }
  let runner : Runner = {
    workspace: @core.Workspace::empty(),
    storage,
    transport,
    ids,
    max_steps,
    halted: None,
  }
  let events : Array[@core.Event] = []
  let queue : @deque.Deque[@core.IoEffect] = @deque.Deque([])
  runner.enqueue(
    runner.workspace.apply_response(Opened(Ok(docs)), ids~),
    queue,
    events,
  )
  queue.push_back(ResolveAccount)
  let steps_after_sync = runner.drain(queue, events, initial_steps=0)
  let total_steps = match runner.halted {
    Some(_) => steps_after_sync
    None => {
      runner.enqueue(runner.workspace.flush_all(ids~), queue, events)
      if queue.is_empty() {
        steps_after_sync
      } else {
        runner.drain(queue, events, initial_steps=steps_after_sync)
      }
    }
  }
  Ok((runner, runner.build_report(total_steps, events)))
}

///|
/// Return the latest workspace snapshot held by the runner.
pub fn Runner::workspace(self : Runner) -> @core.Workspace {
  self.workspace
}

///|
/// Apply a pure `Workspace` transition and drain all resulting I/O effects to
/// quiescence.
///
/// - `ScheduleAutosave` effects are fired immediately as `AutosaveElapsed`
///   without waiting on a debounce timer.
/// - Once the runner has halted due to `AccountChanged` or `StepLimitExceeded`,
///   the halt reason is retained on `Runner`: subsequent `apply` calls continue
///   to flush local storage effects but suppress transport effects and keep
///   reporting that halt outcome.
/// - When `open_remote` targets a document that is `Missing` or `Deleted` on
///   the server, `Workspace` removes it from the remote catalog and settles
///   without emitting a `RemoteOpened` event.
pub async fn Runner::apply(
  self : Runner,
  transition : (@core.Workspace, @core.IdGen) -> @core.Transition,
) -> RunReport noraise {
  let events : Array[@core.Event] = []
  let queue : @deque.Deque[@core.IoEffect] = @deque.Deque([])
  self.enqueue(transition(self.workspace, self.ids), queue, events)
  let steps = self.drain(queue, events, initial_steps=0)
  self.build_report(steps, events)
}

///|
fn Runner::enqueue(
  self : Runner,
  tr : @core.Transition,
  queue : @deque.Deque[@core.IoEffect],
  events : Array[@core.Event],
) -> Unit {
  self.workspace = tr.workspace
  events.append(tr.events)
  for eff in tr.io {
    queue.push_back(eff)
  }
}

///|
fn Runner::build_report(
  self : Runner,
  steps : Int32,
  events : Array[@core.Event],
) -> RunReport {
  let attention = collect_attention(self.workspace, events)
  let outcome = classify_outcome(self.workspace, self.halted, attention)
  { outcome, attention, events, steps, }
}

///|
/// Drain queued `IoEffect`s in FIFO order until quiescence, `AccountChanged`
/// (after flushing local storage effects), or `max_steps`.
async fn Runner::drain(
  self : Runner,
  queue : @deque.Deque[@core.IoEffect],
  events : Array[@core.Event],
  initial_steps~ : Int32,
) -> Int32 noraise {
  for steps = initial_steps {
    guard queue.pop_front() is Some(eff) else { break steps }
    let response : @core.Response = match eff {
      ScheduleAutosave(id, seq) => {
        self.enqueue(
          self.workspace.apply_response(AutosaveElapsed(id, seq), ids=self.ids),
          queue,
          events,
        )
        continue steps
      }
      ResolveAccount
      | SignOut
      | Discover(_)
      | FetchRemote(_, _, _)
      | Deliver(_, _, _) if self.halted is Some(_) => continue steps
      _ if steps >= self.max_steps => {
        if self.halted is None {
          self.halted = Some(StepLimitExceeded)
        }
        break steps
      }
      SaveDoc(req_id, doc) =>
        DocSaved(req_id, doc.id, self.storage.save_doc(doc))
      CommitFork(req_id, recovery, adopted) =>
        ForkCommitted(
          req_id,
          adopted.id,
          recovery.id,
          self.storage.commit_fork(recovery, adopted),
        )
      DeleteDoc(req_id, id, account) =>
        DocDeleted(req_id, id, self.storage.delete_doc(id, account))
      ResolveAccount => AccountResolved(self.transport.resolve_account())
      SignOut => LogoutCompleted(self.transport.sign_out())
      Discover(account) => {
        let res = self.transport.discover(account)
        if res is AccountChanged {
          self.halted = Some(HaltReason::AccountChanged(account))
        }
        DiscoveryCompleted(account, res)
      }
      FetchRemote(account, id, open_gen) => {
        let res = self.transport.fetch(account, id)
        if res is AccountChanged {
          self.halted = Some(HaltReason::AccountChanged(account))
        }
        RemoteFetched(account, id, res, open_gen)
      }
      Deliver(account, id, op) => {
        let res = self.transport.deliver(account, id, op)
        if res is AccountChanged {
          self.halted = Some(HaltReason::AccountChanged(account))
        }
        DeliveryCompleted(account, id, op.id, res)
      }
    }
    self.enqueue(
      self.workspace.apply_response(response, ids=self.ids),
      queue,
      events,
    )
    continue steps + 1
  }
}
