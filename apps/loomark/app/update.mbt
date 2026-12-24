///|
const AUTOSAVE_IDLE_MS : Int32 = 300

///|
const COMPACT_MAX_WIDTH : Double = 720.0

///|
fn compact_viewport(width : Double) -> Bool {
  width <= COMPACT_MAX_WIDTH
}

///|
fn initial_doc(workspace : Workspace, hint : DocumentId?) -> DocumentId? {
  if hint is Some(id) &&
    workspace.find(id) is Some(doc) &&
    workspace.is_visible(doc) &&
    !doc.is_deleting() {
    return Some(id)
  }
  next_local_doc(workspace, None)
}

///|
fn next_local_doc(
  workspace : Workspace,
  excluding : DocumentId?,
) -> DocumentId? {
  for item in workspace.visible_docs() {
    if item.remote_only || item.deleting || excluding == Some(item.id) {
      continue
    }
    return Some(item.id)
  }
  None
}

///|
fn apply_ws(
  model : Model,
  transition : @sync_core.Transition,
  io : Array[@sync_core.IoEffect],
  remember_hint : (DocumentId) -> Cmd,
) -> (Model, Cmd) {
  let { workspace, io: next_io, events, } = transition
  io.append(next_io)
  let mut next = { ..model, workspace, }
  let extra_cmds : Array[Cmd] = []
  for event in events {
    if event is Forked(original_id, recovery_id) &&
      next.page is Editing(editing) &&
      editing.target is Registered(id) &&
      id == original_id {
      let repointed = { ..editing, target: Registered(recovery_id), }
      let next_screen = match next.screen {
        Writing(AtDocument(wid)) if wid == original_id => {
          extra_cmds.push(
            @browser.replace_document(document_href(workspace, recovery_id)),
          )
          Screen::Writing(AtDocument(recovery_id))
        }
        other => other
      }
      extra_cmds.push(remember_hint(recovery_id))
      next = { ..next, page: Editing(repointed), screen: next_screen, }
    }
  }
  let cmd = if extra_cmds.is_empty() { none } else { batch(extra_cmds) }
  (next, cmd)
}

///|
fn decode_import(bytes : Bytes) -> String? {
  Some(
    @utf8.decode(bytes.exact_view(), ignore_bom=true)
    .replace_all(old="\r\n", new="\n")
    .replace_all(old="\r", new="\n"),
  ) catch {
    _ => None
  }
}

///|
fn export_payload(model : Model) -> (String, String) {
  let text = model.active_text()
  let name = @lead.derive_name(text)
  (if !name.is_empty() { name + ".md" } else { "untitled.md" }, text)
}

///|
fn EditingDocument::deletion_blocks_document_changes(
  self : Self,
  workspace : Workspace,
) -> Bool {
  match self.target {
    Draft(_) => false
    Registered(id) =>
      (workspace.find(id) is Some(doc) && doc.is_deleting()) ||
      self.delete_target == Some(id)
  }
}

///|
fn EditingDocument::can_activate(self : Self, workspace : Workspace) -> Bool {
  !self.composing && !self.deletion_blocks_document_changes(workspace)
}

///|
fn Model::navigated(self : Self) -> Self {
  { ..self, navigation_epoch: self.navigation_epoch + 1, }
}

///|
fn mount_doc(
  model : Model,
  target : EditingTarget,
  text : String,
  mode : EditorMode,
  generation : Int32,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  delete_target~ : DocumentId? = None,
) -> (Model, Cmd) {
  let (preview, surface) = editor.activate(
    generation,
    text,
    mode.kind(),
    emit.map(event => PreviewEvent(event)),
  )
  let editing : EditingDocument = {
    target,
    generation,
    delete_target,
    composing: false,
    mode,
    menu_open: false,
    preview,
    reading_anchor: None,
  }
  ({ ..model, page: Editing(editing), }, surface)
}

///|
fn activate_doc(
  model : Model,
  editing : EditingDocument,
  id : DocumentId,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  remember_hint : (DocumentId) -> Cmd,
) -> (Model, Cmd) {
  guard model.workspace.find(id) is Some(doc) else { return (model, none) }
  let (next, surface) = mount_doc(
    model,
    Registered(id),
    doc.text,
    editing.mode,
    editing.generation + 1,
    emit,
    editor,
    delete_target=editing.delete_target,
  )
  (next, batch([surface, remember_hint(id)]))
}

///|
fn initial_state(
  emit : Emit[Msg],
  compact : Bool,
  first_document : CreationIntent,
  screen : Screen,
  initial_hint~ : DocumentId? = None,
) -> (Model, Cmd) {
  (
    {
      page: Loading(first_document, initial_hint),
      compact,
      workspace: Workspace::empty(),
      screen,
      index: if screen is Browsing(_) {
        empty_index()
      } else {
        empty_index().covered()
      },
      sign_in: @sign_in.SignIn(),
      cli_tokens: @cli_token_panel.Panel(),
      focus_mode: false,
      imports_pending: 0,
      navigation_epoch: 0,
    },
    batch([
      @cmd.perform(failed => emit(AuthenticationReturned(failed)), () => {
        consume_authentication_error()
      }),
    ]),
  )
}

///|
fn create_document(
  model : Model,
  intent : CreationIntent,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  fresh_id~ : () -> DocumentId? = @sync_browser.fresh_document_id,
  now~ : () -> ChangeTime = @sync_browser.now_change_time,
  io : Array[@sync_core.IoEffect],
) -> (Model, Cmd) {
  let (mode, next_gen, was_editing) = match model.page {
    Editing(editing) if editing.can_activate(model.workspace) =>
      (editing.mode, editing.generation + 1, true)
    Loading(_, _) => (EditorMode::Text, 0, false)
    OpeningNew(mode, gen) => (mode, gen, false)
    _ => return (model, none)
  }
  guard fresh_id() is Some(id) && !model.workspace.contains_id(id) else {
    return match model.page {
      Editing(_) =>
        (model, emit(Notify("A new document could not be created.")))
      Loading(_, _) | OpeningNew(_, _) =>
        ({ ..model, page: OpeningNew(mode, next_gen), }, none)
      Recovery(_) => (model, none)
    }
  }
  let (workspace, ws_effects, text, target) = match intent {
    NewDocument => (model.workspace, [], "", EditingTarget::Draft(id))
    Example(content) =>
      match model.workspace.create_doc(id, content, now()) {
        Some(t) => (t.workspace, t.io, content, EditingTarget::Registered(id))
        None => return (model, none)
      }
  }
  let (next, surface) = mount_doc(
    { ..model, workspace, },
    target,
    text,
    mode,
    next_gen,
    emit,
    editor,
  )
  let command = batch([
    surface,
    {
      io.append(ws_effects)
      none
    },
    if intent is Example(_) {
      caret_at_start_after_render()
    } else {
      none
    },
  ])
  if was_editing {
    enter_editor(next.navigated().cancel_selection(), command)
  } else {
    (next, command)
  }
}

///|
fn Model::reconcile_active(
  self : Self,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  remember_hint : (DocumentId) -> Cmd,
  fresh_id~ : () -> DocumentId? = @sync_browser.fresh_document_id,
) -> (Self, Cmd) {
  guard self.page is Editing(editing) && editing.target is Registered(active_id) else {
    return (self, none)
  }
  if self.workspace.find(active_id) is Some(doc) &&
    self.workspace.is_visible(doc) &&
    !doc.is_deleting() {
    return (self, none)
  }
  let model = self.navigated()
  match next_local_doc(model.workspace, Some(active_id)) {
    Some(next_id) =>
      activate_doc(model, editing, next_id, emit, editor, remember_hint)
    None =>
      match fresh_id() {
        Some(id) if !model.workspace.contains_id(id) =>
          mount_doc(
            model,
            Draft(id),
            "",
            editing.mode,
            editing.generation + 1,
            emit,
            editor,
          )
        _ =>
          (
            { ..model, page: OpeningNew(editing.mode, editing.generation + 1), },
            none,
          )
      }
  }
}

///|
fn Model::change_editor_mode(
  self : Self,
  kind : @editor.Mode,
  emit : Emit[Msg],
  editor : MarkdownEditor,
) -> (Self, Cmd) {
  guard self.page is Editing(editing) else { return (self, none) }
  let previous = editing.mode
  let mode = previous.chosen(kind)
  guard mode != previous else { return (self, none) }
  let capture = match editing.reading_anchor {
    Some(_) => none
    None => {
      let generation = editing.generation
      capture_reading_anchor(
        previous.reading_pane(),
        emit.map(anchor => ReadingAnchored(generation, anchor)),
      )
    }
  }
  let (preview, command) = editor.mode_changed(
    editing.preview,
    editing.generation,
    self.active_text(),
    previous.kind(),
    mode.kind(),
    emit.map(event => PreviewEvent(event)),
  )
  (
    { ..self, page: Editing({ ..editing, mode, preview, }), },
    batch([capture, command]),
  )
}

///|
fn is_user_mutating(msg : Msg) -> Bool {
  match msg {
    InputChanged(_, _, _)
    | TextChanged(_, _, _)
    | CompositionStarted(_)
    | ExampleSelected(_, _)
    | ImportFilesSelected(_)
    | CreateRequested
    | DeleteRequested(_)
    | DeleteConfirmed(_)
    | DeleteCancelled
    | DocumentSelected(_)
    | StartSync(_)
    | AcceptRemote(_)
    | IndexDeleteRequested(_)
    | LogoutRequested => true
    _ => false
  }
}

///|
fn select_document(
  model : Model,
  id : DocumentId,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  io : Array[@sync_core.IoEffect],
  remember_hint : (DocumentId) -> Cmd,
) -> (Model, Cmd) {
  guard model.page is Editing(editing) && editing.can_activate(model.workspace) else {
    return (model.cancel_selection(), none)
  }
  if model.workspace.is_remote_only(id) {
    return apply_ws(model, model.workspace.open_remote(id), io, remember_hint)
  }
  if id == editing.id() {
    return match model.screen {
      Browsing(_) => enter_editor(model.cancel_selection(), none)
      _ => (model.cancel_selection(), none)
    }
  }
  guard model.workspace.find(id) is Some(doc) &&
    model.workspace.is_visible(doc) &&
    !doc.is_deleting() else {
    return (model.cancel_selection(), none)
  }
  let (next, command) = activate_doc(
    model, editing, id, emit, editor, remember_hint,
  )
  enter_editor(next, command)
}

///|
fn reduce(
  model : Model,
  msg : Msg,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  fresh_id~ : () -> DocumentId? = @sync_browser.fresh_document_id,
  now~ : () -> ChangeTime = @sync_browser.now_change_time,
  ids~ : @sync_core.IdGen = @sync_browser.browser_ids(),
  remember_hint~ : (DocumentId) -> Cmd = _ => none,
  io : Array[@sync_core.IoEffect],
) -> (Model, Cmd) {
  let model = interrupt_sign_in(model, msg)
  let msg = match msg {
    InputChanged(generation, input, time) =>
      match editor.admit(input) {
        None => return (model, none)
        Some(change) => TextChanged(generation, change, time)
      }
    _ => msg
  }
  match msg {
    Sync(sync_msg) => {
      let resp = sync_msg.response()
      let transition = model.workspace.apply_response(resp, ids~)
      let events = transition.events
      let (model, ws_cmd) = apply_ws(model, transition, io, remember_hint)
      for event in events {
        match event {
          Opened(Ok(_)) if model.page is Loading(first_document, hint) => {
            let workspace = model.workspace
            let (model, page_cmd) = match initial_doc(workspace, hint) {
              Some(id) =>
                mount_doc(
                  model,
                  Registered(id),
                  workspace.find(id).map_or("", doc => doc.text),
                  Text,
                  0,
                  emit,
                  editor,
                )
              None => {
                let intent = if workspace.has_any_docs() {
                  NewDocument
                } else {
                  first_document
                }
                create_document(
                  model,
                  intent,
                  emit,
                  editor,
                  fresh_id~,
                  now~,
                  io,
                )
              }
            }
            io.push(ResolveAccount)
            return (model, batch([page_cmd, ws_cmd]))
          }
          Opened(Err(failure)) if model.page is Loading(_, _) =>
            return ({ ..model, page: Recovery(failure), }, ws_cmd)
          RemoteOpened(id) =>
            if model.workspace.find(id) is Some(_) &&
              model.page is Editing(editing) &&
              !model.sign_in.blocks_editing() &&
              editing.can_activate(model.workspace) {
              let (next, act_cmd) = activate_doc(
                model, editing, id, emit, editor, remember_hint,
              )
              return enter_editor(next, batch([ws_cmd, act_cmd]))
            }
          DeleteSaveFailed(_) =>
            return (
              model,
              batch([ws_cmd, emit(Notify("The deletion was not saved."))]),
            )
          DeleteCompleted(_, ok) => {
            let (model, rec_cmd) = model.reconcile_active(
              emit,
              editor,
              remember_hint,
              fresh_id~,
            )
            return (
              model,
              batch([
                ws_cmd,
                rec_cmd,
                if ok {
                  none
                } else {
                  emit(Notify("The document was not deleted."))
                },
              ]),
            )
          }
          LogoutCompleted(confirmed) =>
            return (
              model,
              batch([
                ws_cmd,
                if confirmed {
                  none
                } else {
                  emit(Notify("Couldn’t confirm sign-out. Retry sign-out."))
                },
              ]),
            )
          _ => ()
        }
      }
      (model, ws_cmd)
    }
    TextChanged(generation, change, time) if model.page is Editing(editing) => {
      guard generation == editing.generation else { return (model, none) }
      let before = model.active_text()
      guard !editing.deletion_blocks_document_changes(model.workspace) &&
        change.apply(before) is Ok(text) else {
        return (model, editor.restore(before))
      }
      if text == before {
        return (model, none)
      }
      let ({ workspace, io: ws_effects, .. }, next_target) = match
        editing.target {
        Draft(id) =>
          match model.workspace.create_doc(id, text, time) {
            Some(t) => (t, EditingTarget::Registered(id))
            None => {
              guard fresh_id() is Some(retry_id) &&
                model.workspace.create_doc(retry_id, text, time) is Some(t) else {
                return (model, editor.restore(before))
              }
              (t, EditingTarget::Registered(retry_id))
            }
          }
        Registered(id) =>
          (model.workspace.edit(id, text, time), EditingTarget::Registered(id))
      }
      let (preview, render) = editor.accepted(
        editing.preview,
        generation,
        text,
        change,
        emit.map(event => PreviewEvent(event)),
      )
      (
        {
          ..model,
          workspace,
          page: Editing({ ..editing, target: next_target, preview, }),
        },
        batch([
          render,
          {
            io.append(ws_effects)
            none
          },
        ]),
      )
    }
    CompositionStarted(generation) if model.page is Editing(editing) &&
      generation == editing.generation &&
      !editing.deletion_blocks_document_changes(model.workspace) =>
      (
        { ..model.navigated(), page: Editing({ ..editing, composing: true, }), },
        none,
      )
    CompositionEnded(generation) if model.page is Editing(editing) &&
      generation == editing.generation =>
      ({ ..model, page: Editing({ ..editing, composing: false, }), }, none)
    CreateRequested if model.page is Editing(_) =>
      create_document(model, NewDocument, emit, editor, fresh_id~, now~, io)
    RetryOpeningNewCreation if model.page is OpeningNew(_, _) =>
      create_document(model, NewDocument, emit, editor, fresh_id~, now~, io)
    ExampleSelected(generation, text) if model.page is Editing(editing) &&
      generation == editing.generation =>
      create_document(model, Example(text), emit, editor, fresh_id~, now~, io)
    ImportFilesSelected(files) if model.page is Editing(_) &&
      files.get(0) is Some(file) => {
      let epoch = model.navigation_epoch
      (
        {
          ..model.cancel_selection(),
          imports_pending: model.imports_pending + 1,
        },
        @browser.read(
          file,
          emit.map(result => ImportReadCompleted(epoch, result)),
        ),
      )
    }
    ImportReadCompleted(epoch, result) => {
      let model = { ..model, imports_pending: model.imports_pending - 1, }
      guard result is Ok(bytes) && decode_import(bytes) is Some(text) else {
        return (model, emit(Notify("The Markdown file could not be imported.")))
      }
      guard fresh_id() is Some(id) &&
        model.workspace.import_doc(id, text, now(), ids~) is Some(transition) else {
        return (model, emit(Notify("A new document could not be created.")))
      }
      let (model, save_cmd) = apply_ws(model, transition, io, remember_hint)
      guard epoch == model.navigation_epoch &&
        model.page is Editing(editing) &&
        editing.delete_target is None &&
        editing.can_activate(model.workspace) else {
        return (model, save_cmd)
      }
      let (next, surface) = activate_doc(
        model, editing, id, emit, editor, remember_hint,
      )
      enter_editor(next, batch([save_cmd, surface]))
    }
    ExportRequested if model.page is Editing(_) => {
      let (filename, text) = export_payload(model)
      (model, @browser.download(filename, text))
    }
    ModeSelected(kind) => model.change_editor_mode(kind, emit, editor)
    FocusModeToggled | EscapePressed if msg is FocusModeToggled ||
      model.focus_mode => {
      guard model.page is Editing(editing) &&
        editing.can_activate(model.workspace) &&
        editing.delete_target is None &&
        !model.sign_in.blocks_editing() else {
        return (model, none)
      }
      (
        {
          ..model,
          focus_mode: !model.focus_mode,
          page: Editing({ ..editing, menu_open: false, }),
        },
        retain_editor_focus_after_render(),
      )
    }
    EscapePressed if model.page is Editing(editing) =>
      (
        { ..model, page: Editing({ ..editing, menu_open: false, }), },
        if editing.menu_open {
          @browser.focus_after_render(
            "loomark-more-actions",
            prevent_scroll=true,
          )
        } else {
          none
        },
      )
    MenuToggled if model.page is Editing(editing) =>
      (
        {
          ..model,
          page: Editing({ ..editing, menu_open: !editing.menu_open, }),
        },
        none,
      )
    PaneEngaged(pane) if model.page is Editing(editing) =>
      (
        {
          ..model,
          page: Editing({
            ..editing,
            mode: editing.mode.engaged(pane),
            reading_anchor: None,
          }),
        },
        none,
      )
    ReadingAnchored(generation, anchor) if model.page is Editing(editing) &&
      generation == editing.generation =>
      (
        {
          ..model,
          page: Editing({ ..editing, reading_anchor: Some(anchor), }),
        },
        none,
      )
    PreviewEvent(event) if model.page is Editing(editing) => {
      let (preview, command) = editor.update(
        editing.preview,
        editing.generation,
        model.active_text(),
        event,
        emit.map(event => PreviewEvent(event)),
      )
      ({ ..model, page: Editing({ ..editing, preview, }), }, command)
    }
    ViewportChanged(width) => {
      let compact = compact_viewport(width)
      (
        { ..model, compact, },
        if compact && model.page is Editing(_) {
          @sidebar.sidebar_focus("loomark-document-sidebar")
        } else {
          none
        },
      )
    }
    DeleteRequested(id) if model.page is Editing(editing) &&
      editing.delete_target is None &&
      model.workspace.find(id) is Some(doc) &&
      !doc.is_deleting() =>
      (
        {
          ..model,
          page: Editing({
            ..editing,
            delete_target: Some(id),
            menu_open: false,
          }),
        },
        none,
      )
    DeleteCancelled if model.page is Editing(editing) &&
      editing.delete_target is Some(target) =>
      (
        { ..model, page: Editing({ ..editing, delete_target: None, }), },
        @browser.focus_after_render(
          "loomark-delete-\{target}",
          prevent_scroll=true,
        ),
      )
    DeleteConfirmed(id) if model.page is Editing(editing) &&
      editing.delete_target == Some(id) => {
      let model = {
        ..model,
        page: Editing({ ..editing, delete_target: None, }),
      }
      let (model, ws_cmd) = apply_ws(
        model,
        model.workspace.delete(id, ids~),
        io,
        remember_hint,
      )
      let (model, rec_cmd) = model.reconcile_active(
        emit,
        editor,
        remember_hint,
        fresh_id~,
      )
      (model, batch([ws_cmd, rec_cmd]))
    }
    VisibilityChanged(true) =>
      apply_ws(model, model.workspace.flush_all(ids~), io, remember_hint)
    VisibilityChanged(false) =>
      apply_ws(model, model.workspace.recheck_account(), io, remember_hint)
    RetryAccount =>
      apply_ws(model, model.workspace.retry_account(), io, remember_hint)
    AuthenticationReturned(_) | PageRestored | SignIn(_) =>
      update_sign_in(model, msg, emit, io, remember_hint)
    CliTokens(event) => update_cli_tokens(model, event, emit)
    AccountDoubted =>
      apply_ws(model, model.workspace.recheck_account(), io, remember_hint)
    LogoutRequested =>
      apply_ws(model, model.workspace.begin_logout(), io, remember_hint)
    StartSync(id) => {
      let (model, cmd) = apply_ws(
        model,
        model.workspace.link_to_account(id, ids~),
        io,
        remember_hint,
      )
      let url_cmd = if model.screen is Writing(AtDocument(active)) &&
        active == id {
        @browser.replace_document(document_href(model.workspace, id))
      } else {
        none
      }
      (model, batch([cmd, url_cmd]))
    }
    AcceptRemote(id) => {
      let (model, ws_cmd) = apply_ws(
        model,
        model.workspace.accept_remote(id),
        io,
        remember_hint,
      )
      guard model.page is Editing(editing) && editing.id() == id else {
        return (model, ws_cmd)
      }
      let (next, follow_cmd) = match model.workspace.find(id) {
        Some(doc) if !doc.is_deleting() =>
          activate_doc(model, editing, id, emit, editor, remember_hint)
        _ => model.reconcile_active(emit, editor, remember_hint, fresh_id~)
      }
      (next, batch([ws_cmd, follow_cmd]))
    }
    RetrySync(id) =>
      apply_ws(model, model.workspace.retry_sync(id, ids~), io, remember_hint)
    RetrySave(id) =>
      apply_ws(model, model.workspace.retry_save(id, ids~), io, remember_hint)
    RetryOpen(id) if model.workspace.remote_open() is Failed(fid) && fid == id =>
      apply_ws(model, model.workspace.open_remote(id), io, remember_hint)
    DocumentSelected(id) =>
      select_document(model, id, emit, editor, io, remember_hint)
    _ => (model, none)
  }
}

///|
fn release_anchor_on_text_change(previous : Model, model : Model) -> Model {
  guard model.page is Editing(editing) &&
    editing.reading_anchor is Some(_) &&
    previous.page is Editing(before) &&
    before.generation == editing.generation else {
    return model
  }
  let text_before = previous.active_text()
  let text_after = model.active_text()
  if physical_equal(text_before, text_after) || text_before == text_after {
    model
  } else {
    { ..model, page: Editing({ ..editing, reading_anchor: None, }), }
  }
}

///|
fn update_with_io(
  model : Model,
  msg : Msg,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  fresh_id~ : () -> DocumentId? = @sync_browser.fresh_document_id,
  now~ : () -> ChangeTime = @sync_browser.now_change_time,
  ids~ : @sync_core.IdGen = @sync_browser.browser_ids(),
  remember_hint~ : (DocumentId) -> Cmd = _ => none,
) -> (Model, Cmd, Array[@sync_core.IoEffect]) {
  let io : Array[@sync_core.IoEffect] = []
  if msg is IndexMsg(event) {
    let (index, command) = model.index.update(
      event,
      on_new=if model.screen is Browsing(_) {
        emit(CreateRequested)
      } else {
        none
      },
    )
    return ({ ..model, index, }, command, io)
  }
  let previous = model
  let (model, command) = match browse(model, msg) {
    Handled(model, command) => (model, command)
    Forward(model, msg) =>
      reduce(
        model,
        msg,
        emit,
        editor,
        fresh_id~,
        now~,
        ids~,
        remember_hint~,
        io,
      )
  }
  let (model, route) = settle_route(model, emit, editor, io, remember_hint)
  let model = release_anchor_on_text_change(previous, model)
  let (model, sign_in_command) = update_sign_in(
    model,
    SignIn(@sign_in.Refresh),
    emit,
    io,
    remember_hint,
  )
  let (model, screen_command) = settle_screen(model)
  let model = settle_cli_tokens(model, msg)
  let focus = match (model.screen, model.page) {
    (Browsing(_), _) => none
    (_, Editing(editing)) if previous.screen is Browsing(_) ||
      !(previous.page is Editing(before) &&
      before.generation == editing.generation) =>
      focus_editor_after_render(editing.mode)
    _ if previous.cli_tokens.is_open() && !model.cli_tokens.is_open() =>
      @browser.focus_after_render("loomark-more-actions", prevent_scroll=true)
    _ => none
  }
  (model, batch([command, route, sign_in_command, screen_command, focus]), io)
}
