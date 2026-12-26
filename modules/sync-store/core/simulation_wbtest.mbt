// Browsers and a made-up server, with typing, undo, deletion, new documents,
// recovery documents, accepted versions, moves and edits by others, sign-out and
// another account, local writes that fail, refused changes, lost answers,
// answers out of order and restarts, in random order.

///|
priv struct CloudDocument {
  revision : Double
  /// `None` once deleted.
  text : String?
}

///|
priv struct Simulation {
  random : (Int32) -> Int32
  ids : IdGen
  account : AccountId
  /// The document that exists from the start.
  id : DocumentId
  /// By owner and ID.
  cloud : Map[(AccountId, DocumentId), CloudDocument]
  cloud_texts : Array[String]
  receipts : Map[OperationId, (AccountId, DocumentId, PendingOp, SavedRevision)]
  browsers : Array[Browser]
  log : Array[String]
}

///|
priv struct Browser {
  name : Int32
  mut workspace : Workspace
  disk : Map[String, String]
  /// Local writes finish in order.
  writes : Array[IoEffect]
  /// Requests reach the server, and answers the browser, in any order.
  requests : Array[IoEffect]
  answers : Array[Response]
  timers : Array[(DocumentId, Int32)]
  /// Who the server takes this browser for.
  mut signed_in : AccountId?
  /// The text that the person has last seen in each document they worked on.
  wanted : Map[DocumentId, String]
  mut forks : Int32
}

///|
fn Simulation::start(seed : Int32, browsers~ : Int32) -> Simulation raise {
  let state = Ref(seed.reinterpret_as_uint() * 2654435761 + 1)
  let id = test_id("1")
  let account = test_account("user-1")
  let time = test_time(100.0)
  let doc = StoredDoc::of_account(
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
    account,
    id,
    cloud: Map([((account, id), { revision: 1.0, text: Some("v1"), })]),
    cloud_texts: ["v1"],
    receipts: Map([]),
    browsers: [],
    log: [],
  }
  for name in 0..<browsers {
    let browser : Browser = {
      name,
      workspace: Workspace::empty(),
      disk: Map([(doc_storage_key(doc), encode_doc(doc))]),
      writes: [],
      requests: [],
      answers: [],
      timers: [],
      signed_in: Some(account),
      wanted: Map([(id, "v1")]),
      forks: 0,
    }
    simulation.browsers.push(browser)
    simulation.restart(browser)
  }
  simulation
}

///|
fn Simulation::note(
  self : Simulation,
  browser : Browser,
  what : String,
) -> Unit {
  self.log.push("\{browser.name}: \{what}")
}

///|
/// What was not written, sent or received yet is gone.
fn Simulation::restart(self : Simulation, browser : Browser) -> Unit raise {
  browser.writes.clear()
  browser.requests.clear()
  browser.answers.clear()
  browser.timers.clear()
  let docs = []
  for key, stored in browser.disk {
    guard decode_storage_entry(key, stored) is Some(doc) else {
      fail("stored document does not decode")
    }
    docs.push(doc)
  }
  browser.workspace = Workspace::empty()
  self.respond(browser, Opened(Ok(docs)))
  browser.requests.push(ResolveAccount)
}

///|
fn Simulation::apply(
  self : Simulation,
  browser : Browser,
  transition : Transition,
) -> Unit raise {
  browser.workspace = transition.workspace
  for event in transition.events {
    match event {
      Forked(original, recovery) => {
        self.note(browser, "recovery \{recovery.value()}")
        // Recovery documents belong to no account, so whoever uses the browser
        // sees them.
        assert_eq(
          browser.workspace.find(original).unwrap().account(),
          browser.workspace.current_account(),
        )
        browser.forks += 1
        if browser.wanted.get(original) is Some(text) {
          browser.wanted[recovery] = text
          browser.wanted.remove(original)
        }
      }
      // The person is told that the document is still there.
      DeleteSaveFailed(id) | DeleteCompleted(id, false) =>
        if browser.workspace.find(id) is Some(doc) && !doc.is_deleting() {
          browser.wanted[id] = doc.text
        }
      DeleteCompleted(id, true) =>
        assert_false(
          browser.disk.keys().any(key => key.has_suffix(id.value())),
          msg="a deleted document is still stored",
        )
      _ => ()
    }
  }
  for effect in transition.io {
    match effect {
      SaveDoc(_, _) | CommitFork(_, _, _) | DeleteDoc(_, _, _) =>
        browser.writes.push(effect)
      ScheduleAutosave(id, seq) => browser.timers.push((id, seq))
      _ => browser.requests.push(effect)
    }
  }
}

///|
fn Simulation::respond(
  self : Simulation,
  browser : Browser,
  response : Response,
) -> Unit raise {
  self.apply(browser, browser.workspace.apply_response(response, ids=self.ids))
}

///|
fn Simulation::write(
  self : Simulation,
  browser : Browser,
  ok~ : Bool,
) -> Unit raise {
  let effect = browser.writes.remove(0)
  let what = match effect {
    SaveDoc(_, doc) => "save \{doc.text}"
    CommitFork(_, recovery, _) => "save recovery \{recovery.text}"
    _ => "remove"
  }
  self.note(browser, if ok { what } else { "\{what} fails" })
  let store = doc => {
    if ok {
      if superseded_storage_key(doc) is Some(key) {
        browser.disk.remove(key)
      }
      browser.disk[doc_storage_key(doc)] = encode_doc(doc)
    }
  }
  match effect {
    SaveDoc(request, doc) => {
      store(doc)
      self.respond(browser, DocSaved(request, doc.id, ok))
    }
    CommitFork(request, recovery, original) => {
      store(recovery)
      store(original)
      self.respond(
        browser,
        ForkCommitted(request, original.id, recovery.id, ok),
      )
    }
    DeleteDoc(request, id, account) => {
      if ok {
        browser.disk.remove(
          match account {
            Some(account) => replica_storage_key(account, id)
            None => local_storage_key(id)
          },
        )
      }
      self.respond(browser, DocDeleted(request, id, ok))
    }
    _ => ()
  }
}

///|
fn Simulation::accept(
  self : Simulation,
  owner : AccountId,
  id : DocumentId,
  operation : PendingOp,
) -> DeliveryResult {
  if self.receipts.get(operation.id) is Some((by, document, accepted, revision)) {
    return if (by, document, accepted) == (owner, id, operation) {
      Acknowledged(revision)
    } else {
      OperationRejected
    }
  }
  guard !(operation.content is Save("large", _)) else {
    return DocumentTooLarge
  }
  let base = operation.base_revision.value()
  let known = match self.cloud.get((owner, id)) {
    Some({ revision, text: Some(_), }) => revision == base
    Some({ text: None, .. }) => false
    None => base == 0.0 && operation.content is Save(_, _)
  }
  guard known else { return RevisionConflict }
  self.change_cloud(
    owner,
    id,
    match operation.content {
      Save(text, _) => Some(text)
      Delete => None
    },
  )
  self.receipts[operation.id] = (owner, id, operation, test_rev(base + 1.0))
  Acknowledged(test_rev(base + 1.0))
}

///|
fn Simulation::change_cloud(
  self : Simulation,
  owner : AccountId,
  id : DocumentId,
  text : String?,
) -> Unit {
  let revision = self.cloud
    .get((owner, id))
    .map_or(0.0, document => document.revision)
  self.cloud[(owner, id)] = { revision: revision + 1.0, text, }
  if text is Some(text) {
    self.cloud_texts.push(text)
  }
}

///|
fn Simulation::answer(
  self : Simulation,
  browser : Browser,
  request : IoEffect,
  answered~ : Bool?,
) -> Response raise {
  let time = test_time(100.0)
  let lost = !answered.unwrap_or((self.random)(5) != 0)
  match request {
    ResolveAccount =>
      AccountResolved(
        if lost {
          AccountUnavailable
        } else {
          match browser.signed_in {
            Some(account) => Resolved(account, "Alice")
            None => SignedOut
          }
        },
      )
    SignOut => {
      if !lost {
        browser.signed_in = None
      }
      LogoutCompleted(!lost)
    }
    Discover(account) => {
      let result : DiscoveryResult = if lost {
        Unavailable
      } else if browser.signed_in != Some(account) {
        AccountChanged
      } else {
        let entries : Array[RemoteEntry] = []
        for key, document in self.cloud {
          let (owner, id) = key
          guard owner == account else { continue }
          entries.push(
            match document {
              { revision, text: Some(text), } =>
                Present(id, test_rev(revision), text, time, path=None)
              { revision, text: None, } => Deleted(id, test_rev(revision))
            },
          )
        }
        Discovered(entries)
      }
      DiscoveryCompleted(account, result)
    }
    FetchRemote(account, id, generation) => {
      let result : RemoteResult = if lost {
        Unavailable
      } else if browser.signed_in != Some(account) {
        AccountChanged
      } else {
        match self.cloud.get((account, id)) {
          Some({ revision, text: Some(text), }) =>
            Found(Present(test_rev(revision), text, time, path=None))
          Some({ revision, text: None, }) => Found(Deleted(test_rev(revision)))
          None => Found(Missing)
        }
      }
      RemoteFetched(account, id, result, generation)
    }
    Deliver(account, id, operation) => {
      let result : DeliveryResult = if browser.signed_in != Some(account) {
        AccountChanged
      } else {
        match
          (match answered {
            Some(true) => 0
            Some(false) => 1
            None => (self.random)(4)
          }) {
          1 => Unavailable
          2 => {
            ignore(self.accept(account, id, operation))
            Unavailable
          }
          // The server never says this about a change it accepted.
          3 if !self.receipts.contains(operation.id) => OperationRejected
          _ => self.accept(account, id, operation)
        }
      }
      let content = @json.ToJson::to_json(operation.content).stringify()
      self.note(browser, "\{content} -> \{Repr(result)}")
      DeliveryCompleted(account, id, operation.id, result)
    }
    _ => fail("unexpected request")
  }
}

///|
fn Simulation::serve(
  self : Simulation,
  browser : Browser,
  /// Left to chance by default.
  answered? : Bool,
) -> Unit raise {
  let request = browser.requests.remove(
    (self.random)(browser.requests.length()),
  )
  browser.answers.push(self.answer(browser, request, answered~))
}

///|
/// Let everything that is under way come to rest. While `broken`, no write
/// succeeds and nobody answers, and that must not be tried forever either.
fn Simulation::finish(
  self : Simulation,
  browser : Browser,
  broken~ : Bool = false,
) -> Unit raise {
  for steps = 0 {
    guard steps < 400 else { fail("sync never comes to rest") }
    if !browser.writes.is_empty() {
      self.write(browser, ok=!broken)
    } else if !browser.answers.is_empty() {
      self.respond(browser, browser.answers.remove(0))
    } else if !browser.requests.is_empty() {
      self.serve(browser, answered=!broken)
    } else if browser.timers.pop() is Some((id, seq)) {
      self.respond(browser, AutosaveElapsed(id, seq))
    } else {
      break
    }
    continue steps + 1
  }
  for doc in browser.workspace.docs() {
    assert_false(doc.save_state() is Dirty, msg="nothing stores \{doc.text}")
  }
}

///|
/// Look at the cloud until all browsers have seen each other's changes.
fn Simulation::exchange(self : Simulation) -> Unit raise {
  for _ in 0..<4 {
    for browser in self.browsers {
      self.finish(browser)
      self.apply(browser, browser.workspace.recheck_account())
    }
  }
  for browser in self.browsers {
    self.finish(browser)
    assert_eq(browser.workspace.local_durability(), Durable)
  }
}

///|
/// Once the storage and the network work again, everything is synchronized or
/// waits for the person, with and without a restart.
fn Simulation::settle(self : Simulation) -> Unit raise {
  for browser in self.browsers {
    self.finish(browser, broken=true)
    if browser.workspace.session() is SignOutFailed(_, _) {
      self.apply(browser, browser.workspace.begin_logout())
      self.finish(browser)
    }
    browser.signed_in = Some(self.account)
    self.apply(browser, browser.workspace.retry_account())
  }
  self.exchange()
  self.check_at_rest(restarted=false)
  for browser in self.browsers {
    self.restart(browser)
  }
  self.exchange()
  self.check_at_rest(restarted=true)
}

///|
fn Simulation::check_at_rest(
  self : Simulation,
  restarted~ : Bool,
) -> Unit raise {
  for browser in self.browsers {
    assert_true(
      browser.workspace.find(self.id) is Some(_) ||
      self.cloud.get((self.account, self.id)) is Some({ text: None, .. }),
      msg="the document is gone here only",
    )
    for doc in browser.workspace.docs() {
      guard browser.workspace.is_visible(doc) else { continue }
      assert_false(doc.is_deleting(), msg="a deletion gets stuck")
      guard doc.sync_phase() is Some(phase) else { continue }
      match phase {
        Ready =>
          assert_eq(
            self.cloud
            .get((self.account, doc.id))
            .bind(document => document.text),
            Some(doc.text),
            msg="not what the cloud has",
          )
        UpdateAvailable(_) | Diverged(Deleted(_)) | Paused(DocumentTooLarge) =>
          ()
        // Typed although the newer version was shown.
        Diverged(_) if !restarted => ()
        _ => fail("sync gets stuck: \{Repr(phase)}")
      }
    }
  }
}

///|
fn Simulation::on_screen(
  self : Simulation,
  browser : Browser,
) -> Array[DocumentId] {
  ignore(self)
  browser.workspace
  .docs()
  .filter(doc => !doc.is_deleting() && browser.workspace.is_visible(doc))
  .map(doc => doc.id)
  .collect()
}

///|
/// What one person can do, or what can happen, in one browser.
fn Simulation::step(
  self : Simulation,
  browser : Browser,
  step : Int32,
  others_edit~ : Bool,
) -> Unit raise {
  let time = test_time(200.0 + step.to_double())
  match (self.random)(18) {
    0 | 1 | 2 => {
      let ids = self.on_screen(browser)
      guard !ids.is_empty() else { return }
      let id = ids[(self.random)(ids.length())]
      let text = ["v1", "v2", "large", "typed \{browser.name}.\{step}"][(self.random)(
          4,
        )]
      self.note(browser, "type \{text}")
      browser.wanted[id] = text
      self.apply(browser, browser.workspace.edit(id, text, time))
    }
    3 => {
      let ids = self.on_screen(browser)
      guard !ids.is_empty() && (self.random)(4) == 0 else { return }
      let id = ids[(self.random)(ids.length())]
      self.note(browser, "delete \{id.value()}")
      browser.wanted.remove(id)
      self.apply(browser, browser.workspace.delete(id, ids=self.ids))
    }
    4 =>
      if self.cloud.get((self.account, self.id))
        is Some({ text: Some(text), .. }) {
        self.log.push("move")
        self.change_cloud(self.account, self.id, Some(text))
      }
    5 =>
      if others_edit &&
        self.cloud.get((self.account, self.id)) is Some({ text: Some(_), .. }) {
        let text = if (self.random)(4) == 0 {
          None
        } else {
          Some(["v1", "other \{step}"][(self.random)(2)])
        }
        self.log.push("others \{text.unwrap_or("delete")}")
        self.change_cloud(self.account, self.id, text)
      }
    6 => self.apply(browser, browser.workspace.recheck_account())
    7 => {
      let ids = self.on_screen(browser)
      guard !ids.is_empty() else { return }
      let id = ids[(self.random)(ids.length())]
      match (self.random)(3) {
        0 => self.apply(browser, browser.workspace.retry_sync(id, ids=self.ids))
        1 => self.apply(browser, browser.workspace.retry_save(id, ids=self.ids))
        _ =>
          if browser.workspace.find(id) is Some(doc) &&
            doc.sync_phase() is Some(UpdateAvailable(_) | Diverged(_)) {
            self.note(browser, "accept")
            browser.wanted.remove(id)
            self.accept_remote(browser, id)
          }
      }
    }
    8 =>
      if (self.random)(3) == 0 &&
        browser.workspace.local_durability() is Durable &&
        browser.writes.is_empty() &&
        browser.timers.is_empty() {
        self.note(browser, "restart")
        self.restart(browser)
      }
    9 =>
      if others_edit && (self.random)(3) == 0 {
        match (self.random)(4) {
          0 => {
            let id = (self.ids.document_id)()
            let text = "new \{browser.name}.\{step}"
            self.note(browser, "create \{id.value()} \{text}")
            browser.wanted[id] = text
            self.apply(
              browser,
              browser.workspace.create_doc(id, text, time).unwrap(),
            )
          }
          1 =>
            for id in self.on_screen(browser) {
              self.apply(
                browser,
                browser.workspace.link_to_account(id, ids=self.ids),
              )
            }
          2 => {
            self.note(browser, "sign out")
            self.apply(browser, browser.workspace.begin_logout())
          }
          _ => {
            // Another tab signs in, perhaps as somebody else.
            browser.signed_in = Some(
              if (self.random)(3) == 0 {
                test_account("user-2")
              } else {
                self.account
              },
            )
            self.note(browser, "signed in as \{Repr(browser.signed_in)}")
          }
        }
      }
    10 | 11 =>
      if browser.timers.pop() is Some((id, seq)) {
        self.respond(browser, AutosaveElapsed(id, seq))
      }
    12 | 13 =>
      if !browser.writes.is_empty() {
        self.write(browser, ok=(self.random)(6) != 0)
      }
    14 | 15 => if !browser.requests.is_empty() { self.serve(browser) }
    _ =>
      if !browser.answers.is_empty() {
        self.respond(
          browser,
          browser.answers.remove((self.random)(browser.answers.length())),
        )
      }
  }
}

///|
fn Simulation::accept_remote(
  self : Simulation,
  browser : Browser,
  id : DocumentId,
) -> Unit raise {
  self.apply(browser, browser.workspace.accept_remote(id, ids=self.ids))
}

///|
fn Simulation::run(self : Simulation, others_edit~ : Bool) -> Unit raise {
  for step in 0..<(40 * self.browsers.length()) {
    let browser = self.browsers[(self.random)(self.browsers.length())]
    self.step(browser, step, others_edit~)
  }
  self.settle()
}

///|
fn Simulation::check_nothing_lost(self : Simulation) -> Unit raise {
  for browser in self.browsers {
    for _, text in browser.wanted {
      assert_true(
        self.cloud_texts.contains(text) ||
        self.browsers
        .iter()
        .any(browser => browser.workspace.docs().any(doc => doc.text == text)),
        msg="\{text} is lost",
      )
    }
  }
}

///|
test "while others only move the document, every device change reaches the cloud" {
  for seed in 0..<3000 {
    let simulation = Simulation::start(seed, browsers=1)
    let browser = simulation.browsers[0]
    try {
      simulation.run(others_edit=false)
      assert_eq(browser.forks, 0, msg="needless recovery")
      let doc = browser.workspace.find(simulation.id)
      let wanted = browser.wanted.get(simulation.id)
      assert_eq(doc.map(doc => doc.text), wanted)
      if wanted == Some("large") {
        assert_eq(doc.unwrap().sync_phase(), Some(Paused(DocumentTooLarge)))
      } else {
        assert_eq(
          simulation.cloud[(simulation.account, simulation.id)].text,
          wanted,
        )
        assert_true(doc is None || doc.unwrap().sync_phase() is Some(Ready))
      }
    } catch {
      error => fail("seed \{seed}: \{simulation.log.join(", ")}: \{error}")
    }
  }
}

///|
test "while others edit too, no typed text is lost and no document gets stuck" {
  for browsers in [1, 2] {
    let mut recoveries = 0
    for seed in 0..<3000 {
      let simulation = Simulation::start(seed, browsers~)
      try {
        simulation.run(others_edit=true)
        simulation.check_nothing_lost()
        for browser in simulation.browsers {
          recoveries += browser.forks
        }
      } catch {
        error => fail("seed \{seed}: \{simulation.log.join(", ")}: \{error}")
      }
    }
    assert_true(recoveries > 100)
  }
}
