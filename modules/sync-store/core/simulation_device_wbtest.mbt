///|
/// The core as one browser, for `simulation_wbtest.mbt`.
priv struct Device {
  mut workspace : Workspace
  ids : IdGen
  outbox : Outbox
  /// What the person waits for. The application remembers it, not the core.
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
    let record = Record::decode(stored)
    assert_eq(record.id.value(), id)
    docs.push(record)
  }
  device.respond(Opened(Some({ records: docs, unreadable: {}, })))
  device
}

///|
fn Device::respond(self : Device, response : Response) -> Unit {
  self.apply(self.workspace.apply_response(response, ids=self.ids))
  self.settle_asked()
}

///|
/// What the application does for the document that the person waits for.
fn Device::settle_asked(self : Device) -> Unit {
  guard self.asked is Some(id) else { return }
  if self.workspace.find(id) is Some(doc) && self.workspace.is_visible(doc) {
    self.asked = None
    self.outbox.news.push(Opened(id))
  } else if self.workspace.is_remote_only(id) {
    if self.workspace.download_state(id) is Some(NotStarted) {
      self.apply(self.workspace.download(id))
    }
  } else if self.workspace.current_account() is Some(account) &&
    (self.workspace.catalog_status() is Ready || account != self.owner) {
    self.asked = None
  }
}

///|
fn Device::apply(self : Device, transition : Transition) -> Unit {
  self.workspace = transition.workspace
  for event in transition.events {
    match event {
      NotRemoved(id) => self.outbox.news.push(NotRemoved(id))
      Deleted(id) => self.outbox.news.push(Deleted(id))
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
    Write(id, expected~, record~) =>
      writes.push({
        what: match record {
          Some(record) => "save \{record.text}"
          None => "remove \{id.value()}"
        },
        key: id.value(),
        expected: expected.map(Record::encode),
        value: record.map(Record::encode),
        done: result => self.respond(Written(id, result)),
      })
    Reread => self.outbox.rereads.push(stored => self.respond(Reread(stored)))
    ScheduleAutosave(id, timer) =>
      timers.push(() => self.respond(AutosaveElapsed(id, timer)))
    ResolveAccount(check) =>
      requests.push(
        WhoAmI(result => self.respond(AccountResolved(check, result))),
      )
    SignOut => requests.push(SignOut(ok => self.respond(LogoutCompleted(ok))))
    Discover(account, request) =>
      requests.push(
        List(account, result => {
          self.respond(DiscoveryCompleted(request, result))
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
    storing: match doc.save_state() {
      Saved => Stored
      Saving => NotYet
      SaveFailed => WriteFailed
    },
    sync: doc
    .sync_phase()
    .map(phase => {
      match phase {
        Ready => InSync
        Sending => Busy
        RetryWait => Offline
        TooLarge => TooLarge
        UpdateAvailable => Newer(deleted=false, typed=false)
        DeletedInCloud(edited~) => Newer(deleted=true, typed=edited)
      }
    }),
  })
  .collect()
}

///|
fn Device::opening(self : Device) -> Opening {
  guard self.asked is Some(id) else { return Nothing }
  match self.workspace.download_state(id) {
    Some(DownloadFailed) => Failed(id)
    None if self.workspace.catalog_status() is Unavailable => Failed(id)
    _ => UnderWay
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
  self.apply(self.workspace.create_doc(id, text, time))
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
  self.asked = Some(id)
  self.apply(self.workspace.download(id))
  self.settle_asked()
}

///|
fn Device::cancel_open(self : Device) -> Unit {
  self.asked = None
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
