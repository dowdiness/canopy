// Tabs of one browser that talk to the same cloud, each by itself, while other
// devices change it too.

///|
/// One document in the cloud.
priv struct Server {
  /// Every revision in order. `None` is deleted.
  texts : Array[String?]
  receipts : Map[OperationId, Double]
}

///|
fn Server::accept(self : Server, operation : Operation) -> DeliveryResult raise {
  if self.receipts.get(operation.id) is Some(revision) {
    return Acknowledged(test_rev(revision))
  }
  let revision = self.texts.length().to_double()
  guard operation.change.base_revision().value() == revision &&
    self.texts.last() is Some(Some(_)) else {
    return RevisionConflict
  }
  self.texts.push(
    match operation.change {
      Save(_, text, _) => Some(text)
      Delete(_) => None
      Create(_, _, ..) | Move(_, _) => fail("not from these tabs")
    },
  )
  self.receipts[operation.id] = revision + 1.0
  Acknowledged(test_rev(revision + 1.0))
}

///|
/// Do what is asked, and give what brings the answer to the tab.
fn Server::answer(
  self : Server,
  request : Request,
  lost~ : Bool,
) -> (() -> Unit raise) raise {
  let revision = test_rev(self.texts.length().to_double())
  let text = self.texts.last().unwrap()
  match request {
    WhoAmI(done) => () => done(Resolved(me, "Alice"))
    List(_, done) => {
      let entry : RemoteEntry = match text {
        Some(text) => Present(one, revision, text, test_time(1.0), path=None)
        None => Deleted(one, revision)
      }
      () => done(if lost { Unavailable } else { Discovered([entry]) })
    }
    Read(_, _, done) => {
      let document : RemoteDocument = match text {
        Some(text) => Present(revision, text, test_time(1.0), path=None)
        None => Deleted(revision)
      }
      () => done(if lost { Unavailable } else { Found(document) })
    }
    Send(_, _, operation, done) => {
      let result = self.accept(operation)
      () => done(if lost { Unavailable } else { result })
    }
    SignOut(_) => fail("nobody signs out")
  }
}

///|
/// Until every tab has what the cloud has.
fn Tabs::exchange(self : Tabs, server : Server) -> Unit raise {
  for _ in 0..<8 {
    for tab in self.tabs {
      for doc in tab.device.documents() {
        if doc.sync is Some(Newer(..)) {
          tab.device.accept_newer(doc.id)
        }
        tab.device.retry_sync(doc.id)
      }
      tab.device.recheck()
    }
    for steps = 0 {
      guard steps < 100 else { fail("the tabs never come to rest") }
      self.settle()
      let mut busy = false
      for tab in self.tabs {
        while !tab.outbox.requests.is_empty() {
          busy = true
          server.answer(tab.outbox.requests.remove(0), lost=false)()
        }
      }
      if !busy {
        break
      }
      continue steps + 1
    }
  }
}

///|
fn synced_tabs() -> Tabs raise {
  Tabs::start(
    Device::disk_with(one, me, "v1"),
    2,
    account=Resolved(me, "Alice"),
  )
}

///|
test "a tab that knows a newer version leaves the change under way as it is" {
  let server = { texts: [Some("v1"), Some("cloud\nv1")], receipts: Map([]), }
  let tabs = synced_tabs()
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  a.device.recheck()
  while !a.outbox.requests.is_empty() {
    server.answer(a.outbox.requests.remove(0), lost=false)()
  }
  guard a.device.documents() is [{ sync: Some(Newer(..)), .. }] else {
    fail("no newer version")
  }
  tabs.type_text(b, one, "v1\nb")
  b.pause()
  assert_eq(tabs.store(b), Done)
  a.hear()
  assert_true(tabs.store(a) is Found(_))
  // The cloud refuses the change, and then the texts are compared.
  assert_true(a.outbox.writes.is_empty())
  tabs.exchange(server)
  assert_eq(server.texts.last(), Some(Some("cloud\nv1\nb")))
  assert_eq(a.texts(), ["cloud\nv1\nb"])
  assert_eq(b.texts(), ["cloud\nv1\nb"])
}

///|
test "a tab whose change was refused goes on from what the other tab learned" {
  let tabs = synced_tabs()
  let a = tabs.tabs[0]
  tabs.type_text(a, one, "v1\na")
  a.pause()
  assert_eq(tabs.store(a), Done)
  guard! take(a.outbox.requests, it => it is Send(_, _, _, _))
    is Send(_, _, _, done)
  done(RevisionConflict)
  let baseline = Baseline::Present(test_rev(2.0), "cloud\nv1", test_time(1.0))
  let theirs = {
    ..Record::on_device(one, "cloud\nv1\na", test_time(1.0)),
    replica: Some({ account: me, baseline, pending: None, }),
  }
  tabs.disk[one.value()] = theirs.encode()
  assert_true(tabs.store(a) is Found(_))
  // Nothing has to be read, and the change goes out on the new version.
  assert_false(
    a.device.documents().any(doc => doc.sync is Some(Offline | Newer(..))),
  )
  assert_eq(tabs.store(a), Done)
  guard! take(a.outbox.requests, it => it is Send(_, _, _, _))
    is Send(_, _, operation, _)
  assert_eq(operation.change.base_revision().value(), 2.0)
}

///|
test "a download that the other tab finished first is over" {
  let tabs = Tabs::start(Map([]), 1, account=Resolved(me, "Alice"))
  let tab = tabs.tabs[0]
  tab.device.recheck()
  let server = { texts: [Some("v1")], receipts: Map([]), }
  while !tab.outbox.requests.is_empty() {
    server.answer(tab.outbox.requests.remove(0), lost=false)()
  }
  tab.device.open(one)
  guard! take(tab.outbox.requests, it => it is Read(_, _, _))
    is Read(_, _, done)
  tabs.disk[one.value()] = Device::disk_with(one, me, "v1")[one.value()]
  tab.hints.push(one)
  tab.hear()
  assert_true(tabs.store(tab) is Found(_))
  done(Unavailable)
  assert_true(tab.device.documents().all(doc => doc.sync is Some(InSync)))
}

///|
test "a text that changes twice at once is told once" {
  let tabs = synced_tabs()
  let b = tabs.tabs[1]
  let server = { texts: [Some("v1"), Some("cloud\nv1")], receipts: Map([]), }
  b.device.recheck()
  while !b.outbox.requests.is_empty() {
    server.answer(b.outbox.requests.remove(0), lost=false)()
  }
  let theirs = { ..Record::decode(tabs.disk[one.value()]), text: "v1\na", }
  b.hints.push(one)
  b.hear()
  let transition = b.device.workspace.apply_response(
    Written(one, Found(Some(theirs))),
    ids=tabs.ids,
  )
  assert_eq(transition.events, [Replaced(one)])
  assert_eq(transition.workspace.doc(one).text(), "cloud\nv1\na")
}

///|
/// What a tab knows of the cloud and what it finds on the device may be of
/// different ages, and requests may be under way in both tabs.
test "tabs and other devices in random order come to one text" {
  let mut conflicts = 0
  for seed in 0..<3000 {
    let state = Ref(seed.reinterpret_as_uint() * 2654435761 + 1)
    let random = (bound : Int32) => {
      state.val = state.val * 1664525 + 1013904223
      ((state.val >> 8) % bound.reinterpret_as_uint()).reinterpret_as_int()
    }
    let deletes = seed % 3 == 0
    let server = { texts: [Some("v1")], receipts: Map([]), }
    let tabs = synced_tabs()
    let answers : Array[Array[() -> Unit raise]] = [[], []]
    let log : Array[String] = []
    let words : Array[String] = []
    for _ in 0..<60 {
      let at = random(2)
      let tab = tabs.tabs[at]
      match random(16) {
        0 | 1 | 2 if tab.text(one) is Some(text) => {
          words.push("w\{words.length()}")
          let text = if random(2) == 0 {
            "\{text}\n\{words.last().unwrap()}"
          } else {
            "\{words.last().unwrap()}\n\{text}"
          }
          log.push("\{at}: type \{text}")
          tabs.type_text(tab, one, text)
        }
        3 | 4 => {
          log.push("\{at}: pause")
          tab.pause()
        }
        5 | 6 if !tab.outbox.writes.is_empty() =>
          log.push("\{at}: write \{Repr(tabs.store(tab, ok=random(8) != 0))}")
        7 | 8 if !tab.hints.is_empty() => {
          log.push("\{at}: hears")
          tab.hear()
        }
        9 | 10 | 11 if !tab.outbox.requests.is_empty() => {
          let request = tab.outbox.requests.remove(
            random(tab.outbox.requests.length()),
          )
          let lost = random(5) == 0
          log.push(
            "\{at}: " +
            (match request {
              Send(_, _, operation, _) => "sends \{Repr(operation.change)}"
              Read(_, _, _) => "reads"
              _ => "asks"
            }) +
            (if lost { ", in vain" } else { "" }),
          )
          answers[at].push(server.answer(request, lost~))
        }
        12 | 13 if !answers[at].is_empty() => {
          log.push("\{at}: an answer")
          answers[at].remove(random(answers[at].length()))()
        }
        14 =>
          if random(2) == 0 {
            log.push("\{at}: recheck")
            tab.device.recheck()
          } else if tab.device
            .documents()
            .iter()
            .any(doc => doc.sync is Some(Newer(..))) {
            log.push("\{at}: accept")
            tab.device.accept_newer(one)
          }
        15 =>
          if deletes && random(6) == 0 {
            log.push("\{at}: delete")
            tab.device.delete(one)
          } else if server.texts.last() is Some(Some(text)) {
            words.push("w\{words.length()}")
            log.push("others add \{words.last().unwrap()}")
            conflicts += 1
            server.texts.push(Some("\{text}\n\{words.last().unwrap()}"))
          }
        _ => ()
      }
    }
    for waiting in answers {
      for answer in waiting {
        answer()
      }
    }
    tabs.exchange(server)
    let cloud = server.texts.last().unwrap()
    for tab in tabs.tabs {
      assert_eq(
        tab.text(one),
        cloud,
        msg="seed \{seed}: a tab and the cloud differ:\n" + log.join("\n"),
      )
      for doc in tab.device.documents() {
        assert_true(
          doc.sync is Some(InSync) && doc.storing is Stored,
          msg="seed \{seed}: \{Repr(doc.sync)}:\n" + log.join("\n"),
        )
      }
    }
    if !deletes {
      let lines = cloud
        .unwrap()
        .split("\n")
        .map(line => line.to_owned())
        .collect()
      for word in words {
        assert_true(
          lines.contains(word),
          msg="seed \{seed}: \{word} is lost:\n" + log.join("\n"),
        )
      }
    }
  }
  assert_true(conflicts > 1000)
}
