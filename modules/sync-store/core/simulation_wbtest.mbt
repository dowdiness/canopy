// One browser and a made-up server, with typing, undo, deletion, moves by
// others, lost answers, answers out of order and restarts in random order.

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
fn Simulation::write(self : Simulation) -> Unit {
  let store = doc => {
    if superseded_storage_key(doc) is Some(key) {
      self.disk.remove(key)
    }
    self.disk[doc_storage_key(doc)] = encode_doc(doc)
  }
  match self.writes.remove(0) {
    SaveDoc(request, doc) => {
      store(doc)
      self.respond(DocSaved(request, doc.id, true))
    }
    CommitFork(request, recovery, original) => {
      store(recovery)
      store(original)
      self.respond(ForkCommitted(request, original.id, recovery.id, true))
    }
    DeleteDoc(request, id, _) => {
      self.disk.remove(replica_storage_key(self.account, id))
      self.respond(DocDeleted(request, id, true))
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
/// Let everything that is under way finish, and look at the cloud again.
fn Simulation::settle(self : Simulation) -> Unit raise {
  for _ in 0..<6 {
    for steps = 0 {
      guard steps < 200 else { fail("sync never comes to rest") }
      if !self.writes.is_empty() {
        self.write()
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
    self.apply(self.workspace.recheck_account())
  }
}

///|
/// A document of an account is shown once the sign-in is known.
fn Simulation::on_screen(self : Simulation) -> Bool {
  self.workspace.find(self.id) is Some(doc) &&
  doc.lifecycle is Live &&
  self.workspace.is_visible(doc)
}

///|
/// What the person did last with the document.
fn Simulation::run(self : Simulation, others_edit~ : Bool) -> String? raise {
  let mut wanted = Some("v1")
  for step in 0..<30 {
    match (self.random)(14) {
      0 | 1 if wanted is Some(_) && self.on_screen() => {
        let text = ["v1", "v2", "v3", "typed \{step}"][(self.random)(4)]
        self.log.push("type \{text}")
        self.apply(
          self.workspace.edit(
            self.id,
            text,
            test_time(200.0 + step.to_double()),
          ),
        )
        wanted = Some(text)
      }
      2 if (self.random)(4) == 0 && self.on_screen() => {
        self.log.push("delete")
        self.apply(self.workspace.delete(self.id, ids=self.ids))
        wanted = None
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
        self.writes.is_empty() &&
        self.timers.is_empty() => {
        self.log.push("restart")
        self.restart()
      }
      8 if self.timers.pop() is Some((id, seq)) =>
        self.respond(AutosaveElapsed(id, seq))
      9 | 10 if !self.writes.is_empty() => self.write()
      11 if !self.requests.is_empty() => self.serve(may_lose=true)
      12 | 13 if !self.answers.is_empty() =>
        self.respond(self.answers.remove((self.random)(self.answers.length())))
      _ => ()
    }
  }
  self.settle()
  wanted
}

///|
test "while others only move the document, every device change reaches the cloud" {
  for seed in 0..<3000 {
    let simulation = Simulation::start(seed)
    let wanted = simulation.run(others_edit=false)
    let context = "seed \{seed}: \{simulation.log.join(", ")}"
    let forked = simulation.events.iter().any(event => event is Forked(_, _))
    assert_false(forked, msg="needless recovery, \{context}")
    assert_true(
      simulation.cloud is Some((_, text)) && text == wanted,
      msg="the cloud is behind, \{context}",
    )
    match simulation.workspace.find(simulation.id) {
      None => assert_true(wanted is None, msg="document gone, \{context}")
      Some(doc) => {
        assert_eq(Some(doc.text), wanted, msg=context)
        assert_eq(doc.sync_phase(), Some(Ready), msg=context)
      }
    }
  }
}

///|
test "while others edit too, no typed text is lost and no document gets stuck" {
  for seed in 0..<3000 {
    let simulation = Simulation::start(seed)
    let wanted = simulation.run(others_edit=true)
    let context = "seed \{seed}: \{simulation.log.join(", ")}"
    if wanted is Some(text) {
      assert_true(
        simulation.cloud_texts.contains(text) ||
        simulation.workspace.docs().any(doc => doc.text == text),
        msg="\{text} is lost, \{context}",
      )
    }
    if simulation.workspace.find(simulation.id) is Some(doc) {
      assert_eq(doc.lifecycle, Live, msg=context)
      assert_true(
        doc.sync_phase()
        is Some(Ready | UpdateAvailable(_) | Diverged(Deleted(_))),
        msg=context,
      )
    } else {
      assert_true(simulation.cloud is Some((_, None)), msg=context)
    }
  }
}
