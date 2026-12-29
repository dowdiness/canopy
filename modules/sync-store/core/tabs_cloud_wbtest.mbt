// Tabs of one browser that talk to the same cloud, each by itself, while other
// devices change it too.

///|
priv struct Server {
  /// Every revision in order. `None` is deleted.
  documents : Map[(AccountId, DocumentId), Array[String?]]
  receipts : Map[OperationId, Double]
  /// Who the server takes the browser for. All its tabs are one browser.
  mut signed_in : AccountId?
}

///|
let other : AccountId = test_account("user-2")

///|
/// One document, whose latest revision is the last of these texts.
fn Server::with_texts(texts : Array[String]) -> Server {
  {
    documents: Map([((me, one), texts.map(text => Some(text)))]),
    receipts: Map([]),
    signed_in: Some(me),
  }
}

///|
fn Server::text(self : Server, account : AccountId, id : DocumentId) -> String? {
  self.documents
  .get((account, id))
  .bind(revisions => revisions.last())
  .unwrap_or(None)
}

///|
fn Server::accept(
  self : Server,
  account : AccountId,
  id : DocumentId,
  operation : Operation,
) -> DeliveryResult raise {
  if self.receipts.get(operation.id) is Some(revision) {
    return Acknowledged(test_rev(revision))
  }
  let revisions = self.documents.get_or_init((account, id), () => [])
  let base = operation.change.base_revision().value()
  guard base == revisions.length().to_double() &&
    !(revisions.last() is Some(None)) else {
    return RevisionConflict
  }
  revisions.push(
    match operation.change {
      Create(text, _, ..) | Save(_, text, _) => Some(text)
      Delete(_) => None
      Move(_, _) => fail("tabs do not move documents")
    },
  )
  self.receipts[operation.id] = base + 1.0
  Acknowledged(test_rev(base + 1.0))
}

///|
fn Server::document(
  self : Server,
  account : AccountId,
  id : DocumentId,
) -> RemoteDocument {
  match self.documents.get((account, id)) {
    None | Some([]) => Missing
    Some([.., text] as revisions) => {
      let revision = test_rev(revisions.length().to_double())
      match text {
        Some(text) => Present(revision, text, test_time(1.0), path=None)
        None => Deleted(revision)
      }
    }
  }
}

///|
/// Do what is asked, and give what brings the answer to the tab.
fn Server::answer(
  self : Server,
  request : Request,
  lost~ : Bool,
) -> (() -> Unit raise) raise {
  match request {
    WhoAmI(done) => {
      let result : AccountResult = match self.signed_in {
        _ if lost => AccountUnavailable
        Some(account) => Resolved(account, "Alice")
        None => SignedOut
      }
      () => done(result)
    }
    SignOut(done) => {
      if !lost {
        self.signed_in = None
      }
      () => done(!lost)
    }
    List(account, done) => {
      let entries : Array[RemoteEntry] = []
      for key in self.documents.keys() {
        guard key.0 == account else { continue }
        match self.document(account, key.1) {
          Present(revision, text, time, path~) =>
            entries.push(Present(key.1, revision, text, time, path~))
          Deleted(revision) => entries.push(Deleted(key.1, revision))
          Missing => ()
        }
      }
      let result : DiscoveryResult = if lost {
        Unavailable
      } else if self.signed_in != Some(account) {
        AccountChanged
      } else {
        Discovered(entries)
      }
      () => done(result)
    }
    Read(account, id, done) => {
      let result : RemoteResult = if lost {
        Unavailable
      } else if self.signed_in != Some(account) {
        AccountChanged
      } else {
        Found(self.document(account, id))
      }
      () => done(result)
    }
    Send(account, id, operation, done) => {
      let result : DeliveryResult = if self.signed_in != Some(account) {
        AccountChanged
      } else {
        self.accept(account, id, operation)
      }
      () => done(if lost { Unavailable } else { result })
    }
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
  let server = Server::with_texts(["v1", "cloud\nv1"])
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
  assert_eq(server.text(me, one), Some("cloud\nv1\nb"))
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
  let server = Server::with_texts(["v1"])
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
  let server = Server::with_texts(["v1", "cloud\nv1"])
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
/// Answer what the tab asks now and what follows from the answers.
fn Server::serve(self : Server, tab : Tab) -> Unit raise {
  while !tab.outbox.requests.is_empty() {
    self.answer(tab.outbox.requests.remove(0), lost=false)()
  }
}

///|
test "what a tab took from the cloud is not taken twice when it finds a write" {
  // The tab typed before it took the new version over.
  let server = Server::with_texts(["v1", "v1\nphone"])
  let tabs = synced_tabs()
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  tabs.type_text(b, one, "v1\nb")
  b.device.recheck()
  server.serve(b)
  tabs.type_text(a, one, "a\nv1")
  a.pause()
  assert_eq(tabs.store(a), Done)
  b.pause()
  assert_eq(b.text(one), Some("v1\nphone\nb"))
  assert_true(tabs.store(b) is Found(_))
  assert_eq(b.text(one), Some("a\nv1\nb"))
  tabs.exchange(server)
  assert_eq(server.text(me, one), Some("a\nv1\nphone\nb"))
}

///|
test "a version that the person accepted is not taken twice either" {
  // The write of the other tab is found after the click, or was under way.
  for hears_first in [false, true] {
    let server = Server::with_texts(["v1", "v1\nphone"])
    let tabs = synced_tabs()
    let (a, b) = (tabs.tabs[0], tabs.tabs[1])
    a.device.recheck()
    server.serve(a)
    tabs.type_text(b, one, "v1\nb")
    b.pause()
    assert_eq(tabs.store(b), Done)
    if hears_first {
      a.hear()
    }
    a.device.accept_newer(one)
    assert_eq(a.text(one), Some("v1\nphone"))
    tabs.exchange(server)
    assert_eq(server.text(me, one), Some("v1\nphone\nb"))
  }
}

///|
test "a version that the person accepts during a write is not taken twice" {
  let server = Server::with_texts(["v1", "v1\nphone"])
  let tabs = synced_tabs()
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  a.device.recheck()
  server.serve(a)
  a.device.respond(ChangedElsewhere(one))
  a.device.accept_newer(one)
  assert_eq(tabs.store(a), Done)
  tabs.type_text(b, one, "v1\nb")
  b.pause()
  assert_eq(tabs.store(b), Done)
  assert_true(tabs.store(a) is Found(_))
  tabs.exchange(server)
  assert_eq(server.text(me, one), Some("v1\nphone\nb"))
}

///|
test "text that goes on in a document deleted elsewhere takes the cloud once" {
  let server = Server::with_texts(["v1", "v1\nphone"])
  let tabs = synced_tabs()
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  tabs.type_text(b, one, "b\nv1")
  b.device.recheck()
  server.serve(b)
  a.device.delete(one)
  assert_eq(tabs.store(a), Done)
  b.pause()
  assert_eq(b.text(one), Some("b\nv1\nphone"))
  assert_true(tabs.store(b) is Found(_))
  tabs.exchange(server)
  assert_eq(server.text(me, one), Some("b\nv1\nphone"))
}

///|
test "two tabs that download different versions have one text" {
  for typed in [false, true] {
    let server = Server::with_texts(["v1"])
    server.documents[(me, two)] = [Some("far\nline")]
    let tabs = synced_tabs()
    let (a, b) = (tabs.tabs[0], tabs.tabs[1])
    a.device.recheck()
    server.serve(a)
    a.device.open(two)
    server.serve(a)
    server.documents[(me, two)].push(Some("far\nline\nphone"))
    b.device.recheck()
    server.serve(b)
    b.device.open(two)
    server.serve(b)
    if typed {
      tabs.type_text(b, two, "b\nfar\nline\nphone")
    }
    tabs.exchange(server)
    let expected = if typed {
      "b\nfar\nline\nphone"
    } else {
      "far\nline\nphone"
    }
    assert_eq(server.text(me, two), Some(expected))
    assert_eq(a.text(two), Some(expected))
    assert_eq(b.text(two), Some(expected))
  }
}

///|
test "two tabs that write into a deleted document keep its lines once" {
  let tabs = Tabs::start(local_disk(one, "v1"), 3)
  let (a, b, c) = (tabs.tabs[0], tabs.tabs[1], tabs.tabs[2])
  c.device.delete(one)
  assert_eq(tabs.store(c), Done)
  for typed in [(a, "a\nv1"), (b, "v1\nb")] {
    tabs.type_text(typed.0, one, typed.1)
    typed.0.pause()
    assert_eq(tabs.store(typed.0), Found(None))
  }
  tabs.settle()
  assert_eq(tabs.stored_texts(), ["a\nv1\nb"])
}

///|
test "a document that stayed after a deletion can be given to an account" {
  let server = Server::with_texts([])
  server.documents.clear()
  let tabs = Tabs::start(
    local_disk(one, "v1"),
    2,
    account=Resolved(me, "Alice"),
  )
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  tabs.type_text(b, one, "v1 b")
  a.device.delete(one)
  assert_eq(tabs.store(a), Done)
  b.pause()
  assert_eq(tabs.store(b), Found(None))
  assert_eq(tabs.store(b), Done)
  // Only this tab is still open.
  ignore(tabs.tabs.remove(0))
  b.device.link_to_account(one)
  for _ in 0..<4 {
    tabs.settle()
    server.serve(b)
  }
  assert_eq(server.text(me, one), Some("v1 b"))
}

///|
test "a deletion that was not sent yet is not sent when text is typed" {
  let server = Server::with_texts(["v1"])
  let tabs = synced_tabs()
  let (a, b) = (tabs.tabs[0], tabs.tabs[1])
  tabs.type_text(b, one, "v1\nb")
  a.device.delete(one)
  assert_eq(tabs.store(a), Done)
  // The deletion has not reached the server.
  a.outbox.requests.clear()
  b.pause()
  assert_true(tabs.store(b) is Found(_))
  tabs.exchange(server)
  assert_eq(server.documents[(me, one)], [Some("v1"), Some("v1\nb")])
}

///|
/// Everything at rest, and the same in every tab, on the device and in the cloud.
fn Tabs::check_at_rest(
  self : Tabs,
  server : Server,
  account : AccountId,
  why : () -> String,
) -> Unit raise {
  server.signed_in = Some(account)
  self.settle()
  // The person comes back to every tab, which finds what it did not hear of.
  for tab in self.tabs {
    self.show(tab)
  }
  self.exchange(server)
  let stored = self.snapshot().records
  for tab in self.tabs {
    let docs = tab.device.documents()
    assert_eq(
      docs.length(),
      stored.length(),
      msg="not all are stored:\n" + why(),
    )
    for doc in docs {
      let record = stored.iter().find_first(record => record.id == doc.id)
      assert_eq(record.map(record => record.text), Some(doc.text), msg=why())
      // Every line was written once.
      let lines = doc.text.split("\n").collect()
      assert_eq(@set.Set(lines).length(), lines.length(), msg=doc.text + why())
      assert_true(doc.storing is Stored, msg="not stored:\n" + why())
      guard doc.visible else { continue }
      assert_false(doc.deleting, msg="a deletion gets stuck:\n" + why())
      guard doc.sync is Some(sync) else { continue }
      assert_true(sync is InSync, msg="\{Repr(sync)}:\n" + why())
      assert_eq(server.text(account, doc.id), Some(doc.text), msg=why())
    }
  }
}

///|
/// What a tab knows of the cloud and what it finds on the device may be of
/// different ages, and requests may be under way in both tabs. Tabs close, and
/// the person signs out, or in as somebody else.
test "tabs and other devices in random order come to one text" {
  // How often something happened, or the test says nothing.
  let mut others = 0
  let mut merged = 0
  let mut switched = 0
  let mut linked = 0
  for seed in 0..<1500 {
    let state = Ref(seed.reinterpret_as_uint() * 2654435761 + 1)
    let random = (bound : Int32) => {
      state.val = state.val * 1664525 + 1013904223
      ((state.val >> 8) % bound.reinterpret_as_uint()).reinterpret_as_int()
    }
    let deletes = seed % 3 == 0
    let accounts = seed % 2 == 0
    let server = Server::with_texts(["v1"])
    server.documents[(me, two)] = [Some("far")]
    let tabs = synced_tabs()
    let answers : Array[Array[() -> Unit raise]] = [[], []]
    let log : Array[String] = []
    let why = () => "seed \{seed}:\n" + log.join("\n")
    let mut count = 0
    let word = () => {
      count += 1
      "w\{count}"
    }
    // Words that were stored somewhere: here or in the cloud.
    let owed : @set.Set[String] = @set.Set([])
    let kept = () => {
      let texts = tabs.stored_texts()
      for revisions in server.documents.values() {
        texts.append(revisions.filter_map(text => text))
      }
      texts
      .map(text => text.split("\n").map(line => line.to_owned()).collect())
      .flatten()
    }
    for _ in 0..<80 {
      let at = random(2)
      let tab = tabs.tabs[at]
      let seen = tab.device
        .documents()
        .filter(doc => doc.visible && !doc.deleting)
      match random(20) {
        0 | 1 | 2 if !seen.is_empty() => {
          let doc = seen[random(seen.length())]
          let text = if random(2) == 0 {
            "\{doc.text}\n\{word()}"
          } else {
            "\{word()}\n\{doc.text}"
          }
          log.push("\{at}: type into \{doc.id.value()} \{Repr(text)}")
          tabs.type_text(tab, doc.id, text)
        }
        3 | 4 => {
          log.push("\{at}: pause")
          tab.pause()
        }
        5 | 6 | 7 if !tab.outbox.writes.is_empty() => {
          let result = tabs.store(tab, ok=random(8) != 0)
          if result is Found(_) {
            merged += 1
          }
          log.push("\{at}: write \{Repr(result)}")
        }
        8 | 9 if !tab.hints.is_empty() =>
          if random(5) == 0 {
            log.push("\{at}: a hint is lost")
            ignore(tab.hints.remove(0))
          } else {
            log.push("\{at}: hears")
            tab.hear()
          }
        10 | 11 | 12 if !tab.outbox.requests.is_empty() => {
          let request = tab.outbox.requests.remove(
            random(tab.outbox.requests.length()),
          )
          let lost = random(5) == 0
          log.push(
            "\{at}: " +
            (match request {
              Send(_, id, operation, _) =>
                "sends \{id.value()} \{Repr(operation.change)}"
              Read(_, id, _) => "reads \{id.value()}"
              List(_, _) => "lists"
              WhoAmI(_) => "asks who"
              SignOut(_) => "signs out"
            }) +
            (if lost { ", in vain" } else { "" }),
          )
          answers[at].push(server.answer(request, lost~))
        }
        13 | 14 if !answers[at].is_empty() => {
          log.push("\{at}: an answer")
          answers[at].remove(random(answers[at].length()))()
        }
        15 =>
          match random(3) {
            0 => {
              log.push("\{at}: recheck")
              tab.device.recheck()
            }
            1 =>
              for doc in seen {
                if doc.sync is Some(Newer(..)) {
                  log.push("\{at}: accept \{doc.id.value()}")
                  tab.device.accept_newer(doc.id)
                }
              }
            _ => {
              log.push("\{at}: open the far one")
              tab.device.open(two)
            }
          }
        16 =>
          if deletes && random(4) == 0 && !seen.is_empty() {
            let id = seen[random(seen.length())].id
            log.push("\{at}: delete \{id.value()}")
            tab.device.delete(id)
          } else {
            let id = if random(2) == 0 { one } else { two }
            if server.text(me, id) is Some(text) {
              let text = "\{text}\n\{word()}"
              log.push("others change \{id.value()} to \{Repr(text)}")
              others += 1
              server.documents[(me, id)].push(Some(text))
            }
          }
        17 if random(3) == 0 => {
          log.push("\{at}: close and open")
          answers[at].clear()
          tab.hints.clear()
          tab.outbox = Outbox::empty()
          tab.device = Device::start(tabs.disk, tabs.ids, tab.outbox)
        }
        18 if random(2) == 0 => {
          let id = (tabs.ids.document_id)()
          log.push("\{at}: new \{id.value()}")
          tab.device.create(id, word(), tabs.now())
        }
        18 =>
          for doc in seen {
            if doc.sync is None {
              log.push("\{at}: sync \{doc.id.value()}")
              linked += 1
              tab.device.link_to_account(doc.id)
            }
          }
        19 if accounts && random(3) == 0 =>
          if random(2) == 0 {
            log.push("\{at}: sign out")
            tab.device.sign_out()
          } else {
            switched += 1
            server.signed_in = Some(if random(2) == 0 { me } else { other })
            log.push("signed in as \{Repr(server.signed_in)}")
          }
        _ => ()
      }
      for word in kept() {
        owed.insert(word)
      }
    }
    for waiting in answers {
      for answer in waiting {
        answer()
      }
    }
    tabs.check_at_rest(server, me, why)
    tabs.check_at_rest(server, other, why)
    if !deletes {
      let latest : Array[String] = tabs.stored_texts()
      for key in server.documents.keys() {
        if server.text(key.0, key.1) is Some(text) {
          latest.push(text)
        }
      }
      let lines = latest
        .map(text => text.split("\n").map(line => line.to_owned()).collect())
        .flatten()
      for word in owed {
        assert_true(lines.contains(word), msg="\{word} is lost, " + why())
      }
    }
  }
  for happened in [others, merged, switched, linked] {
    assert_true(happened > 300, msg="only \{happened}")
  }
}
