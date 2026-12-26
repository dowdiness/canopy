///|
/// The core as one browser, for `simulation_wbtest.mbt`.
priv struct Device {
  mut workspace : Workspace
  ids : IdGen
  outbox : Outbox
  /// What the person waits for. The core forgets it when the account is checked,
  /// and the application asks again.
  mut asked : DocumentId?
}

///|
/// The storage of a device that has one synchronized document at revision 1.
fn Device::disk_with(
  id : DocumentId,
  account : AccountId,
  text : String,
) -> Map[String, String] raise {
  let time = test_time(100.0)
  let doc = StoredDoc::of_account(
    id,
    account,
    text,
    time,
    baseline=Present(test_rev(1.0), text, time),
  )
  Map([(doc_storage_key(doc), encode_doc(doc))])
}

///|
fn Device::start(
  disk : Map[String, String],
  ids : IdGen,
  outbox : Outbox,
) -> Device raise {
  let device = { workspace: Workspace::empty(), ids, outbox, asked: None, }
  let docs = []
  for key, stored in disk {
    guard decode_storage_entry(key, stored) is Some(doc) else {
      fail("stored document does not decode")
    }
    docs.push(doc)
  }
  device.respond(Opened(Ok(docs)))
  device.perform(ResolveAccount)
  device
}

///|
fn Device::respond(self : Device, response : Response) -> Unit raise {
  self.apply(self.workspace.apply_response(response, ids=self.ids))
  if (
      response is RemoteFetched(_, _, Found(Deleted(_) | Missing), Some(_)) &&
      self.workspace.remote_open() is Idle
    ) ||
    (
      self.workspace.current_account() is Some(account) &&
      account != test_account("user-1")
    ) {
    self.asked = None
  }
  // The core also reports it while nobody is signed in.
  if self.asked is Some(id) &&
    self.workspace.find(id) is Some(doc) &&
    self.workspace.is_visible(doc) {
    self.asked = None
    self.outbox.news.push(Opened(id))
  }
  if self.asked is Some(id) &&
    self.workspace.remote_open() is Idle &&
    self.workspace.current_account() is Some(_) &&
    !self.workspace.is_rechecking() {
    self.apply(self.workspace.open_remote(id))
  }
}

///|
fn Device::apply(self : Device, transition : Transition) -> Unit {
  self.workspace = transition.workspace
  for event in transition.events {
    match event {
      Forked(original, recovery) =>
        self.outbox.news.push(Forked(original~, recovery~))
      DeleteSaveFailed(id) | DeleteCompleted(id, false) =>
        self.outbox.news.push(NotRemoved(id))
      DeleteCompleted(id, true) => self.outbox.news.push(Removed(id))
      _ => ()
    }
  }
  for effect in transition.io {
    self.perform(effect)
  }
}

///|
fn stored_changes(doc : StoredDoc) -> Array[(String, String?)] {
  let changes = [(doc_storage_key(doc), Some(encode_doc(doc)))]
  if superseded_storage_key(doc) is Some(key) {
    changes.push((key, None))
  }
  changes
}

///|
fn Device::perform(self : Device, effect : IoEffect) -> Unit {
  let { writes, requests, timers, .. } = self.outbox
  match effect {
    SaveDoc(request, doc) =>
      writes.push({
        what: "save \{doc.text}",
        changes: stored_changes(doc),
        done: ok => self.respond(DocSaved(request, doc.id, ok)),
      })
    CommitFork(request, recovery, original) =>
      writes.push({
        what: "save recovery \{recovery.text}",
        changes: [..stored_changes(recovery), ..stored_changes(original)],
        done: ok => {
          self.respond(ForkCommitted(request, original.id, recovery.id, ok))
        },
      })
    DeleteDoc(request, id, account) =>
      writes.push({
        what: "remove \{id.value()}",
        changes: [
          (
            match account {
              Some(account) => replica_storage_key(account, id)
              None => local_storage_key(id)
            },
            None,
          ),
        ],
        done: ok => self.respond(DocDeleted(request, id, ok)),
      })
    ScheduleAutosave(id, seq) =>
      timers.push(() => self.respond(AutosaveElapsed(id, seq)))
    ResolveAccount =>
      requests.push(WhoAmI(result => self.respond(AccountResolved(result))))
    SignOut => requests.push(SignOut(ok => self.respond(LogoutCompleted(ok))))
    Discover(account) =>
      requests.push(
        List(account, result => {
          self.respond(DiscoveryCompleted(account, result))
        }),
      )
    FetchRemote(account, id, generation) =>
      requests.push(
        Read(account, id, result => {
          self.respond(RemoteFetched(account, id, result, generation))
        }),
      )
    Deliver(account, id, operation) =>
      requests.push(
        Send(account, id, operation.operation(), result => {
          self.respond(DeliveryCompleted(account, id, operation.id, result))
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
    text: doc.text,
    visible: self.workspace.is_visible(doc),
    deleting: doc.is_deleting(),
    storing: match doc.save_state() {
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
        UpdateAvailable(remote) =>
          Newer(deleted=remote is Deleted(_), typed=false)
        Diverged(remote) => Newer(deleted=remote is Deleted(_), typed=true)
      }
    }),
  })
  .collect()
}

///|
fn Device::opening(self : Device) -> Opening {
  match self.workspace.remote_open() {
    Idle => self.asked.map_or(Nothing, id => UnderWay(id))
    Fetching(id) | Committing({ id, .. }, _) => UnderWay(id)
    Failed(id) => Failed(id)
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
  self.apply(self.workspace.retry_sync(id, ids=self.ids))
}

///|
fn Device::retry_save(self : Device, id : DocumentId) -> Unit {
  self.apply(self.workspace.retry_save(id, ids=self.ids))
}

///|
fn Device::open(self : Device, id : DocumentId) -> Unit {
  self.asked = Some(id)
  self.apply(self.workspace.open_remote(id))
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
