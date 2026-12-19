///|
#derive(Eq)
priv enum AccountStatus {
  Checking
  SignedOut
  SignedIn(String)
  SigningOut(String)
  SignOutUnconfirmed(String)
  Unavailable
  SyncUnavailable
}

///|
#derive(Eq)
priv enum LocalDurability {
  NotStarted
  Saving
  Stored
  NotStored
}

///|
#derive(Eq)
priv enum DocumentSync {
  DeviceOnly
  SyncAvailable(@documents.StartSync)
  Linking
  Unavailable
  Linked
}

///|
priv enum SyncIntent {
  RetryAccount
  StartSync(@documents.StartSync)
  AcceptRemote(@documents.AcceptRemote)
  RetrySync(@sync.Retry)
  RetrySelection(@sync.SelectionRetry)
}

///|
fn account_status(sync : @sync.State) -> AccountStatus {
  match sync.session() {
    @sync.Session::Resolving(_) => Checking
    NoAccount => SignedOut
    Current(_, _) if sync.observation() is @sync.Observation::Unavailable =>
      SyncUnavailable
    Current(_, name) => SignedIn(name)
    Revoking(attempt) => SigningOut(attempt.name())
    LogoutUnconfirmed(attempt) => SignOutUnconfirmed(attempt.name())
    SessionUnavailable => Unavailable
  }
}

///|
fn local_durability(
  editing : EditingDocument,
  key : @documents.Key,
) -> LocalDurability? {
  match editing.documents.save_status(key) {
    Some(Clean) if editing.documents.is_ephemeral_new(key) => Some(NotStarted)
    Some(Clean) => Some(Stored)
    Some(SaveFailed(_)) => Some(NotStored)
    Some(@documents.SaveStatus::Unsaved) => Some(Saving)
    None => None
  }
}

///|
fn document_durability(model : Model) -> LocalDurability? {
  guard model.page is Editing(editing) else { return None }
  local_durability(editing, editing.activation.key)
}

///|
fn document_replica_persistence(model : Model) -> @replica_persistence.Status? {
  guard model.page is Editing(editing) &&
    editing.documents.replica_owner(editing.activation.key)
    is Some((account, document_id)) else {
    return None
  }
  Some(model.replication.status(account, document_id))
}

///|
fn document_sync(model : Model) -> DocumentSync? {
  guard model.page is Editing(editing) else { return None }
  let key = editing.activation.key
  match key {
    @documents.Key::Source(_) =>
      Some(
        match model.sync().session() {
          @sync.Session::Current(account, _) =>
            match editing.documents.sync_start(key, account) {
              @documents.SyncStart::Ready(action) => SyncAvailable(action)
              Starting => Linking
              Unavailable => DeviceOnly
            }
          _ => DeviceOnly
        },
      )
    Replica(account, document_id) =>
      if editing.documents.snapshot().replica(account, document_id) is Some(_) &&
        model.sync().session() is @sync.Session::Current(current, _) &&
        current == account {
        Some(Linked)
      } else {
        Some(Unavailable)
      }
  }
}

///|
fn current_replica(
  model : Model,
) -> (
  EditingDocument,
  @source_repository.DocumentId,
  @source_repository.DocumentReplica,
)? {
  guard model.page is Editing(editing) &&
    editing.activation.key is @documents.Key::Replica(account, document_id) &&
    editing.documents.snapshot().replica(account, document_id) is Some(durable) &&
    model.sync().session() is @sync.Session::Current(current, _) &&
    current == account else {
    return None
  }
  Some((editing, document_id, durable))
}

///|
fn document_remote_state(model : Model) -> @documents.RemoteState? {
  guard current_replica(model) is Some((editing, document_id, durable)) else {
    return None
  }
  Some(
    editing.documents.remote_state(
      model.replication.head(durable),
      model.sync().remote_head(document_id),
    ),
  )
}

///|
fn document_sync_activity(model : Model) -> @sync.Activity? {
  guard current_replica(model) is Some((_, _, durable)) else { return None }
  Some(model.replication.activity(durable))
}

///|
fn selection_activity(model : Model) -> @sync.SelectionActivity {
  model.sync().selection_activity()
}

///|
fn sync_status_label(text : String) -> @rabbita.Html {
  @html.span(hidden=text.is_empty(), class="min-w-0 px-1.5 py-1", text)
}

///|
fn sync_status_button(
  text : String,
  message : SyncIntent?,
  emit : @rabbita.Emit[SyncIntent],
) -> @rabbita.Html {
  @html.button(
    type_="button",
    hidden=message is None,
    class="min-h-8 shrink-0 cursor-pointer rounded-md border border-lm-rule bg-transparent px-2 py-1 text-xs text-lm-muted transition-colors duration-150 hover:bg-lm-foundation hover:text-lm-ink focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-lm-accent max-[641px]:min-h-11",
    on_click?=message.map(m => emit(m)),
    text,
  )
}

///|
fn account_status_view(
  status : AccountStatus,
  emit : @rabbita.Emit[SyncIntent],
) -> @rabbita.Html {
  match status {
    SyncUnavailable =>
      sync_status_button("Retry document connection", Some(RetryAccount), emit)
    _ => @html.nothing
  }
}

///|
fn local_durability_view(durability : LocalDurability?) -> @rabbita.Html {
  match durability {
    Some(NotStored) => sync_status_label("Not saved on this device")
    _ => @html.nothing
  }
}

///|
fn save_indicator(
  durability : LocalDurability?,
  persistence : @replica_persistence.Status?,
) -> @rabbita.Html {
  let (label, icon) = match durability {
    None | Some(NotStarted) =>
      (
        "",
        @html.span(
          hidden=true,
          attrs=@html.Attrs::build().aria_hidden("true"),
          @html.nothing,
        ),
      )
    Some(NotStored) => ("Not saved", @view.unsaved_icon("block size-4"))
    Some(Saving) if persistence is Some(Retryable(_, _)) =>
      ("Not saved", @view.unsaved_icon("block size-4"))
    Some(Saving) => ("Saving on this device", @view.saving_icon("block size-4"))
    Some(Stored) => ("Saved on this device", @view.saved_icon("block size-4"))
  }
  @html.span(
    class="loomark-save-status inline-flex h-9 shrink-0 items-center",
    title=label,
    attrs=@html.Attrs::build()
      .role("status")
      .aria_live("polite")
      .aria_atomic("true")
      .aria_label(label),
    [icon, @html.span(class="loomark-save-caption", label)],
  )
}

///|
fn remote_state_view(
  remote : @documents.RemoteState?,
  emit : @rabbita.Emit[SyncIntent],
) -> @rabbita.Html {
  match remote {
    Some(Diverged) => sync_status_label("Conflicting changes")
    Some(DeletedRemotely) => sync_status_label("Deletion pending")
    Some(UpdateAvailable(action)) =>
      sync_status_button("Open update", Some(AcceptRemote(action)), emit)
    Some(DeletionAvailable(action)) =>
      sync_status_button(
        "Remove deleted document",
        Some(AcceptRemote(action)),
        emit,
      )
    _ => @html.nothing
  }
}

///|
fn replica_persistence_view(
  persistence : @replica_persistence.Status?,
) -> @rabbita.Html {
  match persistence {
    Some(Retryable(_, _)) =>
      sync_status_label("Sync information was not saved on this device.")
    _ => @html.nothing
  }
}

///|
fn activity_view(
  activity : @sync.Activity?,
  durability : LocalDurability?,
  emit : @rabbita.Emit[SyncIntent],
) -> @rabbita.Html {
  match activity {
    Some(Retryable(action)) =>
      @html.div(class="flex flex-col items-start gap-1", [
        sync_status_label(
          if durability is Some(Stored) {
            "Saved on this device. Sync failed."
          } else {
            "Sync failed."
          },
        ),
        sync_status_button("Retry sync", Some(RetrySync(action)), emit),
      ])
    Some(Blocked) => sync_status_label("Sync paused")
    _ => @html.nothing
  }
}

///|
fn selection_activity_view(
  activity : @sync.SelectionActivity,
  emit : @rabbita.Emit[SyncIntent],
) -> @rabbita.Html {
  match activity {
    Retryable(action) =>
      sync_status_button("Retry opening", Some(RetrySelection(action)), emit)
    _ => @html.nothing
  }
}

///|
fn render_document_sync(
  sync : DocumentSync?,
  emit : @rabbita.Emit[SyncIntent],
) -> @rabbita.Html {
  match sync {
    Some(SyncAvailable(action)) =>
      sync_status_button("Sync", Some(StartSync(action)), emit)
    _ => @html.nothing
  }
}

///|
fn sync_attention_view(
  remote : @documents.RemoteState?,
  persistence : @replica_persistence.Status?,
  activity : @sync.Activity?,
  emit : @rabbita.Emit[SyncIntent],
) -> (@rabbita.Html, Bool) {
  let (notice, action) : (String, (String, SyncIntent)?) = match remote {
    Some(@documents.RemoteState::UpdateAvailable(action)) =>
      ("", Some(("Open update", AcceptRemote(action))))
    Some(@documents.RemoteState::DeletionAvailable(action)) =>
      ("", Some(("Remove deleted document", AcceptRemote(action))))
    Some(@documents.RemoteState::Diverged) => ("Conflicting changes", None)
    Some(@documents.RemoteState::DeletedRemotely) => ("Deletion pending", None)
    _ =>
      match (persistence, activity) {
        (Some(@replica_persistence.Status::Retryable(_, _)), _) => ("", None)
        (_, Some(@sync.Activity::Retryable(action))) =>
          ("", Some(("Retry sync", RetrySync(action))))
        _ => ("", None)
      }
  }
  let (action_label, message) = match action {
    Some((label, message)) => (label, Some(message))
    None => ("", None)
  }
  (
    @html.fragment([
      sync_status_label(notice),
      sync_status_button(action_label, message, emit),
    ]),
    !notice.is_empty() || action is Some(_),
  )
}

///|
fn sync_status_view(
  account : @rabbita.Html,
  durability : @rabbita.Html,
  persistence : @rabbita.Html,
  sync : @rabbita.Html,
  remote : @rabbita.Html,
  activity : @rabbita.Html,
  opening : @rabbita.Html,
) -> @rabbita.Html {
  @html.div(
    class="loomark-menu-attention flex min-w-0 flex-col items-start gap-1 text-xs text-lm-muted empty:hidden",
    attrs=@html.Attrs::build().role("status").aria_live("polite"),
    [account, durability, persistence, sync, remote, activity, opening],
  )
}
