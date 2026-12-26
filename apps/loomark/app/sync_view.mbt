///|
#derive(Eq)
priv struct SyncStatusInput {
  catalog_unavailable : Bool
  doc_id : DocumentId?
  save_state : SaveState?
  can_link : Bool
  sync : @sync_core.SyncPhase?
  open_failed : DocumentId?
}

///|
/// `None` for a blank document that nobody typed into yet.
fn active_save_state(model : Model) -> SaveState? {
  model.active_doc().map(doc => model.workspace.save_state(doc))
}

///|
fn sync_status_input(model : Model) -> SyncStatusInput {
  let doc = model.active_doc()
  let can_link = match (doc, model.workspace.current_account()) {
    (Some(d), Some(_)) => d.account() is None && !d.is_deleting()
    _ => false
  }
  {
    catalog_unavailable: model.workspace.session() is SignedIn(_, _, ..) &&
    model.workspace.catalog_status() is Unavailable,
    doc_id: doc.map(d => d.id),
    save_state: active_save_state(model),
    can_link,
    // Nothing can be done about it without its account.
    sync: doc
    .filter(doc => model.workspace.is_visible(doc))
    .bind(doc => doc.sync_phase()),
    open_failed: model.failed_download(),
  }
}

///|
fn sync_status_label(text : String) -> Html {
  @html.span(hidden=text.is_empty(), class="min-w-0 px-1.5 py-1", text)
}

///|
fn sync_status_button(text : String, message : Msg?, emit : Emit[Msg]) -> Html {
  @html.button(
    type_="button",
    hidden=message is None,
    class="min-h-8 shrink-0 cursor-pointer rounded-md border border-lm-rule bg-transparent px-2 py-1 text-xs text-lm-muted transition-colors duration-150 hover:bg-lm-foundation hover:text-lm-ink focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-lm-accent max-[641px]:min-h-11",
    on_click?=message.map(m => emit(m)),
    text,
  )
}

///|
fn sync_status_block(
  notice : String,
  button : String,
  msg : Msg,
  emit : Emit[Msg],
) -> Html {
  @html.div(class="flex flex-col items-start gap-1", [
    sync_status_label(notice),
    sync_status_button(button, Some(msg), emit),
  ])
}

///|
fn save_indicator(save_state : SaveState?) -> Html {
  let (label, icon) = match save_state {
    None =>
      (
        "",
        @html.span(
          hidden=true,
          attrs=Attrs::build().aria_hidden("true"),
          @html.nothing,
        ),
      )
    Some(SaveFailed) => ("Not saved", @view.unsaved_icon("block size-4"))
    Some(Saving) => ("Saving on this device", @view.saving_icon("block size-4"))
    Some(Saved) => ("Saved on this device", @view.saved_icon("block size-4"))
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
fn render_sync_status(input : SyncStatusInput, emit : Emit[Msg]) -> Html {
  let account = if input.catalog_unavailable {
    sync_status_button("Retry document connection", Some(RetryAccount), emit)
  } else {
    @html.nothing
  }
  let unsaved = match (input.save_state, input.doc_id) {
    (Some(SaveFailed), Some(id)) =>
      sync_status_block(
        "Not saved on this device",
        "Retry save",
        RetryDocument(id),
        emit,
      )
    _ => @html.nothing
  }
  let link = match (input.can_link, input.doc_id) {
    (true, Some(id)) => sync_status_button("Sync", Some(StartSync(id)), emit)
    _ => @html.nothing
  }
  let sync_view = match (input.sync, input.doc_id) {
    (Some(UpdateAvailable), Some(id)) =>
      sync_status_button("Open update", Some(AcceptRemote(id)), emit)
    (Some(DeletedInCloud(edited=false)), Some(id)) =>
      sync_status_button(
        "Remove deleted document",
        Some(AcceptRemote(id)),
        emit,
      )
    (Some(DeletedInCloud(edited=true)), Some(id)) =>
      sync_status_block(
        "Deletion pending",
        "Remove deleted document",
        AcceptRemote(id),
        emit,
      )
    (Some(RetryWait), Some(id)) =>
      sync_status_block(
        if input.save_state is Some(Saved) {
          "Saved on this device. Sync failed."
        } else {
          "Sync failed."
        },
        "Retry sync",
        RetryDocument(id),
        emit,
      )
    (Some(Paused(_)), _) => sync_status_label("Sync paused")
    _ => @html.nothing
  }
  let opening = match input.open_failed {
    Some(id) =>
      sync_status_button("Retry opening", Some(DownloadRequested(id)), emit)
    None => @html.nothing
  }
  @html.div(
    class="loomark-menu-attention flex min-w-0 flex-col items-start gap-1 text-xs text-lm-muted empty:hidden",
    attrs=Attrs::build().role("status").aria_live("polite"),
    [account, unsaved, link, sync_view, opening],
  )
}

///|
fn render_sync_attention(
  input : SyncStatusInput,
  emit : Emit[Msg],
) -> (Html, Bool) {
  let (notice, action) : (String, (String, Msg)?) = match
    (input.sync, input.doc_id) {
    (Some(UpdateAvailable), Some(id)) =>
      ("", Some(("Open update", AcceptRemote(id))))
    (Some(DeletedInCloud(edited=false)), Some(id)) =>
      ("", Some(("Remove deleted document", AcceptRemote(id))))
    (Some(DeletedInCloud(edited=true)), _) => ("Deletion pending", None)
    (Some(RetryWait), Some(id)) => ("", Some(("Retry sync", RetryDocument(id))))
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
