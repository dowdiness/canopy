///|
/// The core as one browser, for `simulation_wbtest.mbt`.
priv struct Device {
  mut workspace : Workspace
  ids : IdGen
  outbox : Outbox
  /// What the person waits for. The core forgets it when the account is checked,
  /// and the application asks again.
  mut asked : DocumentId?
  owner : AccountId
}

///|
/// The storage of a device that has one synchronized document at revision 1.
fn Device::disk_with(
  id : DocumentId,
  account : AccountId,
  text : String,
) -> Map[String, String] {
  let time = test_time(100.0)
  let baseline = Baseline::Present(test_rev(1.0), text, time)
  let record = {
    ..Record::on_device(id, text, time),
    replica: Some({ account, baseline, pending: None, }),
  }
  Map([(id.value(), record.encode())])
}

///|
fn Device::start(
  disk : Map[String, String],
  ids : IdGen,
  outbox : Outbox,
) -> Device raise {
  let device = {
    workspace: Workspace::empty(),
    ids,
    outbox,
    asked: None,
    owner: test_account("user-1"),
  }
  let docs = []
  for id, stored in disk {
    guard Record::decode(stored) is Some(record) && record.id.value() == id else {
      fail("stored document does not decode")
    }
    docs.push(record)
  }
  device.respond(Opened(Ok(docs)))
  device
}

///|
fn Device::respond(self : Device, response : Response) -> Unit {
  self.apply(self.workspace.apply_response(response, ids=self.ids))
  self.settle_asked()
}

///|
/// What the application does for the document that its URL names.
fn Device::settle_asked(self : Device) -> Unit {
  guard self.asked is Some(id) &&
    self.workspace.opening() is NotOpening &&
    !self.workspace.is_rechecking() &&
    self.workspace.current_account() is Some(account) else {
    return
  }
  if self.workspace.is_remote_only(id) {
    self.apply(self.workspace.open_remote(id, ids=self.ids))
  } else if self.workspace.catalog_status() is Ready || account != self.owner {
    self.asked = None
  }
}

///|
fn Device::apply(self : Device, transition : Transition) -> Unit {
  self.workspace = transition.workspace
  for event in transition.events {
    match event {
      Forked(original, recovery) =>
        self.outbox.news.push(Forked(original~, recovery~))
      RemoteOpened(id) => {
        self.asked = None
        self.outbox.news.push(Opened(id))
      }
      NotRemoved(id) => self.outbox.news.push(NotRemoved(id))
      Removed(id) => self.outbox.news.push(Removed(id))
      _ => ()
    }
  }
  for effect in transition.io {
    self.perform(effect)
  }
}

///|
fn Device::perform(self : Device, effect : IoEffect) -> Unit {
  let { writes, requests, timers, .. } = self.outbox
  match effect {
    Write(id, record) =>
      writes.push({
        what: match record {
          Some(record) => "save \{record.text}"
          None => "remove \{id.value()}"
        },
        changes: [(id.value(), record.map(Record::encode))],
        done: ok => self.respond(Written(id, ok)),
      })
    ScheduleAutosave(id, timer) =>
      timers.push(() => self.respond(AutosaveElapsed(id, timer)))
    ResolveAccount(check) =>
      requests.push(
        WhoAmI(result => self.respond(AccountResolved(check, result))),
      )
    SignOut => requests.push(SignOut(ok => self.respond(LogoutCompleted(ok))))
    Discover(account) =>
      requests.push(
        List(account, result => {
          self.respond(DiscoveryCompleted(account, result))
        }),
      )
    Read(account, id, request) =>
      requests.push(
        Read(account, id, result => {
          self.respond(ReadCompleted(id, request, result))
        }),
      )
    Send(account, id, operation, request) =>
      requests.push(
        Send(account, id, operation, result => {
          self.respond(SendCompleted(id, request, result))
        }),
      )
  }
}

///|
fn Device::account(self : Device) -> AccountId? {
  self.workspace.current_account()
}

///|
fn Device::sign_out_failed(self : Device) -> Bool {
  self.workspace.session() is SignOutFailed(_, _)
}

///|
/// Every document on this device, also of other accounts and while deleting.
fn Device::documents(self : Device) -> Array[Seen] {
  self.workspace
  .docs()
  .map(doc => {
    id: doc.id,
    text: doc.text(),
    visible: self.workspace.is_visible(doc),
    deleting: doc.is_deleting(),
    storing: match self.workspace.save_state(doc) {
      Saved => Stored
      Dirty | Saving => NotYet
      SaveFailed => WriteFailed
    },
    sync: doc
    .sync_phase()
    .map(phase => {
      match phase {
        Ready => InSync
        Sending => Busy
        RetryWait => Offline
        Paused(_) => TooLarge
        UpdateAvailable => Newer(deleted=false, typed=false)
        DeletedInCloud(edited~) => Newer(deleted=true, typed=edited)
      }
    }),
  })
  .collect()
}

///|
fn Device::opening(self : Device) -> Opening {
  match self.workspace.opening() {
    NotOpening =>
      match self.asked {
        None => Nothing
        Some(id) if self.workspace.catalog_status() is Unavailable => Failed(id)
        Some(id) => UnderWay(id)
      }
    Opening(id) => UnderWay(id)
    OpenFailed(id) => Failed(id)
  }
}

///|
fn Device::type_text(
  self : Device,
  id : DocumentId,
  text : String,
  time : ChangeTime,
) -> Unit {
  self.apply(self.workspace.edit(id, text, time))
}

///|
fn Device::create(
  self : Device,
  id : DocumentId,
  text : String,
  time : ChangeTime,
) -> Unit {
  self.apply(self.workspace.create_doc(id, text, time).unwrap())
}

///|
fn Device::delete(self : Device, id : DocumentId) -> Unit {
  self.apply(self.workspace.delete(id, ids=self.ids))
}

///|
fn Device::link_to_account(self : Device, id : DocumentId) -> Unit {
  self.apply(self.workspace.link_to_account(id, ids=self.ids))
}

///|
fn Device::accept_newer(self : Device, id : DocumentId) -> Unit {
  self.apply(self.workspace.accept_remote(id, ids=self.ids))
}

///|
fn Device::retry_sync(self : Device, id : DocumentId) -> Unit {
  self.apply(self.workspace.retry(id, ids=self.ids))
}

///|
fn Device::retry_save(self : Device, id : DocumentId) -> Unit {
  self.apply(self.workspace.retry(id, ids=self.ids))
}

///|
fn Device::open(self : Device, id : DocumentId) -> Unit {
  if self.workspace.opening() is OpenFailed(failed) && failed == id {
    self.apply(self.workspace.open_remote(id, ids=self.ids))
    self.settle_asked()
  } else if self.asked != Some(id) {
    self.workspace = self.workspace.cancel_open()
    self.asked = Some(id)
    self.settle_asked()
  }
}

///|
fn Device::cancel_open(self : Device) -> Unit {
  self.asked = None
  self.workspace = self.workspace.cancel_open()
}

///|
/// Look again who is signed in and what the cloud has.
fn Device::recheck(self : Device) -> Unit {
  self.apply(self.workspace.recheck_account())
}

///|
fn Device::retry_account(self : Device) -> Unit {
  self.apply(self.workspace.retry_account())
}

///|
fn Device::sign_out(self : Device) -> Unit {
  self.cancel_open()
  self.apply(self.workspace.begin_logout())
}
