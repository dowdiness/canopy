// One browser and a made-up server, with typing, undo, deletion, moves by
// others, local writes that fail, refused changes, lost answers, answers out of
// order and restarts in random order.

///|
priv struct Simulation {
  random : (Int32) -> Int32
  ids : IdGen
  id : DocumentId
  account : AccountId
  mut workspace : Workspace
  disk : Map[String, String]
  /// Local writes finish in order.
  writes : Array[IoEffect]
  /// Requests reach the server, and answers the browser, in any order.
  requests : Array[IoEffect]
  answers : Array[Response]
  timers : Array[(DocumentId, Int32)]
  /// Revision and text now, `None` once deleted.
  mut cloud : (Double, String?)?
  cloud_texts : Array[String]
  receipts : Map[OperationId, SavedRevision]
  events : Array[Event]
  /// What the person has on the screen last, `None` once they deleted it.
  mut wanted : String?
  log : Array[String]
}

///|
fn Simulation::start(seed : Int32) -> Simulation raise {
  let state = Ref(seed.reinterpret_as_uint() * 2654435761 + 1)
  let id = test_id("1")
  let account = test_account("user-1")
  let time = test_time(100.0)
  let doc = Doc::stored_replica(
    id,
    account,
    "v1",
    time,
    baseline=Present(test_rev(1.0), "v1", time),
  )
  let simulation : Simulation = {
    random: bound => {
      state.val = state.val * 1664525 + 1013904223
      ((state.val >> 8) % bound.reinterpret_as_uint()).reinterpret_as_int()
    },
    ids: test_ids(),
    id,
    account,
    workspace: Workspace::empty(),
    disk: Map([(doc_storage_key(doc), encode_doc(doc))]),
    writes: [],
    requests: [],
    answers: [],
    timers: [],
    cloud: Some((1.0, Some("v1"))),
    cloud_texts: ["v1"],
    receipts: Map([]),
    events: [],
    wanted: Some("v1"),
    log: [],
  }
  simulation.restart()
  simulation
}

///|
/// What was not written, sent or received yet is gone.
fn Simulation::restart(self : Simulation) -> Unit raise {
  self.writes.clear()
  self.requests.clear()
  self.answers.clear()
  self.timers.clear()
  let docs = []
  for key, stored in self.disk {
    guard decode_storage_entry(key, stored) is Some(doc) else {
      fail("stored document does not decode")
    }
    docs.push(doc)
  }
  self.workspace = Workspace::empty()
  self.respond(Opened(Ok(docs)))
  self.requests.push(ResolveAccount)
}

///|
fn Simulation::apply(self : Simulation, transition : Transition) -> Unit {
  self.workspace = transition.workspace
  self.events.append(transition.events)
  // The person is told that the document is still there.
  if transition.events.iter().any(event => event is DeleteSaveFailed(_)) {
    self.wanted = self.workspace.find(self.id).map(doc => doc.text)
  }
  for effect in transition.io {
    match effect {
      SaveDoc(_, _) | CommitFork(_, _, _) | DeleteDoc(_, _, _) =>
        self.writes.push(effect)
      ScheduleAutosave(id, seq) => self.timers.push((id, seq))
      _ => self.requests.push(effect)
    }
  }
}

///|
fn Simulation::respond(self : Simulation, response : Response) -> Unit {
  self.apply(self.workspace.apply_response(response, ids=self.ids))
}

///|
fn Simulation::write(self : Simulation, may_fail~ : Bool) -> Unit {
  let ok = !(may_fail && (self.random)(6) == 0)
  if !ok {
    self.log.push("write fails")
  }
  let store = doc => {
    if ok {
      if superseded_storage_key(doc) is Some(key) {
        self.disk.remove(key)
      }
      self.disk[doc_storage_key(doc)] = encode_doc(doc)
    }
  }
  match self.writes.remove(0) {
    SaveDoc(request, doc) => {
      store(doc)
      self.respond(DocSaved(request, doc.id, ok))
    }
    CommitFork(request, recovery, original) => {
      store(recovery)
      store(original)
      self.respond(ForkCommitted(request, original.id, recovery.id, ok))
    }
    DeleteDoc(request, id, _) => {
      if ok {
        self.disk.remove(replica_storage_key(self.account, id))
      }
      self.respond(DocDeleted(request, id, ok))
    }
    _ => ()
  }
}

///|
fn Simulation::accept(
  self : Simulation,
  operation : PendingOp,
) -> DeliveryResult {
  if self.receipts.get(operation.id) is Some(revision) {
    return Acknowledged(revision)
  }
  guard !(operation.content is Save("large", _)) else {
    return DocumentTooLarge
  }
  guard self.cloud is Some((revision, Some(_))) &&
    revision == operation.base_revision.value() else {
    return RevisionConflict
  }
  let text = match operation.content {
    Save(text, _) => Some(text)
    _ => None
  }
  self.change_cloud(text)
  self.receipts[operation.id] = test_rev(revision + 1.0)
  Acknowledged(test_rev(revision + 1.0))
}

///|
fn Simulation::change_cloud(self : Simulation, text : String?) -> Unit {
  if self.cloud is Some((revision, _)) {
    self.cloud = Some((revision + 1.0, text))
    if text is Some(text) {
      self.cloud_texts.push(text)
    }
  }
}

///|
fn Simulation::serve(self : Simulation, may_lose~ : Bool) -> Unit raise {
  let time = test_time(100.0)
  let request = self.requests.remove((self.random)(self.requests.length()))
  let answer : Response = match request {
    ResolveAccount => AccountResolved(Resolved(self.account, "Alice"))
    Discover(account) => {
      let entry : RemoteEntry = match self.cloud {
        Some((revision, Some(text))) =>
          Present(self.id, test_rev(revision), text, time, path=None)
        Some((revision, None)) => Deleted(self.id, test_rev(revision))
        None => fail("the document never vanishes")
      }
      DiscoveryCompleted(account, Discovered([entry]))
    }
    FetchRemote(account, id, generation) => {
      let found : RemoteDocument = match self.cloud {
        Some((revision, Some(text))) =>
          Present(test_rev(revision), text, time, path=None)
        Some((revision, None)) => Deleted(test_rev(revision))
        None => Missing
      }
      RemoteFetched(account, id, Found(found), generation)
    }
    Deliver(account, id, operation) => {
      let result : DeliveryResult = match
        (self.random)(if may_lose { 4 } else { 1 }) {
        1 => Unavailable
        2 => {
          ignore(self.accept(operation))
          Unavailable
        }
        3 => OperationRejected
        _ => self.accept(operation)
      }
      self.log.push(
        "\{@json.ToJson::to_json(operation.content).stringify()} -> \{result is Unavailable}",
      )
      DeliveryCompleted(account, id, operation.id, result)
    }
    _ => fail("unexpected request")
  }
  self.answers.push(answer)
}

///|
/// Let everything that is under way finish.
fn Simulation::finish(self : Simulation) -> Unit raise {
  for steps = 0 {
    guard steps < 200 else { fail("sync never comes to rest") }
    if !self.writes.is_empty() {
      self.write(may_fail=false)
    } else if !self.answers.is_empty() {
      self.respond(self.answers.remove(0))
    } else if !self.requests.is_empty() {
      self.serve(may_lose=false)
    } else if self.timers.pop() is Some((id, seq)) {
      self.respond(AutosaveElapsed(id, seq))
    } else {
      break
    }
    continue steps + 1
  }
  for doc in self.workspace.docs() {
    if doc is { lifecycle: Live, save: Saved, replica: Some(rep), .. } &&
      rep.phase is Ready {
      assert_eq(rep.baseline.text(), Some(doc.text), msg="unsent text")
    }
  }
}

///|
/// Finish, try again what failed, and look at the cloud again, also after a
/// restart.
fn Simulation::settle(self : Simulation) -> Unit raise {
  self.finish()
  self.apply(self.workspace.flush_all(ids=self.ids))
  self.finish()
  assert_eq(self.workspace.local_durability(), Durable)
  self.restart()
  for _ in 0..<4 {
    self.finish()
    self.apply(self.workspace.recheck_account())
  }
  self.finish()
}

///|
/// A document of an account is shown once the sign-in is known.
fn Simulation::on_screen(self : Simulation) -> Bool {
  self.workspace.find(self.id) is Some(doc) &&
  doc.lifecycle is Live &&
  self.workspace.is_visible(doc)
}

///|
fn Simulation::run(self : Simulation, others_edit~ : Bool) -> Unit raise {
  for step in 0..<30 {
    match (self.random)(14) {
      0 | 1 if self.on_screen() => {
        let text = ["v1", "v2", "v3", "large", "typed \{step}"][(self.random)(5)]
        self.log.push("type \{text}")
        self.apply(
          self.workspace.edit(
            self.id,
            text,
            test_time(200.0 + step.to_double()),
          ),
        )
        self.wanted = Some(text)
      }
      2 if (self.random)(4) == 0 && self.on_screen() => {
        self.log.push("delete")
        self.wanted = None
        self.apply(self.workspace.delete(self.id, ids=self.ids))
      }
      3 => {
        self.log.push("move")
        if self.cloud is Some((_, Some(text))) {
          self.change_cloud(Some(text))
        }
      }
      4 if others_edit && self.cloud is Some((_, Some(_))) => {
        let text = if (self.random)(4) == 0 {
          None
        } else {
          Some(["v1", "other \{step}"][(self.random)(2)])
        }
        self.log.push("others \{text.unwrap_or("delete")}")
        self.change_cloud(text)
      }
      5 => self.apply(self.workspace.recheck_account())
      6 => self.apply(self.workspace.retry_sync(self.id, ids=self.ids))
      7 if (self.random)(3) == 0 &&
        self.workspace.local_durability() is Durable &&
        self.writes.is_empty() &&
        self.timers.is_empty() => {
        self.log.push("restart")
        self.restart()
      }
      8 if self.timers.pop() is Some((id, seq)) =>
        self.respond(AutosaveElapsed(id, seq))
      9 | 10 if !self.writes.is_empty() => self.write(may_fail=true)
      11 if !self.requests.is_empty() => self.serve(may_lose=true)
      12 | 13 if !self.answers.is_empty() =>
        self.respond(self.answers.remove((self.random)(self.answers.length())))
      _ => ()
    }
  }
  self.settle()
}

///|
test "while others only move the document, every device change reaches the cloud" {
  for seed in 0..<3000 {
    let simulation = Simulation::start(seed)
    try {
      simulation.run(others_edit=false)
      let forked = simulation.events.iter().any(event => event is Forked(_, _))
      assert_false(forked, msg="needless recovery")
      let doc = simulation.workspace.find(simulation.id)
      assert_eq(doc.map(doc => doc.text), simulation.wanted)
      if simulation.wanted == Some("large") {
        assert_eq(doc.unwrap().sync_phase(), Some(Paused(DocumentTooLarge)))
      } else {
        assert_eq(simulation.cloud.unwrap().1, simulation.wanted)
        assert_true(doc is None || doc.unwrap().sync_phase() is Some(Ready))
      }
    } catch {
      error => fail("seed \{seed}: \{simulation.log.join(", ")}: \{error}")
    }
  }
}

///|
test "while others edit too, no typed text is lost and no document gets stuck" {
  let mut recoveries = 0
  for seed in 0..<3000 {
    let simulation = Simulation::start(seed)
    try {
      simulation.run(others_edit=true)
      if simulation.events.iter().any(event => event is Forked(_, _)) {
        recoveries += 1
      }
      if simulation.wanted is Some(text) {
        assert_true(
          simulation.cloud_texts.contains(text) ||
          simulation.workspace.docs().any(doc => doc.text == text),
          msg="\{text} is lost",
        )
      }
      if simulation.workspace.find(simulation.id) is Some(doc) {
        assert_eq(doc.lifecycle, Live)
        assert_true(
          doc.sync_phase()
          is Some(
            Ready
            | UpdateAvailable(_)
            | Diverged(Deleted(_))
            | Paused(DocumentTooLarge),
          ),
        )
      } else {
        assert_true(simulation.cloud is Some((_, None)))
      }
    } catch {
      error => fail("seed \{seed}: \{simulation.log.join(", ")}: \{error}")
    }
  }
  assert_true(recoveries > 100)
}
