///|
#derive(Eq)
priv enum LocalDurability {
  NotStarted
  Saving
  Stored
  NotStored
}

///|
priv enum SyncIntent {
  RetryAccount
  StartSync(DocumentId)
  AcceptRemote(DocumentId)
  RetrySync(DocumentId)
  RetrySave(DocumentId)
  RetryOpen(DocumentId)
}

///|
#derive(Eq)
priv struct SyncStatusInput {
  catalog_unavailable : Bool
  doc_id : DocumentId?
  durability : LocalDurability?
  can_link : Bool
  sync : @workspace.SyncState?
  open_failed : DocumentId?
}

///|
fn doc_durability(doc : Doc) -> LocalDurability {
  match doc.save {
    Saved if doc.ephemeral && doc.text == "" => NotStarted
    Saved => Stored
    Dirty | Saving(_) => Saving
    SaveFailed => NotStored
  }
}

///|
fn document_durability(model : Model) -> LocalDurability? {
  model.active_doc().map(doc_durability)
}

///|
fn sync_status_input(model : Model) -> SyncStatusInput {
  let doc = model.active_doc()
  let signed_in = model.workspace.current_account()
  let can_link = match (doc, signed_in) {
    (Some(d), Some(_)) =>
      d.account is None && !(d.ephemeral && d.text == "") && !d.deleting
    _ => false
  }
  {
    catalog_unavailable: model.workspace.session is SignedIn(_, _) &&
    model.workspace.catalog_status is Unavailable,
    doc_id: doc.map(d => d.id),
    durability: doc.map(doc_durability),
    can_link,
    sync: doc.map(d => d.sync),
    open_failed: model.workspace.open_failed,
  }
}

///|
fn sync_status_label(text : String) -> Html {
  @html.span(hidden=text.is_empty(), class="min-w-0 px-1.5 py-1", text)
}

///|
fn sync_status_button(
  text : String,
  message : SyncIntent?,
  emit : Emit[SyncIntent],
) -> Html {
  @html.button(
    type_="button",
    hidden=message is None,
    class="min-h-8 shrink-0 cursor-pointer rounded-md border border-lm-rule bg-transparent px-2 py-1 text-xs text-lm-muted transition-colors duration-150 hover:bg-lm-foundation hover:text-lm-ink focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-lm-accent max-[641px]:min-h-11",
    on_click?=message.map(m => emit(m)),
    text,
  )
}

///|
fn save_indicator(durability : LocalDurability?) -> Html {
  let (label, icon) = match durability {
    None | Some(NotStarted) =>
      (
        "",
        @html.span(
          hidden=true,
          attrs=Attrs::build().aria_hidden("true"),
          @html.nothing,
        ),
      )
    Some(NotStored) => ("Not saved", @view.unsaved_icon("block size-4"))
    Some(Saving) => ("Saving on this device", @view.saving_icon("block size-4"))
    Some(Stored) => ("Saved on this device", @view.saved_icon("block size-4"))
  }
  @html.span(
    class="loomark-save-status inline-flex h-9 shrink-0 items-center",
    title=label,
    attrs=Attrs::build()
      .role("status")
      .aria_live("polite")
      .aria_atomic("true")
      .aria_label(label),
    [icon, @html.span(class="loomark-save-caption", label)],
  )
}

///|
fn render_sync_status(input : SyncStatusInput, emit : Emit[SyncIntent]) -> Html {
  let account = if input.catalog_unavailable {
    sync_status_button("Retry document connection", Some(RetryAccount), emit)
  } else {
    @html.nothing
  }
  let durability = match (input.durability, input.doc_id) {
    (Some(NotStored), Some(id)) =>
      @html.div(class="flex flex-col items-start gap-1", [
        sync_status_label("Not saved on this device"),
        sync_status_button("Retry save", Some(RetrySave(id)), emit),
      ])
    _ => @html.nothing
  }
  let link = match (input.can_link, input.doc_id) {
    (true, Some(id)) => sync_status_button("Sync", Some(StartSync(id)), emit)
    _ => @html.nothing
  }
  let sync_view = match (input.sync, input.doc_id) {
    (Some(UpdateAvailable(_, Present(_, _, _))), Some(id)) =>
      sync_status_button("Open update", Some(AcceptRemote(id)), emit)
    (Some(UpdateAvailable(_, Deleted(_) | Missing)), Some(id)) =>
      sync_status_button(
        "Remove deleted document",
        Some(AcceptRemote(id)),
        emit,
      )
    (Some(Diverged(_, Present(_, _, _))), Some(id)) =>
      @html.div(class="flex flex-col items-start gap-1", [
        sync_status_label("Conflicting changes"),
        sync_status_button("Open remote version", Some(AcceptRemote(id)), emit),
      ])
    (Some(Diverged(_, Deleted(_) | Missing)), Some(id)) =>
      @html.div(class="flex flex-col items-start gap-1", [
        sync_status_label("Deletion pending"),
        sync_status_button(
          "Remove deleted document",
          Some(AcceptRemote(id)),
          emit,
        ),
      ])
    (Some(Failed(_, _, true)), Some(id)) =>
      @html.div(class="flex flex-col items-start gap-1", [
        sync_status_label(
          if input.durability is Some(Stored) {
            "Saved on this device. Sync failed."
          } else {
            "Sync failed."
          },
        ),
        sync_status_button("Retry sync", Some(RetrySync(id)), emit),
      ])
    (Some(Failed(_, _, false)), _) => sync_status_label("Sync paused")
    _ => @html.nothing
  }
  let opening = match input.open_failed {
    Some(id) => sync_status_button("Retry opening", Some(RetryOpen(id)), emit)
    None => @html.nothing
  }
  @html.div(
    class="loomark-menu-attention flex min-w-0 flex-col items-start gap-1 text-xs text-lm-muted empty:hidden",
    attrs=Attrs::build().role("status").aria_live("polite"),
    [account, durability, link, sync_view, opening],
  )
}

///|
fn render_sync_attention(
  input : SyncStatusInput,
  emit : Emit[SyncIntent],
) -> (Html, Bool) {
  let (notice, action) : (String, (String, SyncIntent)?) = match
    (input.sync, input.doc_id) {
    (Some(UpdateAvailable(_, Present(_, _, _))), Some(id)) =>
      ("", Some(("Open update", AcceptRemote(id))))
    (Some(UpdateAvailable(_, Deleted(_) | Missing)), Some(id)) =>
      ("", Some(("Remove deleted document", AcceptRemote(id))))
    (Some(Diverged(_, Present(_, _, _))), _) => ("Conflicting changes", None)
    (Some(Diverged(_, Deleted(_) | Missing)), _) => ("Deletion pending", None)
    (Some(Failed(_, _, true)), Some(id)) =>
      ("", Some(("Retry sync", RetrySync(id))))
    _ => ("", None)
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
