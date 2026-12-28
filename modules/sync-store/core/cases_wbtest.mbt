// Orders of events that random runs meet rarely or never, step by step. Document 1
// is on the device at revision 1, document 2 only in the cloud.

///|
priv struct Scene {
  mut device : Device
  mut outbox : Outbox
  disk : Map[String, String]
  ids : IdGen
}

///|
let me : AccountId = test_account("user-1")

///|
let one : DocumentId = test_id("1")

///|
let two : DocumentId = test_id("2")

///|
/// Signed in, with these revisions in the list and nothing under way.
fn Scene::start(first : Double, second : Double) -> Scene raise {
  let outbox = Outbox::empty()
  let ids = test_ids()
  let disk = Device::disk_with(one, me, "v1")
  let scene = { device: Device::start(disk, ids, outbox), outbox, disk, ids, }
  scene.account(Resolved(me, "Alice"))
  scene.list(first, second)
  scene
}

///|
fn[T] take(from : Array[T], found : (T) -> Bool) -> T raise {
  guard from.search_by(found) is Some(at) else { fail("it is not asked for") }
  from.remove(at)
}

///|
fn Scene::account(self : Scene, result : AccountResult) -> Unit raise {
  guard! take(self.outbox.requests, it => it is WhoAmI(_)) is WhoAmI(done)
  done(result)
}

///|
fn Scene::list(self : Scene, first : Double, second : Double) -> Unit raise {
  guard! take(self.outbox.requests, it => it is List(_, _)) is List(_, done)
  let entry = (id, revision) => {
    RemoteEntry::Present(
      id,
      test_rev(revision),
      "lead",
      test_time(1.0),
      path=None,
    )
  }
  done(Discovered([entry(one, first), entry(two, second)]))
}

///|
/// Look at the list again.
fn Scene::list_again(
  self : Scene,
  first : Double,
  second : Double,
) -> Unit raise {
  self.device.recheck()
  self.account(Resolved(me, "Alice"))
  self.list(first, second)
}

///|
fn Scene::take_read(self : Scene) -> ((RemoteResult) -> Unit raise) raise {
  guard! take(self.outbox.requests, it => it is Read(_, _, _))
    is Read(_, _, done)
  done
}

///|
fn found(revision : Double, text : String) -> RemoteResult {
  Found(Present(test_rev(revision), text, test_time(1.0), path=None))
}

///|
fn Scene::take_send(
  self : Scene,
) -> (@protocol.Operation, (DeliveryResult) -> Unit raise) raise {
  guard! take(self.outbox.requests, it => it is Send(_, _, _, _))
    is Send(_, _, operation, done)
  (operation, done)
}

///|
fn Scene::accept_send(self : Scene, revision : Double) -> Unit raise {
  (self.take_send().1)(Acknowledged(test_rev(revision)))
}

///|
fn Scene::asks(self : Scene) -> Bool {
  self.outbox.requests.any(it => it is (Read(_, _, _) | Send(_, _, _, _)))
}

///|
/// Finish the next write.
fn Scene::store(self : Scene, ok~ : Bool = true) -> String raise {
  guard !self.outbox.writes.is_empty() else { fail("nothing is written") }
  let write = self.outbox.writes.remove(0)
  if ok {
    for change in write.changes {
      match change {
        (key, Some(value)) => self.disk[key] = value
        (key, None) => self.disk.remove(key)
      }
    }
  }
  (write.done)(ok)
  write.what
}

///|
fn Scene::store_all(self : Scene) -> Unit raise {
  for steps in 0..<20 {
    guard !self.outbox.writes.is_empty() else { return }
    ignore(self.store())
    guard steps < 19 else { fail("it is written again and again") }
  }
}

///|
fn Scene::type_text(self : Scene, text : String) -> Unit {
  self.device.type_text(one, text, test_time(200.0))
}

///|
/// The person stops typing.
fn Scene::pause(self : Scene) -> Unit raise {
  while !self.outbox.timers.is_empty() {
    self.outbox.timers.remove(0)()
  }
}

///|
fn Scene::type_and_store(self : Scene, text : String) -> Unit raise {
  self.type_text(text)
  self.pause()
  self.store_all()
}

///|
fn Device::texts(self : Device) -> Array[String] {
  let texts = self.documents().filter(doc => !doc.deleting).map(doc => doc.text)
  texts.sort_by((a, b) => a.lexical_compare(b))
  texts
}

///|
/// The texts that a crash would leave.
fn Scene::kept(self : Scene) -> Array[String] raise {
  Device::start(self.disk, test_ids(), Outbox::empty()).texts()
}

///|
fn Scene::doc(self : Scene, id : DocumentId) -> Seen raise {
  guard self.device.documents().iter().find_first(doc => doc.id == id)
    is Some(doc) else {
    fail("the document is not there")
  }
  doc
}

///|
fn Scene::news(self : Scene) -> Array[News] {
  let news = self.outbox.news.copy()
  self.outbox.news.clear()
  news
}

///|
/// "mine" and "theirs" both follow "v1", and the device just found out.
fn Scene::in_conflict() -> Scene raise {
  let scene = Scene::start(1.0, 1.0)
  scene.type_and_store("mine")
  (scene.take_send().1)(Refused)
  scene.store_all()
  scene.take_read()(found(2.0, "theirs"))
  scene
}

///|
test "a new document is created in the cloud once, and then saved" {
  let scene = Scene::start(1.0, 1.0)
  let id = test_id("3")
  scene.device.create(id, "new", test_time(5.0))
  scene.pause()
  assert_eq(scene.store(), "save new")
  assert_false(scene.asks())
  scene.device.link_to_account(id)
  assert_false(scene.asks())
  ignore(scene.store())
  let (operation, done) = scene.take_send()
  assert_eq(operation.change, Create("new", test_time(5.0), path=None))
  scene.device.type_text(id, "newer", test_time(6.0))
  scene.pause()
  scene.store_all()
  assert_false(scene.asks())
  done(Acknowledged(test_rev(1.0)))
  scene.store_all()
  assert_eq(
    scene.take_send().0.change,
    Save(BaseRevision::parse(1.0), "newer", test_time(6.0)),
  )
}

///|
test "a document that is not waited for any more is still downloaded, once" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.open(two)
  scene.device.cancel_open()
  scene.device.open(two)
  scene.device.cancel_open()
  let read = scene.take_read()
  assert_false(scene.asks())
  read(found(1.0, "far"))
  // It is a document of this device before it is stored.
  assert_eq(scene.device.texts(), ["far", "v1"])
  assert_true(scene.doc(two).storing is NotYet)
  assert_true(scene.doc(two).sync is Some(InSync))
  scene.store_all()
  assert_eq(scene.kept(), ["far", "v1"])
  assert_true(scene.news().is_empty())
}

///|
test "a text that arrives after signing out is not kept" {
  for late in [false, true] {
    let scene = Scene::start(1.0, 1.0)
    scene.device.open(two)
    let read = scene.take_read()
    scene.device.sign_out()
    guard! take(scene.outbox.requests, it => it is SignOut(_)) is SignOut(done)
    if late {
      done(true)
      read(found(1.0, "far"))
    } else {
      read(found(1.0, "far"))
      done(true)
    }
    scene.device.retry_account()
    scene.account(Resolved(me, "Alice"))
    assert_true(scene.outbox.writes.is_empty())
    assert_eq(scene.device.texts(), ["v1"])
  }
}

///|
test "the list of another account says nothing about a document" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.recheck()
  scene.account(Resolved(test_account("user-2"), "Bob"))
  scene.list(5.0, 1.0)
  scene.device.recheck()
  scene.account(Resolved(me, "Alice"))
  scene.list(1.0, 1.0)
  assert_false(scene.asks())
  assert_true(scene.doc(one).sync is Some(InSync))
}

///|
test "an account check does not disturb a download" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.open(two)
  let read = scene.take_read()
  scene.list_again(1.0, 1.0)
  assert_false(scene.asks())
  read(found(1.0, "far"))
  assert_true(scene.news() is [Opened(_)])
}

///|
test "a download that failed is tried again only by the person" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.open(two)
  scene.take_read()(Unavailable)
  assert_true(scene.device.opening() is Failed(id) && id == two)
  scene.list_again(1.0, 1.0)
  // Also when there is a newer text now.
  scene.list_again(1.0, 2.0)
  assert_false(scene.asks())
  assert_true(scene.device.opening() is Failed(_))
  scene.device.open(two)
  scene.take_read()(found(2.0, "far"))
  assert_true(scene.news() is [Opened(_)])
  // From here on, it is like every other document.
  ignore(scene.store(ok=false))
  assert_true(scene.doc(two).storing is WriteFailed)
  scene.list_again(1.0, 2.0)
  scene.store_all()
  assert_eq(scene.kept(), ["far", "v1"])
}

///|
test "a text that the list shows to be old is not downloaded" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.open(two)
  let old = scene.take_read()
  scene.list_again(1.0, 2.0)
  old(found(1.0, "old"))
  assert_true(scene.news().is_empty())
  scene.take_read()(found(2.0, "new"))
  assert_true(scene.news() is [Opened(_)])
  assert_eq(scene.device.texts(), ["new", "v1"])
}

///|
test "a document that was deleted meanwhile leaves the list instead of opening" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.open(two)
  scene.take_read()(Found(Deleted(test_rev(2.0))))
  assert_true(scene.device.opening() is Nothing)
  assert_false(scene.device.workspace.is_listed(two))
  // Not even a list from before brings it back.
  scene.list_again(1.0, 1.0)
  assert_false(scene.device.workspace.is_listed(two))
}

///|
test "a server that knows less than its list is not asked again and again" {
  let scene = Scene::start(3.0, 3.0)
  let read = scene.take_read()
  read(found(2.0, "old"))
  assert_true(scene.doc(one).sync is Some(Offline))
  assert_false(scene.asks())
  scene.device.open(two)
  scene.take_read()(found(2.0, "old"))
  assert_true(scene.device.opening() is Failed(_))
  assert_false(scene.asks())
}

///|
test "a refused change is not sent again and again to a server that has nothing newer" {
  let scene = Scene::start(1.0, 1.0)
  scene.type_and_store("mine")
  (scene.take_send().1)(Refused)
  scene.store_all()
  scene.take_read()(found(1.0, "v1"))
  scene.store_all()
  assert_false(scene.asks())
  assert_true(scene.doc(one).sync is Some(Offline))
  assert_eq(scene.kept(), ["mine"])
}

///|
test "a read from before a newer list is started again" {
  let scene = Scene::start(2.0, 1.0)
  let late = scene.take_read()
  scene.list_again(3.0, 1.0)
  late(found(2.0, "v1"))
  scene.take_read()(found(3.0, "v3"))
  assert_true(scene.doc(one).sync is Some(Newer(deleted=false, typed=false)))
  assert_false(scene.asks())
}

///|
test "accepting takes the newest version" {
  let scene = Scene::start(2.0, 1.0)
  scene.take_read()(found(2.0, "v2"))
  scene.list_again(3.0, 1.0)
  // The newer one is not here yet, so there is nothing to accept.
  scene.device.accept_newer(one)
  assert_eq(scene.device.texts(), ["v1"])
  scene.take_read()(found(3.0, "v3"))
  scene.device.accept_newer(one)
  scene.store_all()
  assert_eq(scene.kept(), ["v3"])
  assert_false(scene.asks())
}

///|
test "typing instead of taking the newer version is a conflict" {
  let scene = Scene::start(2.0, 1.0)
  scene.take_read()(found(2.0, "theirs"))
  scene.type_text("mine")
  assert_true(scene.news().is_empty())
  scene.pause()
  assert_true(scene.news() is [Forked(..)])
  scene.store_all()
  assert_eq(scene.kept(), ["mine", "theirs"])
  assert_true(scene.doc(one).sync is Some(InSync))
}

///|
test "the original is not written before its recovery document, whatever happens" {
  let scene = Scene::in_conflict()
  assert_eq(scene.device.texts(), ["mine", "theirs"])
  assert_eq(scene.store(ok=false), "save mine")
  scene.device.recheck()
  scene.account(Resolved(me, "Alice"))
  assert_eq(scene.store(ok=false), "save mine")
  scene.list(3.0, 1.0)
  assert_true(scene.outbox.writes.is_empty())
  assert_false(scene.asks())
  assert_true(scene.device.documents().all(doc => doc.storing is WriteFailed))
  assert_eq(scene.kept(), ["mine"])
  // Trying the original again starts with the recovery document.
  scene.device.retry_save(one)
  assert_eq(scene.store(), "save mine")
  assert_eq(scene.kept(), ["mine", "mine"])
  assert_eq(scene.store(), "save theirs")
  assert_eq(scene.kept(), ["mine", "theirs"])
  // Only now the newer revision counts.
  assert_true(scene.asks())
}

///|
test "a second conflict waits until the first is stored" {
  let scene = Scene::in_conflict()
  scene.type_text("mine too")
  scene.list_again(3.0, 1.0)
  scene.pause()
  assert_false(scene.asks())
  assert_eq(scene.outbox.writes.map(write => write.what), ["save mine"])
  scene.store_all()
  assert_eq(scene.kept(), ["mine", "mine too"])
  scene.take_read()(found(3.0, "theirs too"))
  assert_eq(scene.store(), "save mine too")
  assert_eq(scene.kept(), ["mine", "mine too", "mine too"])
  scene.store_all()
  assert_eq(scene.kept(), ["mine", "mine too", "theirs too"])
}

///|
test "the same edit on both sides is no conflict" {
  let scene = Scene::start(1.0, 1.0)
  scene.type_and_store("same")
  (scene.take_send().1)(Refused)
  scene.store_all()
  scene.take_read()(found(2.0, "same"))
  scene.store_all()
  assert_true(scene.news().is_empty())
  assert_true(scene.doc(one).sync is Some(InSync))
  assert_false(scene.asks())
}

///|
test "a document that the cloud lost is created there again" {
  let scene = Scene::start(2.0, 1.0)
  scene.take_read()(Found(Missing))
  scene.store_all()
  assert_true(scene.take_send().0.change is Create("v1", _, ..))
}

///|
test "the original goes on when its recovery document is deleted unstored" {
  let scene = Scene::in_conflict()
  guard scene.news() is [Forked(recovery~, ..)] else { fail("no conflict") }
  ignore(scene.store(ok=false))
  scene.device.delete(recovery)
  assert_true(scene.news() is [Deleted(_)])
  assert_eq(scene.store(), "save theirs")
  assert_eq(scene.kept(), ["theirs"])
}

///|
test "what is typed while a recovery document is stored is kept too" {
  for id in [one, (test_ids().document_id)()] {
    let scene = Scene::in_conflict()
    scene.device.type_text(id, "more", test_time(300.0))
    scene.pause()
    scene.store_all()
    let kept = scene.kept()
    assert_true(kept.contains("more"))
    assert_eq(kept.contains("theirs"), id != one)
    assert_eq(kept.contains("mine"), id == one)
  }
}

///|
test "once the text went to a recovery document, nothing is left to accept" {
  let scene = Scene::in_conflict()
  scene.device.accept_newer(one)
  scene.store_all()
  scene.device.accept_newer(one)
  scene.store_all()
  assert_eq(scene.kept(), ["mine", "theirs"])
}

///|
test "what is typed while the server does not answer is stored, and sent later" {
  let scene = Scene::start(1.0, 1.0)
  scene.type_and_store("first")
  let (first, done) = scene.take_send()
  scene.type_and_store("second")
  assert_eq(scene.kept(), ["second"])
  done(Unavailable)
  assert_false(scene.asks())
  scene.device.retry_sync(one)
  let (again, done) = scene.take_send()
  assert_eq(again, first)
  done(Acknowledged(test_rev(2.0)))
  scene.store_all()
  assert_eq(
    scene.take_send().0.change,
    Save(BaseRevision::parse(2.0), "second", test_time(200.0)),
  )
}

///|
test "nothing is written or sent while the person is typing" {
  let scene = Scene::start(1.0, 1.0)
  // Also when the text is again what an earlier timer started with.
  scene.type_text("a")
  scene.type_text("")
  scene.type_text("a")
  scene.outbox.timers.remove(0)()
  assert_true(scene.outbox.writes.is_empty())
  scene.type_text("a")
  scene.pause()
  scene.type_text("ab")
  // The end of an earlier write or request does not start the next one.
  ignore(scene.store())
  assert_true(scene.outbox.writes.is_empty())
  scene.accept_send(2.0)
  scene.list_again(2.0, 1.0)
  assert_true(scene.outbox.writes.is_empty())
  scene.pause()
  assert_eq(scene.store(), "save ab")
}

///|
test "a change keeps its ID until the server says something about it" {
  let scene = Scene::start(1.0, 1.0)
  scene.type_and_store("mine")
  let (first, done) = scene.take_send()
  // An earlier attempt may have been accepted.
  done(AccountChanged)
  scene.account(Resolved(me, "Alice"))
  let (second, done) = scene.take_send()
  assert_eq(second, first)
  // Its receipt is one that the server does not read any more.
  done(Refused)
  scene.store_all()
  scene.take_read()(found(2.0, "mine"))
  scene.store_all()
  assert_true(scene.doc(one).sync is Some(InSync))
  assert_false(scene.asks())
}

///|
test "a change that arrived and is refused later does not lose a deletion" {
  let scene = Scene::start(1.0, 1.0)
  let id = test_id("3")
  scene.device.create(id, "mine", test_time(200.0))
  scene.pause()
  scene.store_all()
  scene.device.link_to_account(id)
  scene.store_all()
  let (_, done) = scene.take_send()
  scene.device.delete(id)
  scene.store_all()
  done(Refused)
  scene.store_all()
  scene.take_read()(found(1.0, "mine"))
  scene.store_all()
  assert_true(scene.take_send().0.change is Delete(_))
}

///|
test "a change that arrived and is refused later is not in sync with the text before it" {
  let scene = Scene::start(1.0, 1.0)
  scene.type_and_store("mine")
  let (_, done) = scene.take_send()
  scene.type_and_store("v1")
  done(Refused)
  scene.store_all()
  assert_true(scene.doc(one).sync is Some(Busy))
  scene.take_read()(found(2.0, "mine"))
  assert_true(scene.doc(one).sync is Some(Newer(..)))
}

///|
test "a change survives a crash with its ID" {
  let scene = Scene::start(1.0, 1.0)
  scene.type_and_store("mine")
  let (first, _) = scene.take_send()
  scene.outbox = Outbox::empty()
  scene.device = Device::start(scene.disk, scene.ids, scene.outbox)
  assert_false(scene.asks())
  scene.account(Resolved(me, "Alice"))
  assert_eq(scene.take_send().0, first)
}

///|
test "a change whose write failed was not decided" {
  let scene = Scene::start(1.0, 1.0)
  scene.type_text("obsolete")
  scene.pause()
  ignore(scene.store(ok=false))
  // It is not tried in a loop.
  assert_true(scene.outbox.writes.is_empty())
  assert_true(scene.doc(one).storing is WriteFailed)
  scene.type_text("v1")
  scene.pause()
  assert_true(scene.doc(one).storing is Stored)
  scene.list_again(1.0, 1.0)
  assert_true(scene.outbox.writes.is_empty())
  assert_false(scene.asks())
}

///|
test "a change that cannot be stored can be tried again" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.recheck()
  scene.account(AccountUnavailable)
  scene.type_and_store("mine")
  assert_eq(scene.kept(), ["mine"])
  scene.device.retry_account()
  scene.account(Resolved(me, "Alice"))
  // The text is stored, but not that it is sent now.
  assert_eq(scene.store(ok=false), "save mine")
  assert_true(scene.outbox.writes.is_empty())
  assert_false(scene.asks())
  assert_true(scene.doc(one).storing is Stored)
  assert_true(scene.doc(one).sync is Some(Offline))
  scene.device.retry_sync(one)
  scene.store_all()
  assert_true(scene.asks())
}

///|
test "a failed write is tried again with the next edit" {
  let scene = Scene::start(1.0, 1.0)
  scene.type_text("a")
  scene.pause()
  scene.type_text("b")
  ignore(scene.store(ok=false))
  // The text changed since, so it was not tried yet.
  assert_true(scene.doc(one).storing is NotYet)
  scene.pause()
  assert_eq(scene.store(ok=false), "save b")
  assert_true(scene.outbox.writes.is_empty())
  scene.type_text("c")
  scene.pause()
  assert_eq(scene.store(), "save c")
  assert_eq(scene.kept(), ["c"])
}

///|
test "going back to the stored text stores nothing" {
  let scene = Scene::start(1.0, 1.0)
  scene.type_text("x")
  scene.type_text("v1")
  scene.pause()
  assert_true(scene.outbox.writes.is_empty())
  // Unless the other text is being stored already.
  scene.type_text("x")
  scene.pause()
  scene.type_text("v1")
  scene.pause()
  scene.store_all()
  assert_eq(scene.kept(), ["v1"])
}

///|
test "a text that is too large waits for another text, but not a deletion" {
  let scene = Scene::start(1.0, 1.0)
  scene.type_and_store("large")
  (scene.take_send().1)(DocumentTooLarge)
  scene.store_all()
  assert_true(scene.doc(one).sync is Some(TooLarge))
  scene.device.retry_sync(one)
  scene.store_all()
  assert_false(scene.asks())
  scene.type_and_store("small")
  assert_true(scene.take_send().0.change is Save(_, "small", _))
  let scene = Scene::start(1.0, 1.0)
  scene.type_and_store("large")
  (scene.take_send().1)(DocumentTooLarge)
  scene.device.delete(one)
  scene.store_all()
  assert_true(scene.take_send().0.change is Delete(_))
}

///|
test "the highest revision ends the sync without a loop" {
  let scene = Scene::start(9007199254740991.0, 1.0)
  scene.take_read()(found(9007199254740991.0, "v1"))
  scene.type_and_store("mine")
  assert_false(scene.asks())
  assert_true(scene.doc(one).sync is Some(TooLarge))
  assert_eq(scene.kept(), ["mine"])
}

///|
test "a deletion that cannot be stored is undone, and the person is told" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.delete(one)
  assert_true(scene.doc(one).deleting)
  ignore(scene.store(ok=false))
  assert_true(scene.news() is [NotRemoved(_)])
  assert_eq(scene.device.texts(), ["v1"])
  assert_true(scene.doc(one).storing is Stored)
  // Also of a document of no account.
  let id = test_id("3")
  scene.device.create(id, "new", test_time(5.0))
  scene.pause()
  scene.store_all()
  scene.device.delete(id)
  ignore(scene.store(ok=false))
  assert_true(scene.news() is [NotRemoved(_)])
  scene.device.delete(id)
  assert_eq(scene.store(), "remove \{id.value()}")
  assert_true(scene.news() is [Deleted(_)])
  assert_eq(scene.kept(), ["v1"])
}

///|
test "a deletion of a document that was never stored is undone too" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.open(two)
  scene.take_read()(found(1.0, "far"))
  assert_true(scene.news() is [Opened(_)])
  ignore(scene.store(ok=false))
  scene.device.delete(two)
  ignore(scene.store(ok=false))
  assert_true(scene.news() is [NotRemoved(_)])
  assert_false(scene.doc(two).deleting)
  scene.store_all()
  assert_eq(scene.kept(), ["far", "v1"])
}

///|
test "a deletion waits for the answer to an earlier change" {
  let scene = Scene::start(1.0, 1.0)
  scene.type_and_store("mine")
  let (_, done) = scene.take_send()
  scene.device.delete(one)
  scene.store_all()
  assert_false(scene.asks())
  done(Acknowledged(test_rev(2.0)))
  scene.store_all()
  assert_eq(scene.take_send().0.change, Delete(BaseRevision::parse(2.0)))
}

///|
test "a deleted document is removed once the cloud does not have it" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.delete(one)
  scene.store_all()
  scene.accept_send(2.0)
  // Removing it is tried again at the next account check.
  ignore(scene.store(ok=false))
  assert_true(scene.outbox.writes.is_empty())
  scene.device.recheck()
  scene.account(Resolved(me, "Alice"))
  scene.store_all()
  assert_true(scene.disk.is_empty())
  scene.list(1.0, 1.0)
  assert_false(scene.device.workspace.is_listed(one))
}

///|
test "what a deletion meets in the cloud" {
  let after = (typed : String?, remote) => {
    let scene = Scene::start(1.0, 1.0)
    if typed is Some(text) {
      scene.type_text(text)
    }
    scene.device.delete(one)
    scene.store_all()
    (scene.take_send().1)(Refused)
    scene.store_all()
    scene.take_read()(Found(remote))
    scene.store_all()
    scene
  }
  let present = (revision, text) => {
    RemoteDocument::Present(test_rev(revision), text, test_time(1.0), path=None)
  }
  // It only moved.
  let scene = after(None, present(2.0, "v1"))
  assert_eq(scene.take_send().0.change, Delete(BaseRevision::parse(2.0)))
  // Somebody edited it, so it comes back.
  assert_eq(after(None, present(2.0, "theirs")).kept(), ["theirs"])
  // With what was typed before.
  assert_eq(after(Some("mine"), present(2.0, "theirs")).kept(), [
    "mine", "theirs",
  ])
  // Somebody else deleted it too.
  assert_true(after(None, Deleted(test_rev(2.0))).disk.is_empty())
}

///|
test "a deletion that is not stored does not take an update" {
  for ok in [false, true] {
    let scene = Scene::start(2.0, 1.0)
    let read = scene.take_read()
    scene.device.delete(one)
    read(found(2.0, "theirs"))
    assert_eq(scene.doc(one).text, "v1")
    assert_eq(scene.store(ok~), "save v1")
    if ok {
      // Somebody edited it, so it comes back.
      assert_eq(scene.doc(one).text, "theirs")
      assert_true(scene.news().is_empty())
    } else {
      assert_true(scene.news() is [NotRemoved(_)])
      assert_eq(scene.doc(one).text, "v1")
      assert_true(
        scene.doc(one).sync is Some(Newer(deleted=false, typed=false)),
      )
    }
    assert_false(scene.doc(one).deleting)
  }
}

///|
test "no recovery document is made while the person is typing" {
  let scene = Scene::start(2.0, 1.0)
  let read = scene.take_read()
  scene.type_text("m")
  read(found(2.0, "theirs"))
  scene.list_again(2.0, 1.0)
  assert_true(scene.news().is_empty())
  assert_true(scene.outbox.writes.is_empty())
  scene.pause()
  assert_true(scene.news() is [Forked(_, ..)])
  assert_eq(scene.store(), "save m")
}

///|
test "an account that was asked for before signing out does not sign in again" {
  for late in [false, true] {
    let scene = Scene::start(1.0, 1.0)
    scene.device.recheck()
    scene.device.sign_out()
    guard! take(scene.outbox.requests, it => it is SignOut(_)) is SignOut(done)
    if late {
      done(true)
      scene.account(Resolved(me, "Alice"))
    } else {
      scene.account(Resolved(me, "Alice"))
      done(true)
    }
    assert_true(scene.device.account() is None)
    assert_false(scene.asks())
  }
}

///|
test "only the answer to the latest account check counts" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.recheck()
  guard! take(scene.outbox.requests, it => it is WhoAmI(_)) is WhoAmI(early)
  scene.device.recheck()
  early(SignedOut)
  assert_true(scene.device.account() == Some(me))
  scene.device.sign_out()
  assert_true(scene.device.account() is None)
}

///|
test "an answer to an account that was left does not check the account again" {
  for
    next in [AccountResult::Resolved(test_account("user-2"), "Bob"), SignedOut] {
    let scene = Scene::start(1.0, 1.0)
    scene.type_and_store("mine")
    let (_, done) = scene.take_send()
    scene.device.recheck()
    scene.account(next)
    done(AccountChanged)
    assert_false(scene.outbox.requests.any(it => it is WhoAmI(_)))
  }
}

///|
test "only the answer to the latest list counts" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.recheck()
  scene.account(Resolved(me, "Alice"))
  guard! take(scene.outbox.requests, it => it is List(_, _)) is List(_, early)
  scene.device.recheck()
  scene.account(Resolved(me, "Alice"))
  early(Unavailable)
  scene.list(1.0, 1.0)
  assert_true(scene.device.workspace.catalog_status() is Ready)
  scene.device.recheck()
  scene.account(Resolved(me, "Alice"))
  guard! take(scene.outbox.requests, it => it is List(_, _)) is List(_, early)
  scene.device.recheck()
  scene.account(Resolved(me, "Alice"))
  scene.list(1.0, 1.0)
  early(Unavailable)
  assert_true(scene.device.workspace.catalog_status() is Ready)
}

///|
test "an update is accepted only for the account of the document" {
  for
    next in [AccountResult::Resolved(test_account("user-2"), "Bob"), SignedOut] {
    let scene = Scene::start(2.0, 1.0)
    let read = scene.take_read()
    scene.device.recheck()
    scene.account(next)
    read(found(2.0, "private"))
    scene.device.accept_newer(one)
    assert_eq(scene.doc(one).text, "v1")
  }
}

///|
test "a document that is here is opened without a request" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.open(one)
  assert_true(scene.news() is [Opened(_)])
  assert_false(scene.asks())
}

///|
test "a document that somebody deleted stays until the person agrees" {
  let scene = Scene::start(2.0, 1.0)
  scene.take_read()(Found(Deleted(test_rev(2.0))))
  assert_true(scene.doc(one).sync is Some(Newer(deleted=true, typed=false)))
  scene.type_and_store("mine")
  assert_true(scene.doc(one).sync is Some(Newer(deleted=true, typed=true)))
  assert_eq(scene.kept(), ["mine"])
  assert_false(scene.asks())
  scene.device.accept_newer(one)
  scene.store_all()
  assert_true(scene.disk.is_empty())
}

///|
test "a change that somebody took back is a conflict with newer typing" {
  let scene = Scene::start(1.0, 1.0)
  scene.type_and_store("first")
  (scene.take_send().1)(Unavailable)
  scene.type_and_store("second")
  // It was accepted as revision 2, and revision 3 is the old text again.
  scene.accept_send(2.0)
  scene.store_all()
  (scene.take_send().1)(Refused)
  scene.store_all()
  scene.take_read()(found(3.0, "v1"))
  scene.store_all()
  assert_eq(scene.kept(), ["second", "v1"])
}

///|
test "after signing out, an answer counts but a text does not" {
  let scene = Scene::start(2.0, 1.0)
  scene.type_text("mine")
  let read = scene.take_read()
  scene.device.sign_out()
  read(found(2.0, "theirs"))
  scene.pause()
  scene.store_all()
  assert_eq(scene.device.texts(), ["mine"])
  let scene = Scene::start(1.0, 1.0)
  scene.type_and_store("mine")
  let (_, done) = scene.take_send()
  scene.device.sign_out()
  done(Acknowledged(test_rev(2.0)))
  scene.store_all()
  assert_true(scene.doc(one).sync is Some(InSync))
}

///|
test "another account sees nothing of the one before" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.open(two)
  scene.take_read()(found(1.0, "far"))
  assert_true(scene.news() is [Opened(_)])
  scene.device.recheck()
  scene.account(Resolved(test_account("user-2"), "Bob"))
  assert_true(scene.device.workspace.visible_docs().is_empty())
  scene.store_all()
  assert_true(scene.device.workspace.visible_docs().is_empty())
  assert_true(scene.news().is_empty())
}

///|
test "a deletion is told once, when it is stored" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.delete(one)
  assert_true(scene.news().is_empty())
  ignore(scene.store())
  assert_true(scene.news() is [Deleted(_)])
  (scene.take_send().1)(Acknowledged(test_rev(2.0)))
  scene.store_all()
  assert_true(scene.kept().is_empty())
  assert_true(scene.news().is_empty())
}

///|
test "a deletion that is stored after signing out is not told" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.delete(one)
  scene.device.sign_out()
  assert_false(scene.device.workspace.is_listed(one))
  ignore(scene.store())
  assert_true(scene.news().is_empty())
  // Also if it was never stored.
  let scene = Scene::start(1.0, 1.0)
  let id = test_id("3")
  scene.device.create(id, "new", test_time(5.0))
  scene.device.link_to_account(id)
  scene.device.delete(id)
  scene.device.sign_out()
  assert_false(scene.device.workspace.is_listed(id))
  ignore(scene.store(ok=false))
  assert_true(scene.device.workspace.find(id) is None)
  assert_true(scene.news().is_empty())
}

///|
test "a document that came back can be deleted before it is stored" {
  let scene = Scene::start(1.0, 1.0)
  scene.device.delete(one)
  ignore(scene.store())
  assert_true(scene.news() is [Deleted(_)])
  (scene.take_send().1)(Refused)
  scene.store_all()
  scene.take_read()(found(2.0, "theirs"))
  assert_true(scene.device.workspace.is_listed(one))
  ignore(scene.store(ok=false))
  scene.device.delete(one)
  assert_false(scene.device.workspace.is_listed(one))
  assert_true(scene.news() is [Deleted(_)])
  scene.store_all()
  assert_true(scene.news().is_empty())
}

///|
test "a stored record survives its JSON" {
  let record = {
    ..Record::on_device(one, "text\n\u{0}\"", test_time(5.0)),
    deleting: true,
  }
  let replica : Replica = { account: me, baseline: Missing, pending: None, }
  let operation : Operation = {
    id: (test_ids().operation_id)(),
    change: Create("t", test_time(5.0), path=None),
  }
  for
    record in [
      record,
      { ..record, replica: Some(replica), },
      { ..record, replica: Some({ ..replica, pending: Some(operation), }), },
    ] {
    assert_eq(Record::decode(record.encode()), Some(record))
  }
  inspect(
    { ..record, replica: Some({ ..replica, pending: Some(operation), }), }.encode(),
    content=(
      #|{"id":"11111111-1111-4111-8111-111111111111","text":"text\n\u0000\"","changed_at":5,"deleting":true,"replica":{"account":"user-1","baseline":"Missing","pending":{"id":"20000000-0000-4000-8000-000000000001","change":["Create","t",5,{}]}}}
    ),
  )
  assert_eq(Record::decode("{}"), None)
  assert_eq(Record::decode("not JSON"), None)
}
