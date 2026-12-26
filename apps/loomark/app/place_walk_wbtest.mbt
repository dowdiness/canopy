///|
/// Random events through the whole application, with a browser history, a cloud
/// and storage that answer late, in any order and sometimes not at all. A
/// failure names its seed. To look for more, raise the count of walks.
const WALKS : Int32 = 1500

///|
const FIRST_WALK : Int32 = 0

///|
priv struct Walk {
  random : (Int32) -> Int32
  mut model : Model
  /// The browser history, and the changes of it that Loomark was not told yet.
  mut entries : Array[String]
  mut position : Int32
  urls : Array[String]
  /// What was asked of storage and the cloud, and not answered yet.
  io : Array[@sync_core.IoEffect]
  /// The account that the browser is signed in to.
  mut account : Int32?
  cloud : Map[DocumentId, (Int32, Double, String?)]
  /// The epoch of every import being read, and whether the person stayed.
  mut imports : Array[(Int32, Bool)]
  /// The document that the person asked for last and does not see yet.
  mut goal : DocumentId?
  mut fresh : Int32
  mut can_create : Bool
  /// Creating a document fails once in so many times.
  failure_rate : Int32
  mut steps : Int32
  log : Array[String]
}

///|
extern "js" fn some_file() -> @browser.File =
  #| () => ({})

///|
let walk_ids : Array[DocumentId] = [
  test_id(1),
  test_id(2),
  test_id(71),
  test_id(72),
  test_id(81),
  test_id(404),
]

///|
fn Walk::start(seed : Int32, embedded~ : Bool) -> Walk raise {
  let state = Ref(seed.reinterpret_as_uint() * 2654435761 + 1)
  let random = (bound : Int32) => {
    state.val = state.val * 1664525 + 1013904223
    ((state.val >> 8) % bound.reinterpret_as_uint()).reinterpret_as_int()
  }
  let linked = random(3) == 0
  let url = if linked { document_href(walk_ids[random(6)]) } else { "#/" }
  let place : Place = if embedded {
    Embedded(None)
  } else {
    startup_place(Some(test_url("https://loomark.test/" + url)))
  }
  let (model, _) = initial_state(
    test_emit(),
    false,
    NewDocument,
    place,
    initial_hint=if random(2) == 0 { Some(test_id(2)) } else { None },
  )
  let walk : Walk = {
    random,
    model,
    entries: [url],
    position: 0,
    urls: [],
    io: [],
    account: Some(1),
    cloud: Map([
      (test_id(71), (1, 1.0, Some("# 71"))),
      (test_id(72), (1, 1.0, Some("# 72"))),
      (test_id(81), (2, 1.0, Some("# 81"))),
    ]),
    imports: [],
    goal: model.place.waits_for(),
    fresh: 500,
    can_create: true,
    failure_rate: if random(4) == 0 {
      2
    } else {
      12
    },
    steps: 0,
    log: ["at " + url],
  }
  let stored = if random(4) == 0 {
    []
  } else {
    navigation_stored(test_id(1), test_id(2)).0
  }
  walk.answer(Opened(Ok(stored)))
  walk
}

///|
fn Walk::answer(self : Walk, response : @sync_core.Response) -> Unit raise {
  self.send(Sync(@sync_store.Msg::from_response(response)))
}

///|
/// The person goes elsewhere, so what is still being read does not open.
fn Walk::leaves(self : Walk) -> Unit {
  self.imports = self.imports.map(import_ => (import_.0, false))
}

///|
/// The Editor may not go on with this document.
fn is_lost(model : Model, editing : EditingDocument, composes~ : Bool) -> Bool {
  let workspace = model.workspace
  editing.target is Registered(id) &&
  !(workspace.find(id) is Some(doc) &&
  !doc.is_deleting() &&
  (composes || workspace.current_account() is None || workspace.is_visible(doc)))
}

///|
fn Walk::send(self : Walk, msg : Msg, opens~ : Bool = false) -> Unit raise {
  let before = self.model
  let (model, cmd, io) = update_with_io(
    before,
    msg,
    test_emit(),
    test_editor(),
    fresh_id=() => {
      guard self.can_create else { return None }
      self.fresh += 1
      Some(test_id(self.fresh))
    },
    now=() => test_time(5000.0 + self.steps.to_double()),
    ids=test_generator,
  )
  self.model = model
  self.io.append(io)
  self.browse(cmd)
  if before.page is Editing(then) {
    let composes = then.composing && !(msg is CompositionEnded(_))
    let was_lost = is_lost(model, then, composes~)
    if model.page is Editing(now) && now.generation != then.generation {
      assert_eq(now.generation, then.generation + 1, msg="opened two documents")
      let is_held = composes ||
        (before.confirming is Some(_) && model.confirming is Some(_)) ||
        (before.expects_import() && model.expects_import())
      let is_modal = composes ||
        (before.confirming is Some(_) && model.confirming is Some(_))
      let is_asked_for = (opens && !is_modal) ||
        msg is AcceptRemote(_) ||
        (self.goal == Some(now.id()) && !is_held)
      assert_true(was_lost || is_asked_for, msg="a document opened by itself")
    }
    if was_lost && !opens {
      self.leaves()
    }
  }
  self.check()
}

///|
/// Do what the application asks of the browser.
fn Walk::browse(self : Walk, cmd : Cmd) -> Unit raise {
  // Everything before the first of them, and then one piece for each.
  let commands = @debug.to_string(cmd).split("Nav").to_array()[1:]
  if self.model.place is Embedded(_) {
    assert_true(commands.is_empty(), msg="an embedded Loomark changed the URL")
  }
  assert_true(commands.length() <= 1, msg="two changes of the URL")
  for command in commands {
    if command.has_prefix("Back") {
      self.travel(-1)
      continue
    }
    guard command.find("#") is Some(from) else { fail(command.to_owned()) }
    let href = command[from:].split(")").to_array()[0]
      .trim(chars="\"")
      .to_owned()
    if command.has_prefix("Push") {
      self.entries = [..self.entries[:self.position + 1], href]
      self.position += 1
    } else {
      self.entries[self.position] = href
    }
    self.urls.push(href)
  }
}

///|
fn Walk::travel(self : Walk, by : Int32) -> Unit {
  let to = self.position + by
  if to >= 0 && to < self.entries.length() {
    self.position = to
    self.urls.push(self.entries[to])
  }
}

///|
fn Walk::check(self : Walk) -> Unit raise {
  let model = self.model
  if model.place is Editor(Stay | Chosen(_)) {
    assert_true(model.mounted() is Some(_), msg="no document in front")
  }
  if model.place is Editor(Linked(AtDocument(id))) && model.confirming is None {
    assert_true(model.mounted() != Some(id), msg="waits for what it shows")
  }
  if model.confirming is Some({ id, .. }) {
    assert_true(
      model.page is Editing(_) &&
      model.workspace.is_listed(id) &&
      model.workspace.find(id) is Some(doc) &&
      !doc.is_deleting(),
      msg="a pointless question",
    )
  }
  if model.page is Editing(editing) {
    assert_false(
      is_lost(model, editing, composes=editing.composing),
      msg="a lost document is mounted",
    )
  }
  if !(model.place is Embedded(_)) && self.urls.is_empty() {
    let shown = Route::parse(
      test_url("https://loomark.test/" + self.entries[self.position]),
    )
    assert_true(model.route() == shown, msg="the URL names something else")
  }
  // The goal is reached, or given up since nobody has the document or can say.
  if self.goal is Some(id) &&
    model.page is Editing(_) &&
    model.place.waits_for() != Some(id) &&
    (
      (model.mounted() == Some(id) && !(model.place is Index(_))) ||
      resolve_route(model, id) is (Missing | Unavailable)
    ) {
    self.goal = None
  }
}

///|
fn Walk::tell_url(self : Walk) -> Unit raise {
  let href = self.urls.remove(0)
  let url = test_url("https://loomark.test/" + href)
  let route = Route::parse(url).unwrap_or(AtIndex)
  // The echo of a change that Loomark made itself says nothing new.
  if !(self.model.place is Embedded(_)) && self.model.route() != Some(route) {
    self.goal = route.document()
    self.leaves()
  }
  self.log.push("url \{href}")
  self.send(UrlChanged(url), opens=true)
}

///|
fn Walk::reply(self : Walk, index : Int32, works~ : Bool) -> Unit raise {
  let effect = self.io.remove(index)
  let account = self.account
  let response : @sync_core.Response = match effect {
    Write(id, _) => Written(id, works)
    ScheduleAutosave(id, timer) => AutosaveElapsed(id, timer)
    ResolveAccount(check) =>
      AccountResolved(
        check,
        match account {
          _ if !works => AccountUnavailable
          Some(n) => Resolved(test_account(n), "Person")
          None => SignedOut
        },
      )
    SignOut => {
      self.account = None
      LogoutCompleted(true)
    }
    Discover(asked, request) =>
      DiscoveryCompleted(
        request,
        if !works {
          Unavailable
        } else if account.map(test_account) != Some(asked) {
          AccountChanged
        } else {
          let entries : Array[@sync_core.RemoteEntry] = []
          for id, state in self.cloud {
            let (owner, revision, text) = state
            if Some(owner) == account {
              entries.push(
                match text {
                  Some(text) =>
                    Present(
                      id,
                      test_rev(revision),
                      text,
                      test_time(1.0),
                      path=None,
                    )
                  None => Deleted(id, test_rev(revision))
                },
              )
            }
          }
          Discovered(entries)
        },
      )
    Read(asked, id, request) =>
      ReadCompleted(
        id,
        request,
        if !works {
          Unavailable
        } else if account.map(test_account) != Some(asked) {
          AccountChanged
        } else {
          Found(
            match self.cloud.get(id) {
              Some((_, revision, Some(text))) =>
                Present(test_rev(revision), text, test_time(1.0), path=None)
              Some((_, revision, None)) => Deleted(test_rev(revision))
              None => Missing
            },
          )
        },
      )
    Send(asked, id, operation, request) =>
      SendCompleted(
        id,
        request,
        if !works {
          Unavailable
        } else if account is Some(n) && test_account(n) == asked {
          let current = self.cloud.get(id).map_or(0.0, state => state.1)
          if operation.change.base_revision().value() != current {
            RevisionConflict
          } else {
            let text = match operation.change {
              Create(text, _, ..) | Save(_, text, _) => Some(text)
              Move(_, _) => fail("nobody moves here")
              Delete(_) => None
            }
            self.cloud[id] = (n, current + 1.0, text)
            Acknowledged(test_rev(current + 1.0))
          }
        } else {
          AccountChanged
        },
      )
  }
  self.log.push("\{@debug.to_string(response)}")
  self.answer(response)
}

///|
fn Walk::finish_import(self : Walk, index : Int32, works~ : Bool) -> Unit raise {
  let (epoch, stayed) = self.imports.remove(index)
  let opens = works &&
    stayed &&
    self.model.can_change_document() &&
    self.can_create
  let text = "# Import \{self.steps}"
  self.log.push("import read \{works}, opens \{opens}")
  let result : Result[Bytes, Error] = if works {
    Ok(@utf8.encode(text))
  } else {
    Ok(b"\xff")
  }
  if opens {
    self.goal = None
  }
  self.send(ImportReadCompleted(epoch, result), opens~)
  if opens {
    assert_eq(self.model.active_text(), text)
    assert_false(self.model.place is Index(_))
  }
}

///|
/// One thing that the person does, as far as the screen allows it.
fn Walk::act(self : Walk) -> Unit raise {
  let model = self.model
  let random = self.random
  let choice = random(21)
  let id = walk_ids[random(6)]
  let listed = model.workspace
    .visible_docs()
    .filter(item => !item.deleting)
    .map(item => item.id)
  let is_index = model.place is Index(_)
  self.log.push("act \{choice}")
  match choice {
    // Beside the text, or a card.
    0 | 1 | 2 if !listed.is_empty() && model.can_change_document() => {
      let id = listed[random(listed.length())]
      self.log.push("choose \{id}")
      self.goal = Some(id)
      self.leaves()
      self.send(
        if is_index && choice == 0 {
          UrlRequested(
            Internal(test_url("https://loomark.test/" + document_href(id))),
          )
        } else {
          DocumentSelected(id)
        },
        opens=true,
      )
    }
    3 | 4 if !(model.place is Embedded(_)) => {
      let href = if random(8) == 0 { "#/nothing" } else { document_href(id) }
      self.entries = [..self.entries[:self.position + 1], href]
      self.position += 1
      self.urls.push(href)
    }
    5 => self.travel(-1)
    6 => self.travel(1)
    7 if model.place is Editor(_) && model.mounted() is Some(_) => {
      self.goal = None
      self.leaves()
      self.send(NotesRequested(self.position > 0 && random(2) == 0))
    }
    8 if model.can_change_document() => {
      if self.can_create {
        self.goal = None
        self.leaves()
      }
      self.send(CreateRequested, opens=true)
    }
    9 | 10 if !listed.is_empty() && model.page is Editing(_) => {
      let id = listed[random(listed.length())]
      self.log.push("delete \{id}")
      self.send(
        if is_index && random(2) == 0 {
          IndexDeleteRequested(id)
        } else {
          DeleteRequested(id)
        },
      )
    }
    11 | 12 if model.confirming is Some({ id, .. }) => {
      let confirms = random(3) > 0
      self.log.push("confirm \{confirms}")
      self.send(if confirms { DeleteConfirmed(id) } else { DeleteCancelled })
    }
    13 | 20 if model.page is Editing(editing) && !is_index =>
      if editing.composing {
        self.send(CompositionEnded(editing.generation))
      } else {
        if model.confirming is None {
          self.leaves()
        }
        self.send(CompositionStarted(editing.generation))
      }
    14 | 15 if model.page is Editing(_) && model.confirming is None => {
      self.imports.push((model.navigation_epoch, true))
      if !(model.route() == self.goal.map(id => AtDocument(id))) {
        self.goal = None
      }
      self.send(ImportFilesSelected([some_file()]))
    }
    16 if model.page is Editing(editing) && !is_index =>
      self.send(
        TextChanged(
          editing.generation,
          ReplaceAll("text \{self.steps}"),
          test_time(5000.0 + self.steps.to_double()),
        ),
      )
    17 => {
      if random(3) == 0 {
        self.account = [None, Some(1), Some(2)][random(3)]
      }
      self.log.push("account \{@debug.to_string(self.account)}")
      self.send(VisibilityChanged(false))
    }
    18 =>
      match model.failed_download() {
        Some(id) => self.send(DownloadRequested(id))
        None =>
          if model.active_doc() is Some(doc) && model.workspace.is_visible(doc) {
            self.send(
              match doc.sync_phase() {
                Some(UpdateAvailable | DeletedInCloud(..)) =>
                  AcceptRemote(doc.id)
                Some(_) => RetryDocument(doc.id)
                None => StartSync(doc.id)
              },
            )
          }
      }
    19 =>
      if model.page is OpeningNew(_, _) {
        self.can_create = true
        self.goal = if is_index { self.goal } else { None }
        self.send(RetryOpeningNewCreation, opens=true)
      } else if random(4) == 0 {
        self.send(LogoutRequested)
      } else if random(4) == 0 && self.cloud.get(id) is Some((n, revision, _)) {
        let text = if random(2) == 0 { Some("# Theirs") } else { None }
        self.log.push("others change \{id} \{@debug.to_string(text)}")
        self.cloud[id] = (n, revision + 1.0, text)
      }
    _ => ()
  }
}

///|
/// Everything is answered well, and the person answers what they are asked.
fn Walk::come_to_rest(self : Walk) -> Unit raise {
  self.can_create = true
  self.log.push("rest")
  if self.model.page is OpeningNew(_, _) {
    self.goal = if self.model.place is Index(_) { self.goal } else { None }
    self.send(RetryOpeningNewCreation, opens=true)
  }
  if self.model.confirming is Some(_) {
    self.send(DeleteCancelled)
  }
  if self.model.page is Editing({ composing: true, generation, .. }) {
    self.send(CompositionEnded(generation))
  }
  for _ in 0..<200 {
    if !self.urls.is_empty() {
      self.tell_url()
    } else if !self.imports.is_empty() {
      self.finish_import(0, works=false)
    } else if !self.io.is_empty() {
      self.reply(0, works=true)
    } else {
      break
    }
  } nobreak {
    fail("never at rest")
  }
  self.check()
  let model = self.model
  if model.place.waits_for() is Some(id) {
    assert_true(
      model.failed_download() == Some(id) ||
      (model.place is Index(_) && resolve_route(model, id) is Unavailable) ||
      (model.workspace.find(id) is Some(doc) && doc.is_deleting()),
      msg="waits for nothing",
    )
  } else {
    assert_true(self.goal is None, msg="what the person asked for was dropped")
  }
  assert_false(model.place is Editor(Linked(_)))
}

///|
test "random events never separate the URL, the place and the document" {
  for seed in FIRST_WALK..<(FIRST_WALK + WALKS) {
    let walk = Walk::start(seed, embedded=seed % 5 == 0)
    try {
      for _ in 0..<40 {
        walk.steps += 1
        walk.can_create = (walk.random)(walk.failure_rate) > 0
        match (walk.random)(5) {
          0 | 1 => walk.act()
          2 if !walk.urls.is_empty() => walk.tell_url()
          3 if !walk.imports.is_empty() =>
            walk.finish_import(
              (walk.random)(walk.imports.length()),
              works=(walk.random)(3) > 0,
            )
          _ if !walk.io.is_empty() =>
            walk.reply(
              (walk.random)(walk.io.length()),
              works=(walk.random)(5) > 0,
            )
          _ => ()
        }
      }
      walk.come_to_rest()
    } catch {
      error => fail("walk \{seed}: \{walk.log.join("; ")}: \{error}")
    }
  }
}
