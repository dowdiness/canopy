///|
const AUTOSAVE_MAXIMUM_MS : Int32 = 2000

///|
const COMPACT_MAX_WIDTH : Double = 720.0

///|
fn compact_viewport(width : Double) -> Bool {
  width <= COMPACT_MAX_WIDTH
}

///|
const EDITOR_TEXT_ID : String = "loomark-text"

///|
fn editor_focus_id(mode : EditorMode) -> String {
  match mode {
    Text | Split(..) => EDITOR_TEXT_ID
    Preview => mode_dom_id(Preview)
  }
}

///|
fn run_workspace_effect(effect : @workspace.Effect, emit : Emit[Msg]) -> Cmd {
  match effect {
    SaveDoc(req_id, doc) =>
      @workspace.save_doc(doc, emit.map(ok => DocSaved(req_id, doc.id, ok)))
    DeleteDoc(req_id, id) =>
      @workspace.delete_doc(id, emit.map(ok => DocDeleted(req_id, id, ok)))
    SaveEditingHint(id) => @workspace.save_editing_hint(id)
    ResolveAccount =>
      @account_http.resolve(emit.map(result => AccountResolved(result)))
    SignOut =>
      @account_http.sign_out(
        emit.map(result => LogoutCompleted(result is SignedOut)),
      )
    Discover(account) =>
      @document_http.discover(
        account,
        emit.map(result => DiscoveryCompleted(account, result)),
      )
    FetchRemote(account, id) =>
      @document_http.get(
        account,
        id,
        emit.map(result => RemoteFetched(account, id, result)),
      )
    Deliver(account, id, op) =>
      @document_http.deliver(
        account,
        id,
        op,
        emit.map(result => DeliveryCompleted(account, id, op.id, result)),
      )
    ScheduleAutosave(id) =>
      @cmd.delay(emit(AutosaveElapsed(id)), AUTOSAVE_MAXIMUM_MS)
  }
}

///|
fn run_workspace_effects(
  effects : Array[@workspace.Effect],
  emit : Emit[Msg],
) -> Cmd {
  if effects.is_empty() {
    none
  } else {
    batch(effects.map(effect => run_workspace_effect(effect, emit)))
  }
}

///|
fn apply_ws(
  model : Model,
  transition : (Workspace, Array[@workspace.Effect]),
  emit : Emit[Msg],
) -> (Model, Cmd) {
  let (workspace, effects) = transition
  (model.with_workspace(workspace), run_workspace_effects(effects, emit))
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
    self.with_page(Editing({ ..editing, mode, preview, })),
    batch([capture, command]),
  )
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
  let filename = if !name.is_empty() { name + ".md" } else { "untitled.md" }
  (filename, text)
}

///|
fn EditingDocument::deletion_blocks_document_changes(
  self : Self,
  workspace : Workspace,
) -> Bool {
  let id = self.activation.id
  (workspace.find(id) is Some(doc) && doc.deleting) ||
  (self.deletion is DeleteConfirmation(target) && target == id)
}

///|
fn EditingDocument::can_activate(self : Self, workspace : Workspace) -> Bool {
  !self.composing && !self.deletion_blocks_document_changes(workspace)
}

///|
fn activate_surface(
  activation : Activation,
  text : String,
  mode : EditorMode,
  emit : Emit[Msg],
  editor : MarkdownEditor,
) -> (@editor.EditorState, Cmd) {
  editor.activate(
    activation.generation,
    text,
    mode.kind(),
    emit.map(event => PreviewEvent(event)),
  )
}

///|
fn activate_doc(
  model : Model,
  editing : EditingDocument,
  id : DocumentId,
  emit : Emit[Msg],
  editor : MarkdownEditor,
) -> (Model, Cmd) {
  guard model.workspace.find(id) is Some(doc) else { return (model, none) }
  let activation = { id, generation: editing.activation.generation + 1, }
  let (preview, surface) = activate_surface(
    activation,
    doc.text,
    editing.mode,
    emit,
    editor,
  )
  let workspace = if editing.activation.id != id {
    model.workspace.discard_ephemeral(editing.activation.id)
  } else {
    model.workspace
  }
  let next_editing = {
    ..editing,
    activation,
    composing: false,
    preview,
    menu_open: false,
    reading_anchor: None,
  }
  (
    model.with_workspace(workspace).with_page(Editing(next_editing)),
    batch([surface, @workspace.save_editing_hint(id)]),
  )
}

///|
fn initial_state(
  emit : Emit[Msg],
  compact : Bool,
  first_document : CreationIntent,
  screen : Screen,
) -> (Model, Cmd) {
  (
    {
      page: Loading(compact, first_document),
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
      @workspace.open_storage(emit.map(result => Opened(result))),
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
  fresh_id~ : () -> DocumentId = DocumentId::generate,
  now~ : () -> ChangeTime = ChangeTime::now,
) -> (Model, Cmd) {
  let (mode, compact, next_gen, previous_id) = match model.page {
    Editing(editing) if editing.can_activate(model.workspace) =>
      (
        editing.mode,
        editing.compact,
        editing.activation.generation + 1,
        Some(editing.activation.id),
      )
    Loading(compact, _) => (EditorMode::Text, compact, 0, None)
    _ => return (model, none)
  }
  let id = fresh_id()
  let time = now()
  let workspace = match previous_id {
    Some(prev) => model.workspace.discard_ephemeral(prev)
    None => model.workspace
  }
  let (workspace, ws_effects, text) = match intent {
    NewDocument => (workspace.create(id, time), [], "")
    Example(content) => {
      let created = workspace.create(id, time)
      let (edited, effects) = created.edit(id, content, time)
      (edited, effects, content)
    }
  }
  let activation = { id, generation: next_gen, }
  let (preview, surface) = activate_surface(
    activation, text, mode, emit, editor,
  )
  let next = model
    .with_workspace(workspace)
    .with_page(
      Editing({
        activation,
        deletion: NoDeletion,
        composing: false,
        mode,
        menu_open: false,
        compact,
        preview,
        reading_anchor: None,
      }),
    )
  let command = batch([
    surface,
    run_workspace_effects(ws_effects, emit),
    if intent is Example(_) {
      caret_at_start_after_render()
    } else {
      none
    },
  ])
  if model.page is Editing(_) {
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
  fresh_id~ : () -> DocumentId = DocumentId::generate,
  now~ : () -> ChangeTime = ChangeTime::now,
) -> (Self, Cmd) {
  guard self.page is Editing(editing) else { return (self, none) }
  let active_id = editing.activation.id
  if self.workspace.find(active_id) is Some(doc) &&
    self.workspace.is_visible(doc) &&
    !doc.deleting {
    return (self, none)
  }
  let model = self.navigated()
  match model.workspace.next_local_doc(Some(active_id)) {
    Some(next_id) => activate_doc(model, editing, next_id, emit, editor)
    None => {
      let id = fresh_id()
      let time = now()
      let workspace = model.workspace.create(id, time)
      let activation = { id, generation: editing.activation.generation + 1, }
      let (preview, surface) = activate_surface(
        activation,
        "",
        editing.mode,
        emit,
        editor,
      )
      (
        model
        .with_workspace(workspace)
        .with_page(
          Editing({
            ..editing,
            activation,
            composing: false,
            deletion: NoDeletion,
            menu_open: false,
            preview,
            reading_anchor: None,
          }),
        ),
        surface,
      )
    }
  }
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
fn Model::navigated(self : Self) -> Self {
  { ..self, navigation_epoch: self.navigation_epoch + 1, }
}

///|
fn select_document(
  model : Model,
  id : DocumentId,
  emit : Emit[Msg],
  editor : MarkdownEditor,
) -> (Model, Cmd) {
  guard model.page is Editing(editing) && editing.can_activate(model.workspace) else {
    return (model.cancel_selection(), none)
  }
  if model.workspace.is_remote_only(id) {
    return apply_ws(model, model.workspace.open_remote(id), emit)
  }
  guard id != editing.activation.id &&
    model.workspace.find(id) is Some(doc) &&
    model.workspace.is_visible(doc) &&
    !doc.deleting else {
    return (model.cancel_selection(), none)
  }
  let (next, command) = activate_doc(model, editing, id, emit, editor)
  enter_editor(next, command)
}

///|
fn reduce(
  model : Model,
  msg : Msg,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  fresh_id~ : () -> DocumentId = DocumentId::generate,
  now~ : () -> ChangeTime = ChangeTime::now,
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
    Opened(Ok(stored)) if model.page is Loading(compact, first_document) => {
      let workspace = Workspace::from_storage(stored)
      let model = model.with_workspace(workspace)
      let (model, page_cmd) = match workspace.initial_doc() {
        Some(id) => {
          let text = workspace.find(id).map_or("", doc => doc.text)
          let activation = { id, generation: 0, }
          let (preview, surface) = activate_surface(
            activation,
            text,
            Text,
            emit,
            editor,
          )
          (
            model.with_page(
              Editing({
                activation,
                deletion: NoDeletion,
                composing: false,
                mode: Text,
                menu_open: false,
                compact,
                preview,
                reading_anchor: None,
              }),
            ),
            surface,
          )
        }
        None => {
          let intent = if workspace.has_any_docs() {
            NewDocument
          } else {
            first_document
          }
          create_document(model, intent, emit, editor, fresh_id~, now~)
        }
      }
      let (model, account_cmd) = apply_ws(
        model,
        model.workspace.retry_account(),
        emit,
      )
      (model, batch([page_cmd, account_cmd]))
    }
    Opened(Err(failure)) if model.page is Loading(compact, _) =>
      (model.with_page(Recovery(failure, compact)), none)
    TextChanged(generation, change, time) if model.page is Editing(editing) => {
      guard generation == editing.activation.generation else {
        return (model, none)
      }
      let id = editing.activation.id
      let before = model.active_text()
      guard !editing.deletion_blocks_document_changes(model.workspace) &&
        change.apply(before) is Some(text) else {
        return (model, editor.restore(before))
      }
      if text == before {
        return (model, none)
      }
      let (workspace, ws_effects) = model.workspace.edit(id, text, time)
      let (preview, render) = editor.accepted(
        editing.preview,
        generation,
        text,
        change,
        emit.map(event => PreviewEvent(event)),
      )
      (
        model
        .with_workspace(workspace)
        .with_page(Editing({ ..editing, preview, })),
        batch([render, run_workspace_effects(ws_effects, emit)]),
      )
    }
    CompositionStarted(generation) if model.page is Editing(editing) &&
      generation == editing.activation.generation &&
      !editing.deletion_blocks_document_changes(model.workspace) =>
      (
        model.navigated().with_page(Editing({ ..editing, composing: true, })),
        none,
      )
    CompositionEnded(generation) if model.page is Editing(editing) &&
      generation == editing.activation.generation =>
      (model.with_page(Editing({ ..editing, composing: false, })), none)
    CreateRequested if model.page is Editing(_) =>
      create_document(model, NewDocument, emit, editor, fresh_id~, now~)
    ExampleSelected(owner, text) if model.page is Editing(editing) &&
      editing.activation == owner =>
      create_document(model, Example(text), emit, editor, fresh_id~, now~)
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
        return (model, notify(emit, "The Markdown file could not be imported."))
      }
      let id = fresh_id()
      let time = now()
      let (model, save_cmd) = apply_ws(
        model,
        model.workspace.import_doc(id, text, time),
        emit,
      )
      guard epoch == model.navigation_epoch &&
        model.page is Editing(editing) &&
        editing.deletion is NoDeletion &&
        editing.can_activate(model.workspace) else {
        return (model, save_cmd)
      }
      let (next, surface) = activate_doc(model, editing, id, emit, editor)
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
        editing.deletion is NoDeletion &&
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
        model.with_page(Editing({ ..editing, menu_open: false, })),
        if editing.menu_open {
          focus_after_render("loomark-more-actions")
        } else {
          none
        },
      )
    MenuToggled if model.page is Editing(editing) =>
      (
        model.with_page(Editing({ ..editing, menu_open: !editing.menu_open, })),
        none,
      )
    PaneEngaged(pane) if model.page is Editing(editing) =>
      (
        model.with_page(
          Editing({
            ..editing,
            mode: editing.mode.engaged(pane),
            reading_anchor: None,
          }),
        ),
        none,
      )
    ReadingAnchored(generation, anchor) if model.page is Editing(editing) &&
      generation == editing.activation.generation =>
      (
        model.with_page(Editing({ ..editing, reading_anchor: Some(anchor), })),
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
      (model.with_page(Editing({ ..editing, preview, })), command)
    }
    ViewportChanged(width) => {
      let compact = compact_viewport(width)
      match model.page {
        Loading(_, first_document) =>
          (model.with_page(Loading(compact, first_document)), none)
        Recovery(failure, _) =>
          (model.with_page(Recovery(failure, compact)), none)
        Editing(editing) =>
          (
            model.with_page(Editing({ ..editing, compact, })),
            if compact {
              @sidebar.sidebar_focus("loomark-document-sidebar")
            } else {
              none
            },
          )
      }
    }
    DeleteRequested(id) if model.page is Editing(editing) =>
      if editing.deletion != NoDeletion ||
        !(model.workspace.find(id) is Some(doc) && !doc.deleting) {
        (model, none)
      } else {
        (
          model.with_page(
            Editing({
              ..editing,
              deletion: DeleteConfirmation(id),
              menu_open: false,
            }),
          ),
          none,
        )
      }
    DeleteCancelled if model.page is Editing(editing) =>
      match editing.deletion {
        DeleteConfirmation(target) =>
          (
            model.with_page(Editing({ ..editing, deletion: NoDeletion, })),
            focus_after_render("loomark-delete-\{target}"),
          )
        NoDeletion => (model, none)
      }
    DeleteConfirmed(id) if model.page is Editing(editing) &&
      editing.deletion == DeleteConfirmation(id) => {
      let model = model.with_page(Editing({ ..editing, deletion: NoDeletion, }))
      let (model, ws_cmd) = apply_ws(model, model.workspace.delete(id), emit)
      let (model, rec_cmd) = model.reconcile_active(
        emit,
        editor,
        fresh_id~,
        now~,
      )
      (model, batch([ws_cmd, rec_cmd]))
    }
    AutosaveElapsed(id) =>
      apply_ws(model, model.workspace.autosave_elapsed(id), emit)
    DocSaved(req_id, id, ok) =>
      apply_ws(model, model.workspace.save_completed(req_id, id, ok), emit)
    DocDeleted(req_id, id, ok) => {
      let workspace = model.workspace.delete_completed(req_id, id, ok)
      let model = model.with_workspace(workspace)
      let (model, rec_cmd) = model.reconcile_active(
        emit,
        editor,
        fresh_id~,
        now~,
      )
      let err_cmd = if !ok {
        notify(emit, "The document could not be deleted.")
      } else {
        none
      }
      (model, batch([rec_cmd, err_cmd]))
    }
    VisibilityChanged(true) =>
      apply_ws(model, model.workspace.flush_all(), emit)
    VisibilityChanged(false) =>
      apply_ws(model, model.workspace.retry_account(), emit)
    AuthenticationReturned(_) | PageRestored | SignIn(_) =>
      update_sign_in(model, msg, emit)
    RetryAccount => apply_ws(model, model.workspace.retry_account(), emit)
    LogoutRequested => apply_ws(model, model.workspace.begin_logout(), emit)
    LogoutCompleted(confirmed) => {
      let model = model.with_workspace(
        model.workspace.logout_completed(confirmed),
      )
      let (model, rec_cmd) = model.reconcile_active(
        emit,
        editor,
        fresh_id~,
        now~,
      )
      let err_cmd = if confirmed {
        none
      } else {
        notify(emit, "Couldn’t confirm sign-out. Retry sign-out.")
      }
      (model, batch([rec_cmd, err_cmd]))
    }
    AccountResolved(result) => {
      let (model, ws_cmd) = apply_ws(
        model,
        model.workspace.account_resolved(result),
        emit,
      )
      let (model, rec_cmd) = model.reconcile_active(
        emit,
        editor,
        fresh_id~,
        now~,
      )
      (model, batch([ws_cmd, rec_cmd]))
    }
    DiscoveryCompleted(account, result) =>
      apply_ws(
        model,
        model.workspace.discovery_completed(account, result),
        emit,
      )
    RemoteFetched(account, id, result) => {
      let was_opening = model.workspace.opening_remote == Some(id)
      let (model, ws_cmd) = apply_ws(
        model,
        model.workspace.remote_fetched(account, id, result),
        emit,
      )
      if was_opening &&
        model.workspace.find(id) is Some(_) &&
        model.page is Editing(editing) &&
        !model.sign_in.blocks_editing() &&
        editing.can_activate(model.workspace) {
        let (next, act_cmd) = activate_doc(model, editing, id, emit, editor)
        enter_editor(next, batch([ws_cmd, act_cmd]))
      } else {
        (model, ws_cmd)
      }
    }
    DeliveryCompleted(account, id, op_id, result) =>
      apply_ws(
        model,
        model.workspace.delivery_completed(account, id, op_id, result),
        emit,
      )
    StartSync(id) => apply_ws(model, model.workspace.link_to_account(id), emit)
    AcceptRemote(id) => {
      let (model, ws_cmd) = apply_ws(
        model,
        model.workspace.accept_remote(id),
        emit,
      )
      guard model.page is Editing(editing) else { return (model, ws_cmd) }
      if editing.activation.id == id {
        match model.workspace.find(id) {
          Some(doc) if !doc.deleting => {
            let (next, act_cmd) = activate_doc(model, editing, id, emit, editor)
            (next, batch([ws_cmd, act_cmd]))
          }
          _ => {
            let (next, rec_cmd) = model.reconcile_active(
              emit,
              editor,
              fresh_id~,
              now~,
            )
            (next, batch([ws_cmd, rec_cmd]))
          }
        }
      } else {
        (model, ws_cmd)
      }
    }
    RetrySync(id) => apply_ws(model, model.workspace.retry_sync(id), emit)
    RetrySave(id) => apply_ws(model, model.workspace.retry_save(id), emit)
    RetryOpen(id) => apply_ws(model, model.workspace.open_remote(id), emit)
    DocumentSelected(id) => select_document(model, id, emit, editor)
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
    model.with_page(Editing({ ..editing, reading_anchor: None, }))
  }
}

///|
fn update(
  model : Model,
  msg : Msg,
  emit : Emit[Msg],
  editor : MarkdownEditor,
  fresh_id~ : () -> DocumentId = DocumentId::generate,
  now~ : () -> ChangeTime = ChangeTime::now,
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
    Forward(model, msg) => reduce(model, msg, emit, editor, fresh_id~, now~)
  }
  let (model, route) = settle_route(model, emit, editor)
  let model = release_anchor_on_text_change(previous, model)
  let (model, sign_in_command) = update_sign_in(
    model,
    SignIn(@sign_in.Refresh),
    emit,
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
