// Browsers and a made-up server, with typing, undo, deletion, new documents,
// recovery documents, accepted versions, opening documents of the cloud, moves and
// edits by others, sign-out and another account, local writes that fail, refused
// changes, lost answers, answers out of order and crashes, in random order.
//
// Only `Device` in `simulation_device_wbtest.mbt` knows how the core works.

///|
let first_seed : Int32 = 0

///|
let runs : Int32 = 3000

///|
/// What the person sees of a document on the device.
priv struct Seen {
  id : DocumentId
  text : String
  /// Not a document of an account that is not signed in.
  visible : Bool
  deleting : Bool
  storing : Storing
  /// `None` for a document of no account.
  sync : Syncing?
}

///|
priv enum Storing {
  Stored
  NotYet
  WriteFailed
}

///|
#derive(Debug)
priv enum Syncing {
  InSync
  Busy
  /// Waits for the network.
  Offline
  TooLarge
  /// The cloud has something newer, which the person has not accepted.
  Newer(deleted~ : Bool, typed~ : Bool)
}

///|
priv enum Opening {
  Nothing
  UnderWay
  Failed(DocumentId)
}

///|
/// What a device has asked for. Answers go to the function that comes with it.
priv struct Outbox {
  /// Finished in order, each as a whole.
  writes : Array[Write]
  /// Reach the server, and the answers the device, in any order.
  requests : Array[Request]
  timers : Array[() -> Unit raise]
  /// What the person is told.
  news : Array[News]
}

///|
priv struct Write {
  what : String
  /// By key; `None` removes.
  changes : Array[(String, String?)]
  done : (Bool) -> Unit raise
}

///|
priv enum Request {
  WhoAmI((AccountResult) -> Unit raise)
  SignOut((Bool) -> Unit raise)
  List(AccountId, (DiscoveryResult) -> Unit raise)
  Read(AccountId, DocumentId, (RemoteResult) -> Unit raise)
  Send(
    AccountId,
    DocumentId,
    @protocol.Operation,
    (DeliveryResult) -> Unit raise,
  )
}

///|
priv enum News {
  Forked(original~ : DocumentId, recovery~ : DocumentId)
  Opened(DocumentId)
  Deleted(DocumentId)
  /// It could not be deleted.
  NotRemoved(DocumentId)
}

///|
priv struct CloudDocument {
  revision : Double
  /// `None` once deleted.
  text : String?
}

///|
priv struct Simulation {
  /// Whether the server may forget what it accepted.
  mut forgets : Bool
  random : (Int32) -> Int32
  ids : IdGen
  account : AccountId
  /// The document that every browser has from the start.
  id : DocumentId
  /// The document that only the cloud has at the start.
  far : DocumentId
  /// By owner and ID, every revision in order.
  cloud : Map[(AccountId, DocumentId), Array[CloudDocument]]
  cloud_texts : Array[String]
  receipts : Map[
    OperationId,
    (AccountId, DocumentId, @protocol.Operation, SavedRevision),
  ]
  browsers : Array[Browser]
  log : Array[String]
}

///|
priv struct Browser {
  name : Int32
  mut device : Device
  mut outbox : Outbox
  disk : Map[String, String]
  answers : Array[() -> Unit raise]
  /// Who the server takes this browser for.
  mut signed_in : AccountId?
  /// The text that the person has last seen in each document they worked on.
  wanted : Map[DocumentId, String]
  /// What the person typed into each document and has not given up.
  typed : Map[DocumentId, Array[String]]
  /// The last of it that was written: what a crash must leave.
  kept : Map[DocumentId, String]
  /// The document that the person waits for.
  mut opening : DocumentId?
  /// The newest revisions that the list showed. Nothing older may be opened.
  listed : Map[DocumentId, Double]
  /// By recovery document.
  originals : Map[DocumentId, DocumentId]
  mut forks : Int32
  mut opened : Int32
  /// The last write but one.
  mut write_failed : Bool
  /// The documents that are shown while they are deleted, for this account.
  mut leaving : (AccountId?, Array[DocumentId])
}

///|
fn Outbox::empty() -> Outbox {
  { writes: [], requests: [], timers: [], news: [], }
}

///|
fn Simulation::start(seed : Int32, browsers~ : Int32) -> Simulation raise {
  let state = Ref(seed.reinterpret_as_uint() * 2654435761 + 1)
  let id = test_id("1")
  let far = test_id("2")
  let account = test_account("user-1")
  let ids = test_ids()
  let simulation : Simulation = {
    random: bound => {
      state.val = state.val * 1664525 + 1013904223
      ((state.val >> 8) % bound.reinterpret_as_uint()).reinterpret_as_int()
    },
    ids,
    account,
    id,
    far,
    cloud: Map([
      ((account, id), [{ revision: 1.0, text: Some("v1"), }]),
      ((account, far), [{ revision: 1.0, text: Some("far"), }]),
    ]),
    cloud_texts: ["v1", "far"],
    receipts: Map([]),
    forgets: false,
    browsers: [],
    log: [],
  }
  for name in 0..<browsers {
    let outbox = Outbox::empty()
    let disk = Device::disk_with(id, account, "v1")
    let browser : Browser = {
      name,
      device: Device::start(disk, ids, outbox),
      outbox,
      disk,
      answers: [],
      signed_in: Some(account),
      wanted: Map([(id, "v1")]),
      typed: Map([(id, ["v1"])]),
      kept: Map([(id, "v1")]),
      opening: None,
      listed: Map([]),
      originals: Map([]),
      forks: 0,
      opened: 0,
      write_failed: false,
      leaving: (None, []),
    }
    simulation.browsers.push(browser)
    simulation.look(browser)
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
fn Simulation::latest(
  self : Simulation,
  owner : AccountId,
  id : DocumentId,
) -> CloudDocument? {
  self.cloud.get((owner, id)).bind(revisions => revisions.last())
}

///|
fn Browser::seen(self : Browser, id : DocumentId) -> Seen? {
  self.device.documents().iter().find_first(doc => doc.id == id)
}

///|
/// What was not written, sent or received yet is gone.
fn Simulation::restart(self : Simulation, browser : Browser) -> Unit raise {
  browser.outbox = Outbox::empty()
  browser.answers.clear()
  browser.opening = None
  browser.listed.clear()
  browser.leaving = (None, [])
  browser.device = Device::start(browser.disk, self.ids, browser.outbox)
  // Without the recovery document, its text is still in the original.
  for recovery, original in browser.originals {
    if browser.seen(recovery) is None &&
      browser.kept.get(recovery) is Some(text) &&
      browser.seen(original) is Some(doc) &&
      doc.text == text {
      browser.kept.remove(recovery)
      browser.kept[original] = text
    }
  }
  browser.originals.clear()
  browser.wanted.clear()
  browser.typed.clear()
  for id, text in browser.kept {
    browser.wanted[id] = text
    browser.typed[id] = [text]
  }
  for id, text in browser.kept {
    assert_true(
      self.cloud_texts.contains(text) ||
      browser.device.documents().any(doc => doc.text == text),
      msg="a crash loses \{text} of \{id.value()}",
    )
  }
  self.look(browser)
}

///|
/// After everything that happens in a browser.
fn Simulation::look(self : Simulation, browser : Browser) -> Unit raise {
  // A deletion is told when its document disappears, and only then.
  let told = browser.outbox.news.filter_map(news => {
    if news is Deleted(id) {
      Some(id)
    } else {
      None
    }
  })
  let workspace = browser.device.workspace
  let (account, leaving) = browser.leaving
  assert_true(
    told.iter().all(id => leaving.contains(id)),
    msg="a deletion is told that nobody saw",
  )
  if account == browser.device.account() {
    for id in leaving {
      assert_eq(
        told.contains(id),
        !workspace.is_listed(id),
        msg="a deletion is told wrongly",
      )
    }
  }
  browser.leaving = (
    browser.device.account(),
    workspace.visible_docs().filter(item => item.deleting).map(item => item.id),
  )
  while !browser.outbox.news.is_empty() {
    match browser.outbox.news.remove(0) {
      Forked(original~, recovery~) => {
        self.note(browser, "recovery \{recovery.value()}")
        // Recovery documents belong to no account, so whoever uses the browser
        // sees them.
        assert_true(browser.seen(original).unwrap().visible)
        browser.forks += 1
        browser.originals[recovery] = original
        if browser.wanted.get(original) is Some(text) {
          browser.wanted[recovery] = text
          browser.wanted.remove(original)
        }
        if browser.typed.get(original) is Some(texts) {
          browser.typed[recovery] = texts
          browser.typed.remove(original)
          if browser.kept.get(original) is Some(text) {
            browser.kept[recovery] = text
          }
        }
        browser.kept.remove(original)
      }
      Opened(id) => {
        self.note(browser, "opened \{id.value()}")
        assert_eq(browser.opening, Some(id))
        guard browser.seen(id) is Some({ text, visible: true, .. }) else {
          fail("opened a document that is not there")
        }
        let oldest = browser.listed.get_or_default(id, 0.0)
        assert_true(
          self.cloud[(self.account, id)]
          .iter()
          .any(document => {
            document.revision >= oldest && document.text == Some(text)
          }),
          msg="opened an old text",
        )
        browser.opening = None
        browser.opened += 1
      }
      // The person is told that the document is still there.
      NotRemoved(id) => {
        // Its text may have gone to a recovery document at once.
        let holder = match browser.outbox.news.get(0) {
          Some(Forked(original~, recovery~)) if original == id => recovery
          _ => id
        }
        if browser.seen(holder) is Some({ deleting: false, text, .. }) {
          browser.wanted[id] = text
          browser.typed[id] = [text]
        }
      }
      Deleted(id) =>
        assert_false(
          browser.device.workspace.is_listed(id) ||
          self.reloaded(browser).workspace.is_listed(id),
          msg="a deleted document is still shown",
        )
    }
  }
  for request in browser.outbox.requests {
    if request is Send(_, _, operation, _) {
      assert_true(
        browser.disk.values().any(value => value.contains(operation.id.value())),
        msg="sent before it is stored",
      )
    }
  }
  if browser.device.account() != Some(self.account) {
    browser.listed.clear()
    if browser.device.account() is Some(_) {
      browser.opening = None
    }
  }
}

///|
fn Browser::type_text(self : Browser, id : DocumentId, text : String) -> Unit {
  self.wanted[id] = text
  self.typed.get_or_init(id, () => []).push(text)
}

///|
/// Note what a crash must leave from now on.
fn Simulation::written(self : Simulation, browser : Browser) -> Unit raise {
  let docs = self.reloaded(browser).documents()
  for id in [..browser.typed.keys(), ..browser.kept.keys()] {
    // A write of the original may still have been under way.
    let stored_as = if docs.any(doc => doc.id == id) {
      id
    } else {
      browser.originals.get(id).unwrap_or(id)
    }
    let text = docs
      .iter()
      .find_first(doc => doc.id == stored_as && !doc.deleting)
      .map(doc => doc.text)
    let typed = browser.typed.get_or_default(id, [])
    if text is Some(text) && typed.contains(text) {
      browser.kept[id] = text
    } else if browser.kept.get(id) is Some(kept) &&
      text != Some(kept) &&
      // The person gave it up, perhaps before typing again.
      !typed.contains(kept) {
      browser.kept.remove(id)
    }
  }
}

///|
/// The person deletes a document or takes another text instead of theirs.
fn Browser::give_up(self : Browser, id : DocumentId) -> Unit {
  self.wanted.remove(id)
  self.typed.remove(id)
}

///|
/// The device as it would be after a crash now.
fn Simulation::reloaded(self : Simulation, browser : Browser) -> Device raise {
  Device::start(browser.disk, self.ids, Outbox::empty())
}

///|
fn Simulation::write(
  self : Simulation,
  browser : Browser,
  ok~ : Bool,
) -> Unit raise {
  let write = browser.outbox.writes.remove(0)
  self.note(browser, if ok { write.what } else { "\{write.what} fails" })
  if ok {
    for change in write.changes {
      match change {
        (key, Some(value)) => browser.disk[key] = value
        (key, None) => browser.disk.remove(key)
      }
    }
  }
  self.written(browser)
  (write.done)(ok)
  self.look(browser)
}

///|
/// The worst moment for a crash is between two writes, also after one failed.
fn Simulation::write_or_fail(
  self : Simulation,
  browser : Browser,
) -> Unit raise {
  let ok = (self.random)(6) != 0
  self.write(browser, ok~)
  let more = !browser.outbox.writes.is_empty() || browser.write_failed
  browser.write_failed = !ok
  if more && (self.random)(4) == 0 {
    self.note(browser, "crash")
    self.restart(browser)
  }
}

///|
fn Simulation::accept(
  self : Simulation,
  owner : AccountId,
  id : DocumentId,
  operation : @protocol.Operation,
) -> DeliveryResult raise {
  if self.receipts.get(operation.id) is Some((by, document, accepted, revision)) {
    assert_true(
      (by, document, accepted) == (owner, id, operation),
      msg="an operation ID stands for two changes",
    )
    return Acknowledged(revision)
  }
  guard !(operation.change is (Create("large", _, ..) | Save(_, "large", _))) else {
    return DocumentTooLarge
  }
  let base = operation.change.base_revision().value()
  let known = match self.latest(owner, id) {
    Some({ revision, text: Some(_), }) => revision == base
    Some({ text: None, .. }) => false
    None => operation.change is Create(_, _, ..)
  }
  guard known else { return Refused }
  self.change_cloud(
    owner,
    id,
    match operation.change {
      Create(text, _, ..) | Save(_, text, _) => Some(text)
      Delete(_) => None
      Move(_, _) => fail("browsers do not move documents")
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
  let revisions = self.cloud.get_or_init((owner, id), () => [])
  revisions.push({ revision: revisions.length().to_double() + 1.0, text, })
  if text is Some(text) {
    self.cloud_texts.push(text)
  }
}

///|
/// Do what the server is asked, and give what brings the answer to the device.
fn Simulation::answer(
  self : Simulation,
  browser : Browser,
  request : Request,
  answered~ : Bool?,
) -> (() -> Unit raise) raise {
  let time = test_time(100.0)
  let lost = !answered.unwrap_or((self.random)(5) != 0)
  match request {
    WhoAmI(done) => {
      let result : AccountResult = if lost {
        AccountUnavailable
      } else {
        match browser.signed_in {
          Some(account) => Resolved(account, "Alice")
          None => SignedOut
        }
      }
      () => {
        self.note(browser, "account \{Repr(result)}")
        done(result)
      }
    }
    SignOut(done) => {
      if !lost {
        browser.signed_in = None
      }
      () => done(!lost)
    }
    List(account, done) => {
      let result : DiscoveryResult = if lost {
        Unavailable
      } else if browser.signed_in != Some(account) {
        AccountChanged
      } else {
        let entries : Array[RemoteEntry] = []
        for key, revisions in self.cloud {
          let (owner, id) = key
          guard owner == account else { continue }
          entries.push(
            match revisions.last().unwrap() {
              { revision, text: Some(text), } =>
                Present(id, test_rev(revision), text, time, path=None)
              { revision, text: None, } => Deleted(id, test_rev(revision))
            },
          )
        }
        Discovered(entries)
      }
      () => {
        self.note(
          browser,
          if result is Discovered(_) {
            "list"
          } else {
            "list \{Repr(result)}"
          },
        )
        // A device ignores a list that a later request replaced.
        let is_awaited = browser.device.workspace.catalog_status() is Loading(_)
        done(result)
        if result is Discovered(entries) &&
          is_awaited &&
          browser.device.workspace.catalog_status() is Ready &&
          account == self.account {
          for entry in entries {
            let id = entry.document_id()
            let known = browser.listed.get_or_default(id, 0.0)
            let revision = entry.revision().value()
            browser.listed[id] = if revision > known { revision } else { known }
          }
        }
      }
    }
    Read(account, id, done) => {
      let result : RemoteResult = if lost {
        Unavailable
      } else if browser.signed_in != Some(account) {
        AccountChanged
      } else {
        match self.latest(account, id) {
          Some({ revision, text: Some(text), }) =>
            Found(Present(test_rev(revision), text, time, path=None))
          Some({ revision, text: None, }) => Found(Deleted(test_rev(revision)))
          None => Found(Missing)
        }
      }
      () => {
        self.note(browser, "read \{id.value()} \{Repr(result)}")
        done(result)
      }
    }
    Send(account, id, operation, done) => {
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
          // It arrived before a release that reads no earlier receipts. Then only
          // the person knows whose text is in the cloud.
          3 if self.forgets && self.receipts.contains(operation.id) => Refused
          _ => self.accept(account, id, operation)
        }
      }
      self.note(browser, "\{Repr(operation.change)} -> \{Repr(result)}")
      () => done(result)
    }
  }
}

///|
fn Simulation::serve(
  self : Simulation,
  browser : Browser,
  /// Left to chance by default.
  answered? : Bool,
) -> Unit raise {
  let request = browser.outbox.requests.remove(
    (self.random)(browser.outbox.requests.length()),
  )
  browser.answers.push(self.answer(browser, request, answered~))
}

///|
fn Simulation::receive(
  self : Simulation,
  browser : Browser,
  at : Int32,
) -> Unit raise {
  let answer = browser.answers.remove(at)
  answer()
  self.look(browser)
}

///|
/// Let everything that is under way come to rest. While `broken`, no write
/// succeeds and nobody answers, and that must not be tried forever either.
fn Simulation::finish(
  self : Simulation,
  browser : Browser,
  broken~ : Bool = false,
  /// Now and then a write fails, or everything stops.
  trouble~ : Bool = false,
) -> Unit raise {
  for steps = 0 {
    guard steps < 400 else { fail("sync never comes to rest") }
    if !browser.outbox.writes.is_empty() {
      if trouble {
        self.write_or_fail(browser)
      } else {
        self.write(browser, ok=!broken)
      }
    } else if !browser.answers.is_empty() {
      self.receive(browser, 0)
    } else if !browser.outbox.requests.is_empty() {
      self.serve(browser, answered=!broken)
    } else if browser.outbox.timers.pop() is Some(elapsed) {
      elapsed()
      self.look(browser)
    } else {
      break
    }
    continue steps + 1
  }
  let reloaded = self.reloaded(browser).documents()
  for doc in browser.device.documents() {
    assert_false(doc.storing is NotYet, msg="nothing stores \{doc.text}")
    if doc.storing is Stored {
      assert_true(
        reloaded.any(copy => copy.id == doc.id && copy.text == doc.text),
        msg="\{doc.text} is not stored",
      )
    }
  }
  if browser.device.account() is Some(account) && browser.opening is Some(id) {
    match browser.device.opening() {
      Failed(failed) => assert_eq(failed, id)
      UnderWay => fail("opening gets stuck")
      Nothing =>
        // Deleted meanwhile, so there is nothing to open.
        if account == self.account &&
          self.latest(account, id) is Some({ text: Some(_), .. }) {
          fail("an open is forgotten")
        } else {
          browser.opening = None
        }
    }
  }
}

///|
/// Look at the cloud until all browsers have seen each other's changes.
fn Simulation::exchange(self : Simulation) -> Unit raise {
  for round in 0..<4 {
    for browser in self.browsers {
      self.finish(browser, trouble=round < 2)
      browser.device.recheck()
      self.look(browser)
    }
  }
  for browser in self.browsers {
    self.finish(browser)
    assert_true(browser.device.documents().all(doc => doc.storing is Stored))
  }
}

///|
/// Once the storage and the network work again, everything is synchronized or
/// waits for the person, with and without a restart.
fn Simulation::settle(self : Simulation) -> Unit raise {
  for browser in self.browsers {
    self.finish(browser, broken=true)
    if browser.device.sign_out_failed() {
      browser.device.sign_out()
      self.finish(browser)
    }
    browser.signed_in = Some(self.account)
    browser.device.retry_account()
    self.look(browser)
  }
  self.exchange()
  for browser in self.browsers {
    if browser.opening is Some(id) {
      self.open(browser, id)
      self.finish(browser)
      assert_true(browser.opening is None, msg="cannot be opened")
    }
  }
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
      browser.seen(self.id) is Some(_) ||
      self.latest(self.account, self.id) is Some({ text: None, .. }),
      msg="the document is gone here only",
    )
    for doc in browser.device.documents() {
      guard doc.visible else { continue }
      assert_false(doc.deleting, msg="a deletion gets stuck")
      guard doc.sync is Some(sync) else { continue }
      match sync {
        InSync =>
          assert_eq(
            self.latest(self.account, doc.id).bind(document => document.text),
            Some(doc.text),
            msg="not what the cloud has",
          )
        // Typed although the newer version was shown.
        Newer(deleted=false, typed=true) if restarted =>
          fail("a conflict is not resolved")
        Newer(..) | TooLarge => ()
        Busy | Offline => fail("sync gets stuck: \{Repr(sync)}")
      }
    }
  }
}

///|
fn Browser::on_screen(self : Browser) -> Array[DocumentId] {
  self.device
  .documents()
  .filter(doc => !doc.deleting && doc.visible)
  .map(doc => doc.id)
}

///|
/// Open a document of the list that is not on this device, or try again.
fn Simulation::open(
  self : Simulation,
  browser : Browser,
  id : DocumentId,
) -> Unit raise {
  guard browser.device.account() == Some(self.account) &&
    browser.seen(id) is None &&
    self.latest(self.account, id) is Some(_) else {
    return
  }
  self.note(browser, "open \{id.value()}")
  browser.opening = Some(id)
  browser.device.open(id)
  self.look(browser)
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
  let device = browser.device
  match (self.random)(21) {
    0 | 1 | 2 => {
      let ids = browser.on_screen()
      guard !ids.is_empty() else { return }
      let id = ids[(self.random)(ids.length())]
      let text = ["v1", "v2", "large", "typed \{browser.name}.\{step}"][(self.random)(
          4,
        )]
      self.note(browser, "type \{text}")
      browser.type_text(id, text)
      device.type_text(id, text, time)
    }
    3 => {
      let ids = browser.on_screen()
      guard !ids.is_empty() && (self.random)(4) == 0 else { return }
      let id = ids[(self.random)(ids.length())]
      self.note(browser, "delete \{id.value()}")
      browser.give_up(id)
      browser.leaving.1.push(id)
      device.delete(id)
    }
    4 => {
      let id = [self.id, self.far][(self.random)(2)]
      if self.latest(self.account, id) is Some({ text: Some(text), .. }) {
        self.log.push("move \{id.value()}")
        self.change_cloud(self.account, id, Some(text))
      }
    }
    5 => {
      let id = [self.id, self.far][(self.random)(2)]
      if others_edit &&
        self.latest(self.account, id) is Some({ text: Some(_), .. }) {
        let text = if (self.random)(4) == 0 {
          None
        } else {
          Some(["v1", "other \{step}"][(self.random)(2)])
        }
        self.log.push("others \{id.value()} \{text.unwrap_or("delete")}")
        self.change_cloud(self.account, id, text)
      }
    }
    6 => {
      self.note(browser, "recheck")
      device.recheck()
    }
    7 => {
      let ids = browser.on_screen()
      guard !ids.is_empty() else { return }
      let id = ids[(self.random)(ids.length())]
      match (self.random)(3) {
        0 => device.retry_sync(id)
        1 => device.retry_save(id)
        _ =>
          if browser.seen(id) is Some({ sync: Some(Newer(..)), .. }) {
            self.note(browser, "accept")
            browser.give_up(id)
            device.accept_newer(id)
          }
      }
    }
    8 =>
      if (self.random)(3) == 0 {
        self.note(browser, "crash")
        self.restart(browser)
      }
    9 =>
      if others_edit && (self.random)(3) == 0 {
        match (self.random)(4) {
          0 => {
            let id = (self.ids.document_id)()
            let text = "new \{browser.name}.\{step}"
            self.note(browser, "create \{id.value()} \{text}")
            browser.type_text(id, text)
            device.create(id, text, time)
          }
          1 =>
            for id in browser.on_screen() {
              device.link_to_account(id)
              self.look(browser)
            }
          2 => {
            self.note(browser, "sign out")
            browser.opening = None
            device.sign_out()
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
    10 | 11 => if browser.outbox.timers.pop() is Some(elapsed) { elapsed() }
    12 | 13 =>
      if !browser.outbox.writes.is_empty() {
        self.write_or_fail(browser)
      }
    14 | 15 => if !browser.outbox.requests.is_empty() { self.serve(browser) }
    16 | 17 => self.open(browser, self.far)
    18 =>
      if (self.random)(3) == 0 {
        self.note(browser, "cancel")
        browser.opening = None
        device.cancel_open()
      }
    _ =>
      if !browser.answers.is_empty() {
        self.receive(browser, (self.random)(browser.answers.length()))
      }
  }
  self.look(browser)
}

///|
fn Simulation::run(self : Simulation, others_edit~ : Bool) -> Unit raise {
  self.forgets = others_edit
  for step in 0..<(50 * self.browsers.length()) {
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
        self.browsers.any(browser => {
          browser.device.documents().any(doc => doc.text == text)
        }),
        msg="\{text} is lost",
      )
    }
  }
}

///|
test "while others only move the documents, every device change reaches the cloud" {
  let mut opened = 0
  for seed in first_seed..<(first_seed + runs) {
    let simulation = Simulation::start(seed, browsers=1)
    let browser = simulation.browsers[0]
    try {
      simulation.run(others_edit=false)
      assert_eq(browser.forks, 0, msg="needless recovery")
      for id in [simulation.id, simulation.far] {
        guard browser.wanted.get(id) is Some(wanted) else { continue }
        guard browser.seen(id) is Some(doc) else {
          fail("\{id.value()} is gone")
        }
        assert_eq(doc.text, wanted)
        if wanted == "large" {
          assert_true(doc.sync is Some(TooLarge))
        } else {
          assert_true(doc.sync is Some(InSync))
          assert_eq(
            simulation.latest(simulation.account, id).unwrap().text,
            Some(wanted),
          )
        }
      }
      opened += browser.opened
    } catch {
      error => fail("seed \{seed}: \{simulation.log.join(", ")}: \{error}")
    }
  }
  assert_true(opened * 4 > runs, msg="only \{opened} opened")
}

///|
test "while others edit too, no typed text is lost and no document gets stuck" {
  for browsers in [1, 2] {
    let mut recoveries = 0
    for seed in first_seed..<(first_seed + runs) {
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
    assert_true(recoveries * 40 > runs, msg="only \{recoveries} recoveries")
  }
}
