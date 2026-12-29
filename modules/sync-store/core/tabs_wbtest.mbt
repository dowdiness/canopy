// Tabs of one browser: several devices of `simulation_device_wbtest.mbt` on one
// disk. A write is one step, as a transaction is. A tab hears of the writes of
// the others late, in any order, or never.

///|
priv struct Tab {
  mut device : Device
  mut outbox : Outbox
  /// What the other tabs said they stored, and this tab has not heard yet.
  hints : Array[DocumentId]
  /// What was stored at some time, on its way to this tab.
  snapshots : Array[Stored]
}

///|
priv struct Tabs {
  disk : Map[String, String]
  ids : IdGen
  tabs : Array[Tab]
  account : AccountResult
  mut clock : Double
}

///|
fn local_disk(id : DocumentId, text : String) -> Map[String, String] {
  Map([(id.value(), Record::on_device(id, text, test_time(1.0)).encode())])
}

///|
fn Tabs::start(
  disk : Map[String, String],
  count : Int32,
  account~ : AccountResult = SignedOut,
) -> Tabs raise {
  let tabs = { disk, ids: test_ids(), tabs: [], account, clock: 100.0, }
  for _ in 0..<count {
    let outbox = Outbox::empty()
    let tab = {
      device: Device::start(disk, tabs.ids, outbox),
      outbox,
      hints: [],
      snapshots: [],
    }
    tabs.tabs.push(tab)
    tabs.sign_in(tab)
  }
  tabs
}

///|
fn Tabs::sign_in(self : Tabs, tab : Tab) -> Unit raise {
  guard! take(tab.outbox.requests, it => it is WhoAmI(_)) is WhoAmI(done)
  done(self.account)
  if self.account is Resolved(_, _) {
    guard! take(tab.outbox.requests, it => it is List(_, _)) is List(_, done)
    done(Discovered([]))
  }
}

///|
/// Close the tab and open it again. What it had not stored is gone.
fn Tabs::reopen(self : Tabs, tab : Tab) -> Unit raise {
  tab.outbox = Outbox::empty()
  tab.hints.clear()
  tab.snapshots.clear()
  tab.device = Device::start(self.disk, self.ids, tab.outbox)
  self.sign_in(tab)
}

///|
fn Tabs::now(self : Tabs) -> ChangeTime {
  self.clock += 1.0
  test_time(self.clock)
}

///|
fn Tabs::type_text(
  self : Tabs,
  tab : Tab,
  id : DocumentId,
  text : String,
) -> Unit {
  tab.device.type_text(id, text, self.now())
}

///|
/// The person pauses, so everything that was typed is to be stored.
fn Tab::pause(self : Tab) -> Unit raise {
  while !self.outbox.timers.is_empty() {
    self.outbox.timers.remove(0)()
  }
}

///|
/// Finish the next write of a tab, and tell the others if it changed something.
fn Tabs::store(self : Tabs, tab : Tab, ok~ : Bool = true) -> WriteResult raise {
  guard !tab.outbox.writes.is_empty() else { fail("nothing is written") }
  let write = tab.outbox.writes.remove(0)
  let result = write.finish(self.disk, ok~)
  if result is Done && write.value != write.expected {
    for other in self.tabs {
      if !physical_equal(other, tab) {
        other.hints.push(DocumentId::parse(write.key))
      }
    }
  }
  (write.done)(result)
  result
}

///|
fn Tab::hear(self : Tab) -> Unit {
  self.device.respond(ChangedElsewhere(self.hints.remove(0)))
}

///|
fn Tabs::snapshot(self : Tabs) -> Stored raise {
  let records = []
  for _, stored in self.disk {
    records.push(Record::decode(stored))
  }
  { records, unreadable: {}, }
}

///|
/// The tab is shown again: it reads everything, and gets it at once.
fn Tabs::show(self : Tabs, tab : Tab) -> Unit raise {
  tab.device.apply(tab.device.workspace.reread())
  tab.outbox.rereads.remove(0)(Some(self.snapshot()))
}

///|
/// Until nothing is under way: every write works, every hint arrives.
fn Tabs::settle(self : Tabs) -> Unit raise {
  for round in 0..<200 {
    let mut busy = false
    for tab in self.tabs {
      for doc in tab.device.documents() {
        if doc.storing is WriteFailed {
          tab.device.retry_save(doc.id)
        }
      }
      while !tab.outbox.timers.is_empty() ||
            !tab.outbox.writes.is_empty() ||
            !tab.hints.is_empty() {
        busy = true
        tab.pause()
        if !tab.outbox.writes.is_empty() {
          ignore(self.store(tab))
        }
        if !tab.hints.is_empty() {
          tab.hear()
        }
      }
    }
    if !busy {
      return
    }
    assert_true(round < 199, msg="the tabs never come to rest")
  }
}

///|
fn Tab::text(self : Tab, id : DocumentId) -> String? {
  self.device
  .documents()
  .iter()
  .find_first(doc => doc.id == id && !doc.deleting)
  .map(doc => doc.text)
}

///|
/// The texts that the tab shows, in order.
fn Tab::texts(self : Tab) -> Array[String] {
  let texts = self.device
    .documents()
    .filter(doc => !doc.deleting)
    .map(doc => doc.text)
  texts.sort()
  texts
}

///|
fn Tab::all_stored(self : Tab) -> Bool {
  self.device.documents().iter().all(doc => doc.storing is Stored)
}

///|
fn Tabs::stored_texts(self : Tabs) -> Array[String] raise {
  let texts = self.snapshot().records.map(record => record.text)
  texts.sort()
  texts
}

///|
fn record(text : String, deleting~ : Bool = false) -> Record? {
  Some({ ..Record::on_device(one, text, test_time(1.0)), deleting, })
}

///|
fn deleted(record : Record?) -> Record? {
  record.map(record => { ..record, deleting: true, })
}

///|
test "three records decide what the document is now" {
  let synced = (text, revision, pending) => {
    let baseline = Baseline::Present(test_rev(revision), "v1", test_time(1.0))
    Some({
      ..Record::on_device(one, text, test_time(1.0)),
      replica: Some({ account: me, baseline, pending, }),
    })
  }
  let v1 = record("v1")
  for
    case in [
      // Nothing was done here: the other tab typed, deleted, or did the same.
      (v1, v1, record("v1 a"), record("v1 a")),
      (v1, v1, None, None),
      (v1, record("v1 a"), record("v1 a"), record("v1 a")),
      (v1, None, None, None),
      (None, None, record("new"), record("new")),
      // Both typed, into different lines and into the same one.
      (v1, record("v1\nb"), record("a\nv1"), record("a\nv1\nb")),
      (v1, record("v1 b"), record("v1 a"), record("v1 b")),
      // Typed on one side, deleted on the other.
      (v1, record("v1 b"), None, record("v1 b")),
      (
        synced("v1", 1.0, None),
        synced("v1 b", 1.0, None),
        deleted(synced("v1", 1.0, None)),
        synced("v1 b", 1.0, None),
      ),
      (v1, deleted(v1), record("v1 a"), record("v1 a")),
    ] {
    let (base, mine, theirs, expected) = case
    assert_eq(reconcile(base, mine, theirs), expected)
  }
  // While the other tab only learned something about the cloud, what was done
  // here stays. The operation that this tab decided on is not stored, so it is
  // none.
  let operation : Operation = {
    id: (test_ids().operation_id)(),
    change: Save(
      Baseline::Present(test_rev(1.0), "v1", test_time(1.0)).next_base_revision(),
      "v1 b",
      test_time(1.0),
    ),
  }
  let base = synced("v1", 1.0, None)
  let theirs = synced("v1", 2.0, None)
  assert_eq(
    reconcile(base, synced("v1 b", 1.0, Some(operation)), theirs),
    synced("v1 b", 2.0, None),
  )
  assert_eq(reconcile(base, deleted(base), theirs), deleted(theirs))
  // Only this tab gave the document to an account.
  let linked = Some({
    ..v1.unwrap(),
    replica: Some({ account: me, baseline: Missing, pending: None, }),
  })
  guard! reconcile(v1, linked, record("v1 a")) is Some(both)
  assert_eq(both.text, "v1 a")
  assert_eq(both.replica, linked.unwrap().replica)
}

///|
test "tabs that take turns keep one document" {
  let tabs = Tabs::start(local_disk(one, "v1"), 2)
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  tabs.type_text(a, one, "v1 a")
  a.pause()
  assert_eq(tabs.store(a), Done)
  // The other tab looks, with a write that changes nothing, and follows.
  b.hear()
  assert_eq(b.text(one), Some("v1"))
  assert_true(tabs.store(b) is Found(_))
  assert_eq(b.text(one), Some("v1 a"))
  assert_true(b.outbox.writes.is_empty())
  tabs.type_text(b, one, "v1 a b")
  b.pause()
  assert_eq(tabs.store(b), Done)
  a.hear()
  assert_true(tabs.store(a) is Found(_))
  tabs.type_text(a, one, "v1 a b c")
  tabs.settle()
  assert_eq(tabs.stored_texts(), ["v1 a b c"])
  assert_eq(a.texts(), ["v1 a b c"])
  assert_eq(b.texts(), ["v1 a b c"])
}

///|
test "a tab that has not heard of the other keeps the lines of both" {
  let tabs = Tabs::start(local_disk(one, "v1"), 2)
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  tabs.type_text(a, one, "a\nv1")
  a.pause()
  assert_eq(tabs.store(a), Done)
  tabs.type_text(b, one, "v1\nb")
  b.pause()
  // The person goes on before the write has an answer.
  tabs.type_text(b, one, "v1\nb more")
  // The write finds the text of the other tab and leaves it.
  assert_true(tabs.store(b) is Found(_))
  assert_eq(tabs.stored_texts(), ["a\nv1"])
  assert_eq(b.texts(), ["a\nv1\nb more"])
  tabs.settle()
  assert_eq(tabs.stored_texts(), ["a\nv1\nb more"])
  assert_eq(a.texts(), ["a\nv1\nb more"])
  assert_true(a.all_stored() && b.all_stored())
}

///|
test "a deletion takes the document from the other tab" {
  let tabs = Tabs::start(local_disk(one, "v1"), 2)
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  a.device.delete(one)
  assert_eq(tabs.store(a), Done)
  b.hear()
  assert_eq(tabs.store(b), Found(None))
  assert_eq(b.texts(), [])
  assert_true(b.outbox.news.any(news => news is Deleted(_)))
  assert_eq(tabs.stored_texts(), [])
}

///|
test "a document that the other tab deleted stays when text is typed into it" {
  let tabs = Tabs::start(local_disk(one, "v1"), 2)
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  a.device.delete(one)
  assert_eq(tabs.store(a), Done)
  tabs.type_text(b, one, "v1 b")
  b.pause()
  assert_eq(tabs.store(b), Found(None))
  assert_eq(b.text(one), Some("v1 b"))
  tabs.settle()
  assert_eq(tabs.stored_texts(), ["v1 b"])
  assert_eq(a.texts(), ["v1 b"])
}

///|
test "a document that the other tab edited is not deleted" {
  let tabs = Tabs::start(local_disk(one, "v1"), 2)
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  tabs.type_text(a, one, "v1 a")
  a.pause()
  assert_eq(tabs.store(a), Done)
  b.device.delete(one)
  assert_true(tabs.store(b) is Found(_))
  assert_true(b.outbox.news.any(news => news is NotRemoved(_)))
  assert_eq(b.texts(), ["v1 a"])
  tabs.settle()
  assert_eq(tabs.stored_texts(), ["v1 a"])
}

///|
test "a tab looks only between its writes, so nothing old is taken for new" {
  let tabs = Tabs::start(local_disk(one, "v1"), 2)
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  // What was stored before this tab wrote is on its way to it.
  let old = tabs.snapshot()
  tabs.type_text(a, one, "v1 a")
  a.pause()
  // The other tab says something while the write is under way: no second write.
  a.hints.push(one)
  a.hear()
  assert_eq(a.outbox.writes.length(), 1)
  assert_eq(tabs.store(a), Done)
  // Then it looks, and finds what it wrote.
  assert_eq(a.outbox.writes.length(), 1)
  assert_eq(tabs.store(a), Done)
  // The old reading only makes it look once more.
  a.device.respond(Reread(Some(old)))
  assert_eq(a.text(one), Some("v1 a"))
  assert_eq(tabs.store(a), Done)
  assert_eq(a.text(one), Some("v1 a"))
  assert_true(a.outbox.writes.is_empty())
  assert_eq(tabs.stored_texts(), ["v1 a"])
  ignore(b)
}

///|
test "a tab that is shown again finds what it did not hear of" {
  let tabs = Tabs::start(local_disk(one, "v1"), 2)
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  tabs.type_text(a, one, "v1 a")
  a.device.create(two, "new", tabs.now())
  a.pause()
  assert_eq(tabs.store(a), Done)
  assert_eq(tabs.store(a), Done)
  b.hints.clear()
  tabs.show(b)
  assert_eq(b.outbox.writes.length(), 2)
  tabs.settle()
  assert_eq(b.texts(), ["new", "v1 a"])
}

///|
test "two tabs send the one operation that is stored" {
  let tabs = Tabs::start(
    Device::disk_with(one, me, "v1"),
    2,
    account=Resolved(me, "Alice"),
  )
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  let send = (tab : Tab) => {
    guard! take(tab.outbox.requests, it => it is Send(_, _, _, _))
      is Send(_, _, operation, done)
    (operation, done)
  }
  tabs.type_text(a, one, "a")
  a.pause()
  assert_eq(tabs.store(a), Done)
  // The other tab typed too, and decided on an operation of its own.
  tabs.type_text(b, one, "b")
  b.pause()
  assert_true(tabs.store(b) is Found(_))
  // It stores its line, and sends the operation that is stored.
  assert_eq(tabs.store(b), Done)
  let (sent_a, answer_a) = send(a)
  let (sent_b, answer_b) = send(b)
  assert_eq(sent_b, sent_a)
  assert_true(sent_a.change is Save(_, "a", _))
  answer_a(Acknowledged(test_rev(2.0)))
  answer_b(Acknowledged(test_rev(2.0)))
  tabs.settle()
  assert_eq(tabs.stored_texts(), ["b"])
  assert_eq(a.texts(), ["b"])
  assert_eq(b.texts(), ["b"])
  // Until both have heard everything, a tab may send an operation again.
  let sent : Map[OperationId, Double] = Map([])
  for _ in 0..<4 {
    for tab in tabs.tabs {
      while tab.outbox.requests.any(it => it is Send(_, _, _, _)) {
        let (operation, answer) = send(tab)
        let revision = operation.change.base_revision().value() + 1.0
        sent[operation.id] = revision
        answer(Acknowledged(test_rev(revision)))
      }
    }
    tabs.settle()
  }
  // The line of the second tab reached the cloud once.
  assert_eq(sent.values().filter(revision => revision == 3.0).count(), 1)
  assert_true(sent.values().all(revision => revision <= 3.0))
  for tab in tabs.tabs {
    assert_false(tab.outbox.requests.any(it => it is Send(_, _, _, _)))
    assert_true(
      tab.device.documents().iter().all(doc => doc.sync is Some(InSync)),
    )
  }
}

///|
/// Every tab talks to the cloud by itself, and both come to the same text.
test "a conflict with the cloud leaves one document in every tab" {
  for together in [false, true] {
    let tabs = Tabs::start(
      Device::disk_with(one, me, "v1"),
      2,
      account=Resolved(me, "Alice"),
    )
    let (a, b) = (tabs.tabs[0], tabs.tabs[1])
    tabs.type_text(a, one, "v1\na")
    a.pause()
    assert_eq(tabs.store(a), Done)
    b.hear()
    assert_true(tabs.store(b) is Found(_))
    // Somebody else changed the document in the cloud meanwhile.
    for tab in tabs.tabs {
      guard! take(tab.outbox.requests, it => it is Send(_, _, _, _))
        is Send(_, _, _, done)
      done(RevisionConflict)
    }
    tabs.settle()
    for tab in tabs.tabs {
      while tab.outbox.requests.any(it => it is Read(_, _, _)) {
        guard! take(tab.outbox.requests, it => it is Read(_, _, _))
          is Read(_, _, done)
        done(found(2.0, "cloud\nv1"))
      }
      if !together {
        tabs.settle()
      }
    }
    tabs.settle()
    assert_eq(tabs.stored_texts(), ["cloud\nv1\na"])
    assert_eq(a.texts(), ["cloud\nv1\na"])
    assert_eq(b.texts(), ["cloud\nv1\na"])
  }
}

///|
/// Typing, pauses, writes that work or fail, hints that arrive late or never,
/// old readings, deletions, new documents and tabs that close, in random order.
/// Every word is a line of its own, so it is lost if no stored document has it.
test "tabs in random order lose no word that a tab showed as stored" {
  let mut merged = 0
  for seed in 0..<2000 {
    let state = Ref(seed.reinterpret_as_uint() * 2654435761 + 1)
    let random = (bound : Int32) => {
      state.val = state.val * 1664525 + 1013904223
      ((state.val >> 8) % bound.reinterpret_as_uint()).reinterpret_as_int()
    }
    let tabs = Tabs::start(local_disk(one, "v1"), 3)
    let log : Array[String] = []
    // Words that a tab showed as stored, and no deletion took.
    let owed : Array[String] = []
    let released : Array[String] = []
    // By tab, the words typed into it since it opened.
    let typed : Array[Array[String]] = [[], [], []]
    let mut words = 0
    let words_of = (text : String) => {
      text.split("\n").map(word => word.to_owned()).collect()
    }
    for step in 0..<80 {
      let at = random(tabs.tabs.length())
      let tab = tabs.tabs[at]
      let documents = tab.device.documents().filter(doc => !doc.deleting)
      match random(16) {
        0 | 1 | 2 | 3 if !documents.is_empty() => {
          let doc = documents[random(documents.length())]
          words += 1
          let text = "\{doc.text}\nw\{words}"
          log.push("\{at}: type \{text}")
          typed[at].push("w\{words}")
          tabs.type_text(tab, doc.id, text)
        }
        4 | 5 if !tab.outbox.timers.is_empty() => {
          log.push("\{at}: pause")
          tab.pause()
        }
        6 | 7 | 8 if !tab.outbox.writes.is_empty() => {
          let ok = random(8) != 0
          let id = DocumentId::parse(tab.outbox.writes[0].key)
          let mine = tab.text(id)
          let result = tabs.store(tab, ok~)
          if result is Found(Some(theirs)) &&
            tab.text(id) is Some(text) &&
            text != theirs.text &&
            Some(text) != mine {
            merged += 1
          }
          log.push(
            match result {
              Done => "\{at}: write"
              Found(_) => "\{at}: write finds something else"
              Failed => "\{at}: write fails"
            },
          )
        }
        9 | 10 if !tab.hints.is_empty() =>
          if random(4) == 0 {
            log.push("\{at}: a hint is lost")
            ignore(tab.hints.remove(0))
          } else {
            log.push("\{at}: hears")
            tab.hear()
          }
        11 => tab.snapshots.push(tabs.snapshot())
        12 if !tab.snapshots.is_empty() => {
          log.push("\{at}: gets a reading")
          tab.device.respond(Reread(Some(tab.snapshots.remove(0))))
        }
        13 if !documents.is_empty() && random(3) == 0 => {
          let doc = documents[random(documents.length())]
          log.push("\{at}: delete \{doc.text}")
          for word in words_of(doc.text) {
            released.push(word)
          }
          tab.device.delete(doc.id)
        }
        14 if random(3) == 0 => {
          words += 1
          log.push("\{at}: new w\{words}")
          typed[at].push("w\{words}")
          tab.device.create((tabs.ids.document_id)(), "w\{words}", tabs.now())
        }
        15 if random(3) == 0 => {
          log.push("\{at}: close and open")
          typed[at].clear()
          tabs.reopen(tab)
        }
        _ => ()
      }
      for tab in tabs.tabs {
        for doc in tab.device.documents() {
          if doc.storing is Stored && !doc.deleting {
            for word in words_of(doc.text) {
              if !owed.contains(word) {
                owed.push(word)
              }
            }
          }
        }
      }
      let stored = tabs.stored_texts().map(words_of).flatten()
      for word in owed {
        assert_true(
          stored.contains(word) || released.contains(word),
          msg="seed \{seed} step \{step} loses \{word}:\n" + log.join("\n"),
        )
      }
    }
    tabs.settle()
    for tab in tabs.tabs {
      tabs.show(tab)
    }
    tabs.settle()
    // Whatever was typed into a tab that stayed open is stored in the end.
    let stored = tabs.stored_texts().map(words_of).flatten()
    for word in typed.flatten() {
      assert_true(
        stored.contains(word) || released.contains(word),
        msg="seed \{seed}: \{word} was typed and is not stored:\n" +
          log.join("\n"),
      )
    }
    for tab in tabs.tabs {
      assert_true(tab.all_stored(), msg="seed \{seed}: not stored")
      assert_eq(
        tab.texts(),
        tabs.stored_texts(),
        msg="seed \{seed}: a tab shows something else than is stored:\n" +
          log.join("\n"),
      )
    }
  }
  // The random order makes tabs merge, or it tests nothing.
  assert_true(merged > 100, msg="only \{merged} merged")
}
