///|
const AUTOSAVE_IDLE_MS : Int32 = 300

///|
const COMPACT_MAX_WIDTH : Double = 720.0

///|
fn compact_viewport(width : Double) -> Bool {
  width <= COMPACT_MAX_WIDTH
}

///|
priv enum AppStore {
  Live(
    @sync_store.Store[
      @sync_browser.IndexedDbStorage,
      @sync_browser.FetchTransport,
    ],
  )
  Trace(Array[@workspace.IoEffect])
}

///|
fn run_io(
  io : Array[@workspace.IoEffect],
  emit : Emit[Msg],
  store : AppStore?,
) -> Cmd {
  match store {
    Some(Live(s)) => s.run(io, emit.map(m => Sync(m)))
    Some(Trace(log)) => {
      log.append(io)
      none
    }
    None => none
  }
}

///|
fn apply_ws(
  model : Model,
  transition : @workspace.Transition,
  emit : Emit[Msg],
  store? : AppStore,
) -> (Model, Cmd) {
  let { workspace, io, events, } = transition
  let mut next = { ..model, workspace, }
  let extra_cmds : Array[Cmd] = []
  for event in events {
    if event is Forked(original_id, recovery_id) &&
      next.page is Editing(editing) &&
      editing.activation.id == original_id {
      let repointed = {
        ..editing,
        activation: { ..editing.activation, id: recovery_id, },
      }
      let next_screen = match next.screen {
        Writing(AtDocument(wid)) if wid == original_id => {
          extra_cmds.push(
            @browser.replace_document(document_href(workspace, recovery_id)),
          )
          Screen::Writing(AtDocument(recovery_id))
        }
        other => other
      }
      extra_cmds.push(run_io([SaveEditingHint(recovery_id)], emit, store))
      next = { ..next, page: Editing(repointed), screen: next_screen, }
    }
  }
  let ws_cmd = run_io(io, emit, store)
  let cmd = if extra_cmds.is_empty() {
    ws_cmd
  } else {
    extra_cmds.push(ws_cmd)
    batch(extra_cmds)
  }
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
  let name = @document_lead.derive_name(text)
  (if !name.is_empty() { name + ".md" } else { "untitled.md" }, text)
}

///|
fn EditingDocument::deletion_blocks_document_changes(
  self : Self,
  workspace : Workspace,
) -> Bool {
  let id = self.activation.id
  (workspace.find(id) is Some(doc) && doc.is_deleting()) ||
  self.delete_target == Some(id)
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
  id : DocumentId,
  text : String,
  mode : EditorMode,
  generation : Int32,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  delete_target~ : DocumentId? = None,
) -> (Model, Cmd) {
  let activation = { id, generation, }
  let (preview, surface) = editor.activate(
    generation,
    text,
    mode.kind(),
    emit.map(event => PreviewEvent(event)),
  )
  let editing : EditingDocument = {
    activation,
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
  store? : AppStore,
) -> (Model, Cmd) {
  guard model.workspace.find(id) is Some(doc) else { return (model, none) }
  let workspace = if editing.activation.id != id {
    model.workspace.discard_ephemeral(editing.activation.id)
  } else {
    model.workspace
  }
  let (next, surface) = mount_doc(
    { ..model, workspace, },
    id,
    doc.text,
    editing.mode,
    editing.activation.generation + 1,
    emit,
    editor,
    delete_target=editing.delete_target,
  )
  (next, batch([surface, run_io([SaveEditingHint(id)], emit, store)]))
}

///|
fn initial_state(
  emit : Emit[Msg],
  compact : Bool,
  first_document : CreationIntent,
  screen : Screen,
  store? : AppStore,
) -> (Model, Cmd) {
  (
    {
      page: Loading(first_document),
      compact,
      workspace: Workspace::empty(),
      screen,
      index: if screen is Browsing(_) {
        empty_index()
      } else {
        empty_index().covered()
      },
      sign_in: @sign_in.SignIn(),
      focus_mode: false,
      imports_pending: 0,
      navigation_epoch: 0,
    },
    batch([
      match store {
        Some(Live(s)) => s.open(emit.map(m => Sync(m)))
        _ => none
      },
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
  fresh_id~ : () -> DocumentId? = @workspace.fresh_document_id,
  now~ : () -> ChangeTime = @workspace.now_change_time,
  store? : AppStore,
) -> (Model, Cmd) {
  let (mode, next_gen, previous_id, was_editing) = match model.page {
    Editing(editing) if editing.can_activate(model.workspace) =>
      (
        editing.mode,
        editing.activation.generation + 1,
        Some(editing.activation.id),
        true,
      )
    Loading(_) => (EditorMode::Text, 0, None, false)
    OpeningNew(mode, gen) => (mode, gen, None, false)
    _ => return (model, none)
  }
  guard fresh_id() is Some(id) else {
    return match model.page {
      Editing(_) =>
        (model, emit(Notify("A new document could not be created.")))
      Loading(_) | OpeningNew(_, _) =>
        ({ ..model, page: OpeningNew(mode, next_gen), }, none)
      Recovery(_) => (model, none)
    }
  }
  let time = now()
  let workspace = match previous_id {
    Some(prev) => model.workspace.discard_ephemeral(prev)
    None => model.workspace
  }
  let (workspace, ws_effects, text) = match intent {
    NewDocument => (workspace.create(id, time), [], "")
    Example(content) => {
      let t = workspace.create(id, time).edit(id, content, time)
      (t.workspace, t.io, content)
    }
  }
  let (next, surface) = mount_doc(
    { ..model, workspace, },
    id,
    text,
    mode,
    next_gen,
    emit,
    editor,
  )
  let command = batch([
    surface,
    run_io(ws_effects, emit, store),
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
  fresh_id~ : () -> DocumentId? = @workspace.fresh_document_id,
  now~ : () -> ChangeTime = @workspace.now_change_time,
) -> (Self, Cmd) {
  guard self.page is Editing(editing) else { return (self, none) }
  let active_id = editing.activation.id
  if self.workspace.find(active_id) is Some(doc) &&
    self.workspace.is_visible(doc) &&
    !doc.is_deleting() {
    return (self, none)
  }
  let model = self.navigated()
  match model.workspace.next_local_doc(Some(active_id)) {
    Some(next_id) => activate_doc(model, editing, next_id, emit, editor)
    None =>
      match fresh_id() {
        Some(id) => {
          let workspace = model.workspace.create(id, now())
          mount_doc(
            { ..model, workspace, },
            id,
            "",
            editing.mode,
            editing.activation.generation + 1,
            emit,
            editor,
          )
        }
        None =>
          (
            {
              ..model,
              page: OpeningNew(editing.mode, editing.activation.generation + 1),
            },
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
      let generation = editing.activation.generation
      capture_reading_anchor(
        previous.reading_pane(),
        emit.map(anchor => ReadingAnchored(generation, anchor)),
      )
    }
  }
  let (preview, command) = editor.mode_changed(
    editing.preview,
    editing.activation.generation,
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
  store? : AppStore,
) -> (Model, Cmd) {
  guard model.page is Editing(editing) && editing.can_activate(model.workspace) else {
    return (model.cancel_selection(), none)
  }
  if model.workspace.is_remote_only(id) {
    return apply_ws(model, model.workspace.open_remote(id), emit, store?)
  }
  if id == editing.activation.id {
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
  let (next, command) = activate_doc(model, editing, id, emit, editor, store?)
  enter_editor(next, command)
}

///|
fn reduce(
  model : Model,
  msg : Msg,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  fresh_id~ : () -> DocumentId? = @workspace.fresh_document_id,
  now~ : () -> ChangeTime = @workspace.now_change_time,
  ids~ : @workspace.IdGen = @workspace.browser_ids(),
  store? : AppStore,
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
      match resp {
        Opened(Ok(_)) if model.page is Loading(first_document) => {
          let (model, load_cmd) = apply_ws(
            model,
            model.workspace.apply_response(resp, ids~),
            emit,
            store?,
          )
          let workspace = model.workspace
          let (model, page_cmd) = match workspace.initial_doc() {
            Some(id) =>
              mount_doc(
                model,
                id,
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
                store?,
              )
            }
          }
          (
            model,
            batch([page_cmd, load_cmd, run_io([ResolveAccount], emit, store)]),
          )
        }
        Opened(Err(failure)) if model.page is Loading(_) =>
          ({ ..model, page: Recovery(failure), }, none)
        _ => {
          let transition = model.workspace.apply_response(resp, ids~)
          let events = transition.events
          let (model, ws_cmd) = apply_ws(model, transition, emit, store?)
          for event in events {
            match event {
              RemoteOpened(id) =>
                if model.workspace.find(id) is Some(_) &&
                  model.page is Editing(editing) &&
                  !model.sign_in.blocks_editing() &&
                  editing.can_activate(model.workspace) {
                  let (next, act_cmd) = activate_doc(
                    model,
                    editing,
                    id,
                    emit,
                    editor,
                    store?,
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
                  fresh_id~,
                  now~,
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
                      emit(
                        Notify("Couldn’t confirm sign-out. Retry sign-out."),
                      )
                    },
                  ]),
                )
              _ => ()
            }
          }
          (model, ws_cmd)
        }
      }
    }
    TextChanged(generation, change, time) if model.page is Editing(editing) => {
      guard generation == editing.activation.generation else {
        return (model, none)
      }
      let before = model.active_text()
      guard !editing.deletion_blocks_document_changes(model.workspace) &&
        change.apply(before) is Some(text) else {
        return (model, editor.restore(before))
      }
      if text == before {
        return (model, none)
      }
      let { workspace, io: ws_effects, .. } = model.workspace.edit(
        editing.activation.id,
        text,
        time,
      )
      let (preview, render) = editor.accepted(
        editing.preview,
        generation,
        text,
        change,
        emit.map(event => PreviewEvent(event)),
      )
      (
        { ..model, workspace, page: Editing({ ..editing, preview, }), },
        batch([render, run_io(ws_effects, emit, store)]),
      )
    }
    CompositionStarted(generation) if model.page is Editing(editing) &&
      generation == editing.activation.generation &&
      !editing.deletion_blocks_document_changes(model.workspace) =>
      (
        { ..model.navigated(), page: Editing({ ..editing, composing: true, }), },
        none,
      )
    CompositionEnded(generation) if model.page is Editing(editing) &&
      generation == editing.activation.generation =>
      ({ ..model, page: Editing({ ..editing, composing: false, }), }, none)
    CreateRequested if model.page is Editing(_) =>
      create_document(model, NewDocument, emit, editor, fresh_id~, now~, store?)
    RetryOpeningNewCreation if model.page is OpeningNew(_, _) =>
      create_document(model, NewDocument, emit, editor, fresh_id~, now~, store?)
    ExampleSelected(owner, text) if model.page is Editing(editing) &&
      editing.activation == owner =>
      create_document(
        model,
        Example(text),
        emit,
        editor,
        fresh_id~,
        now~,
        store?,
      )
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
      guard fresh_id() is Some(id) else {
        return (model, emit(Notify("A new document could not be created.")))
      }
      let (model, save_cmd) = apply_ws(
        model,
        model.workspace.import_doc(id, text, now(), ids~),
        emit,
        store?,
      )
      guard epoch == model.navigation_epoch &&
        model.page is Editing(editing) &&
        editing.delete_target is None &&
        editing.can_activate(model.workspace) else {
        return (model, save_cmd)
      }
      let (next, surface) = activate_doc(
        model,
        editing,
        id,
        emit,
        editor,
        store?,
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
          focus_after_render("loomark-more-actions")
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
      generation == editing.activation.generation =>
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
        editing.activation.generation,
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
        focus_after_render("loomark-delete-\{target}"),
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
        emit,
        store?,
      )
      let (model, rec_cmd) = model.reconcile_active(
        emit,
        editor,
        fresh_id~,
        now~,
      )
      (model, batch([ws_cmd, rec_cmd]))
    }
    VisibilityChanged(true) =>
      apply_ws(model, model.workspace.flush_all(ids~), emit, store?)
    VisibilityChanged(false) =>
      apply_ws(model, model.workspace.recheck_account(), emit, store?)
    RetryAccount =>
      apply_ws(model, model.workspace.retry_account(), emit, store?)
    AuthenticationReturned(_) | PageRestored | SignIn(_) =>
      update_sign_in(model, msg, emit, store?)
    LogoutRequested =>
      apply_ws(model, model.workspace.begin_logout(), emit, store?)
    StartSync(id) => {
      let (model, cmd) = apply_ws(
        model,
        model.workspace.link_to_account(id, ids~),
        emit,
        store?,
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
        emit,
        store?,
      )
      guard model.page is Editing(editing) && editing.activation.id == id else {
        return (model, ws_cmd)
      }
      let (next, follow_cmd) = match model.workspace.find(id) {
        Some(doc) if !doc.is_deleting() =>
          activate_doc(model, editing, id, emit, editor, store?)
        _ => model.reconcile_active(emit, editor, fresh_id~, now~)
      }
      (next, batch([ws_cmd, follow_cmd]))
    }
    RetrySync(id) =>
      apply_ws(model, model.workspace.retry_sync(id, ids~), emit, store?)
    RetrySave(id) =>
      apply_ws(model, model.workspace.retry_save(id, ids~), emit, store?)
    RetryOpen(id) if model.workspace.failed_open_id() == Some(id) =>
      apply_ws(model, model.workspace.open_remote(id), emit, store?)
    DocumentSelected(id) => select_document(model, id, emit, editor, store?)
    _ => (model, none)
  }
}

///|
fn release_anchor_on_text_change(previous : Model, model : Model) -> Model {
  guard model.page is Editing(editing) &&
    editing.reading_anchor is Some(_) &&
    previous.page is Editing(before) &&
    before.activation == editing.activation else {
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
fn update(
  model : Model,
  msg : Msg,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  fresh_id~ : () -> DocumentId? = @workspace.fresh_document_id,
  now~ : () -> ChangeTime = @workspace.now_change_time,
  ids~ : @workspace.IdGen = @workspace.browser_ids(),
  store? : AppStore,
) -> (Model, Cmd) {
  if msg is IndexMsg(event) {
    let (index, command) = model.index.update(
      event,
      on_new=if model.screen is Browsing(_) {
        emit(CreateRequested)
      } else {
        none
      },
    )
    return ({ ..model, index, }, command)
  }
  let previous = model
  let (model, command) = match browse(model, msg) {
    Handled(model, command) => (model, command)
    Forward(model, msg) =>
      reduce(model, msg, emit, editor, fresh_id~, now~, ids~, store?)
  }
  let (model, route) = settle_route(model, emit, editor, store?)
  let model = release_anchor_on_text_change(previous, model)
  let (model, sign_in_command) = update_sign_in(
    model,
    SignIn(@sign_in.Refresh),
    emit,
    store?,
  )
  let (model, screen_command) = settle_screen(model)
  let focus = match (model.screen, model.page) {
    (Browsing(_), _) => none
    (_, Editing(editing)) if previous.screen is Browsing(_) ||
      !(previous.page is Editing(before) &&
      before.activation.generation == editing.activation.generation) =>
      focus_editor_after_render(editing.mode)
    _ => none
  }
  (model, batch([command, route, sign_in_command, screen_command, focus]))
}
