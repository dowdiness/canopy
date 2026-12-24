///|
/// One-shot run-to-quiescence runner that drives a pure `Workspace` over
/// `StorageDriver` and `TransportDriver` without relying on autosave timers.
pub struct Runner {
  priv mut workspace : @core.Workspace
  priv storage : &@core.StorageDriver
  priv transport : &@core.TransportDriver
  priv ids : @core.IdGen
  priv max_steps : Int32
}

///|
priv struct DrainResult {
  steps : Int32
  halted : HaltReason?
}

///|
/// Open persistent storage, resolve the active account, run discovery/fetch and
/// pending WAL deliveries, flush any remaining dirty documents, and drain all
/// follow-up I/O effects to quiescence.
pub async fn Runner::open(
  storage~ : &@core.StorageDriver,
  transport~ : &@core.TransportDriver,
  ids~ : @core.IdGen,
  max_steps~ : Int32 = 1024,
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
  }
  let events : Array[@core.Event] = []
  let queue : @deque.Deque[@core.IoEffect] = @deque.Deque([])
  runner.enqueue(
    runner.workspace.apply_response(Opened(Ok(docs)), ids~),
    queue,
    events,
  )
  queue.push_back(ResolveAccount)
  let first = runner.drain(queue, events, initial_steps=0)
  let final_drain = match first.halted {
    Some(_) => first
    None => {
      runner.enqueue(runner.workspace.flush_all(ids~), queue, events)
      if queue.is_empty() {
        first
      } else {
        runner.drain(queue, events, initial_steps=first.steps)
      }
    }
  }
  Ok((runner, runner.build_report(final_drain, events)))
}

///|
/// Return the latest workspace snapshot held by the runner.
pub fn Runner::workspace(self : Runner) -> @core.Workspace {
  self.workspace
}

///|
/// Apply a pure `Workspace` transition and drain all resulting I/O effects to
/// quiescence. `ScheduleAutosave` effects are fired immediately as
/// `AutosaveElapsed` without waiting on a timer.
pub async fn Runner::apply(
  self : Runner,
  transition : (@core.Workspace, @core.IdGen) -> @core.Transition,
) -> RunReport noraise {
  let events : Array[@core.Event] = []
  let queue : @deque.Deque[@core.IoEffect] = @deque.Deque([])
  self.enqueue(transition(self.workspace, self.ids), queue, events)
  let result = self.drain(queue, events, initial_steps=0)
  self.build_report(result, events)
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
  result : DrainResult,
  events : Array[@core.Event],
) -> RunReport {
  let attention = collect_attention(self.workspace)
  let outcome = classify_outcome(self.workspace, result.halted, attention)
  { outcome, attention, events, steps: result.steps, }
}

///|
/// Drain queued `IoEffect`s in FIFO order until quiescence, `AccountChanged`
/// (after flushing local storage effects), or `max_steps`.
async fn Runner::drain(
  self : Runner,
  queue : @deque.Deque[@core.IoEffect],
  events : Array[@core.Event],
  initial_steps~ : Int32,
) -> DrainResult noraise {
  for steps = initial_steps, halted = (None : HaltReason?) {
    guard queue.pop_front() is Some(eff) else { break { steps, halted, } }
    if eff is ScheduleAutosave(id, seq) {
      self.enqueue(
        self.workspace.apply_response(AutosaveElapsed(id, seq), ids=self.ids),
        queue,
        events,
      )
      continue steps, halted
    }
    if halted is Some(_) &&
      eff
      is (ResolveAccount
      | SignOut
      | Discover(_)
      | FetchRemote(_, _, _)
      | Deliver(_, _, _)) {
      continue steps, halted
    }
    guard steps < self.max_steps else {
      break { steps, halted: Some(StepLimitExceeded), }
    }
    let (response, next_halted) : (@core.Response, HaltReason?) = match eff {
      SaveDoc(req_id, doc) => {
        let ok = self.storage.save_doc(doc)
        (DocSaved(req_id, doc.id, ok), halted)
      }
      CommitFork(req_id, recovery, adopted) => {
        let ok = self.storage.commit_fork(recovery, adopted)
        (ForkCommitted(req_id, adopted.id, recovery.id, ok), halted)
      }
      DeleteDoc(req_id, id, account) => {
        let ok = self.storage.delete_doc(id, account)
        (DocDeleted(req_id, id, ok), halted)
      }
      ResolveAccount =>
        (AccountResolved(self.transport.resolve_account()), halted)
      SignOut => (LogoutCompleted(self.transport.sign_out()), halted)
      Discover(account) => {
        let res = self.transport.discover(account)
        let h = if res is AccountChanged {
          Some(HaltReason::AccountChanged(account))
        } else {
          halted
        }
        (DiscoveryCompleted(account, res), h)
      }
      FetchRemote(account, id, open_gen) => {
        let res = self.transport.fetch(account, id)
        let h = if res is AccountChanged {
          Some(HaltReason::AccountChanged(account))
        } else {
          halted
        }
        (RemoteFetched(account, id, res, open_gen), h)
      }
      Deliver(account, id, op) => {
        let res = self.transport.deliver(account, id, op)
        let h = if res is AccountChanged {
          Some(HaltReason::AccountChanged(account))
        } else {
          halted
        }
        (DeliveryCompleted(account, id, op.id, res), h)
      }
      ScheduleAutosave(id, seq) => (AutosaveElapsed(id, seq), halted)
    }
    self.enqueue(
      self.workspace.apply_response(response, ids=self.ids),
      queue,
      events,
    )
    continue steps + 1, next_halted
  }
}
