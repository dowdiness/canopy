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
  next_local_doc(workspace)
}

///|
fn next_local_doc(
  workspace : Workspace,
  excluding? : DocumentId,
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
  let hints : Array[Cmd] = []
  for event in events {
    match event {
      Forked(original_id, recovery_id) if next.page is Editing(editing) &&
        editing.target == Registered(original_id) => {
        hints.push(remember_hint(recovery_id))
        next = {
          ..next,
          page: Editing({ ..editing, target: Registered(recovery_id), }),
        }
      }
      Deleted(id) => next = next.with_deleted_card(id)
      _ => ()
    }
  }
  (next, batch(hints))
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
    doc.text(),
    editing.mode,
    editing.generation + 1,
    emit,
    editor,
  )
  (next, batch([surface, remember_hint(id)]))
}

///|
fn initial_state(
  emit : Emit[Msg],
  compact : Bool,
  first_document : CreationIntent,
  place : Place,
  initial_hint~ : DocumentId? = None,
) -> (Model, Cmd) {
  (
    {
      page: Loading(first_document, initial_hint),
      compact,
      workspace: Workspace::empty(),
      place,
      confirming: None,
      index: if place is Index(_) {
        empty_index()
      } else {
        empty_index().covered()
      },
      sign_in: @sign_in.SignIn(),
      cli_tokens: @cli_token_panel.Panel(),
      focus_mode: false,
      imports: [],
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
  let (mode, next_gen, place) = match model.page {
    Editing(editing) if model.can_change_document() =>
      (
        editing.mode,
        editing.generation + 1,
        model.place.with_document_in_front(),
      )
    Loading(_, _) => (EditorMode::Text, 0, model.place)
    OpeningNew(mode, gen) =>
      (
        mode,
        gen,
        // Behind the index if the person went back to it.
        if model.place is Editor(_) {
          Editor(Stay)
        } else {
          model.place
        },
      )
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
    { ..model.navigated(), workspace, place, },
    target,
    text,
    mode,
    next_gen,
    emit,
    editor,
  )
  io.append(ws_effects)
  let command = batch([
    surface,
    if intent is Example(_) {
      caret_at_start_after_render()
    } else {
      none
    },
  ])
  (next, command)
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
fn confirm_deletion(model : Model, asked : Confirmation) -> (Model, Cmd) {
  guard model.page is Editing(editing) &&
    model.confirming is None &&
    can_be_deleted(model.workspace, asked.id) else {
    return (model, none)
  }
  (
    {
      ..model,
      confirming: Some(asked),
      page: Editing({ ..editing, menu_open: false, }),
    },
    @recent_documents.show_delete_dialog(),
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
    | NotesRequested(_)
    | LogoutRequested => true
    _ => false
  }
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
  let msg = match msg {
    UrlRequested(Internal(url)) if model.place is Index(_) =>
      match index_route(url) {
        Some(CardFromIndex(id)) => DocumentSelected(id)
        Some(NewFromIndex) => CreateRequested
        Some(IndexPage) | None => msg
      }
    _ => msg
  }
  let model = if is_user_mutating(msg) {
    interrupt_sign_in(model)
  } else {
    model
  }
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
                  workspace.find(id).map_or("", Doc::text),
                  Text,
                  0,
                  emit,
                  editor,
                )
              None => {
                let intent = if workspace.docs().any(_ => true) {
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
            return (model, batch([page_cmd, ws_cmd]))
          }
          Opened(Err(failure)) if model.page is Loading(_, _) =>
            return ({ ..model, page: Recovery(failure), }, ws_cmd)
          NotRemoved(_) =>
            return (
              model,
              batch([ws_cmd, emit(Notify("The document was not deleted."))]),
            )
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
      guard model.confirming is None && change.apply(before) is Ok(text) else {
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
      model.confirming is None =>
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
          ..model,
          place: model.place.without_choice(),
          imports: [..model.imports, epoch],
        },
        @browser.read(
          file,
          emit.map(result => ImportReadCompleted(epoch, result)),
        ),
      )
    }
    ImportReadCompleted(epoch, result) => {
      let imports = model.imports.copy()
      if imports.search(epoch) is Some(i) {
        ignore(imports.remove(i))
      }
      let model = { ..model, imports, }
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
        model.can_change_document() else {
        return (model, save_cmd)
      }
      let place = model.place.with_document_in_front()
      let (next, surface) = activate_doc(
        { ..model, place, },
        editing,
        id,
        emit,
        editor,
        remember_hint,
      )
      (next, batch([save_cmd, surface]))
    }
    ExportRequested if model.page is Editing(_) => {
      let (filename, text) = export_payload(model)
      (model, @browser.download(filename, text))
    }
    ModeSelected(kind) => model.change_editor_mode(kind, emit, editor)
    FocusModeToggled | EscapePressed if msg is FocusModeToggled ||
      model.focus_mode => {
      guard model.page is Editing(editing) &&
        model.can_change_document() &&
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
    DeleteRequested(id) => confirm_deletion(model, { id, from_card: false, })
    IndexDeleteRequested(id) if model.place is Index(_) =>
      confirm_deletion(model, { id, from_card: true, })
    DeleteCancelled if model.confirming is Some({ id, from_card, }) =>
      (
        { ..model, confirming: None, },
        if from_card {
          @browser.focus_after_render(@document_index.card_delete_dom_id(id))
        } else {
          @browser.focus_after_render(
            "loomark-delete-\{id}",
            prevent_scroll=true,
          )
        },
      )
    DeleteConfirmed(id) if model.confirming is Some(asked) && asked.id == id =>
      apply_ws(
        { ..model, confirming: None, },
        model.workspace.delete(id, ids~),
        io,
        remember_hint,
      )
    VisibilityChanged(true) =>
      apply_ws(model, model.workspace.flush_all(ids~), io, remember_hint)
    VisibilityChanged(false) | RecheckAccount =>
      apply_ws(model, model.workspace.recheck_account(), io, remember_hint)
    RetryAccount =>
      apply_ws(model, model.workspace.retry_account(), io, remember_hint)
    AuthenticationReturned(_) | PageRestored | SignIn(_) =>
      update_sign_in(model, msg, emit, io, remember_hint)
    CliTokens(event) => update_cli_tokens(model, event, emit)
    LogoutRequested =>
      apply_ws(model, model.workspace.begin_logout(), io, remember_hint)
    StartSync(id) =>
      apply_ws(
        model,
        model.workspace.link_to_account(id, ids~),
        io,
        remember_hint,
      )
    AcceptRemote(id) => {
      let (model, ws_cmd) = apply_ws(
        model,
        model.workspace.accept_remote(id, ids~),
        io,
        remember_hint,
      )
      guard model.page is Editing(editing) && editing.id() == id else {
        return (model, ws_cmd)
      }
      guard model.workspace.find(id) is Some(doc) && !doc.is_deleting() else {
        return (model, ws_cmd)
      }
      let (next, surface) = activate_doc(
        model, editing, id, emit, editor, remember_hint,
      )
      (next, batch([ws_cmd, surface]))
    }
    RetryDocument(id) =>
      apply_ws(model, model.workspace.retry(id, ids~), io, remember_hint)
    DownloadRequested(id) if model.place.waits_for() == Some(id) =>
      apply_ws(model, model.workspace.download(id), io, remember_hint)
    DocumentSelected(id) if model.can_change_document() => {
      let place : Place = match model.place {
        Embedded(_) => Embedded(Some(id))
        // The URL names a document while its text is read, so that Back gives
        // it up.
        Index(_) => Index(Some(id))
        // The person can go on with the text if it cannot be read.
        Editor(_) => Editor(Chosen(id))
      }
      let model = { ..model.navigated(), place, }
      apply_ws(model, model.workspace.download(id), io, remember_hint)
    }
    UrlChanged(url) => follow_url(model, url, io, remember_hint)
    UrlRequested(Internal(url)) if model.place is Index(_) =>
      (model, @nav.push_url("#" + url.fragment.unwrap_or("/")))
    UrlRequested(External(href)) if model.place is Index(_) =>
      (model, @nav.load(href))
    NotesRequested(back) if model.mounted() is Some(_) &&
      model.place is Editor(next) =>
      (
        { ..model.navigated(), place: Editor(Linked(AtIndex)), },
        if next is Linked(AtIndex) {
          none
        } else if back {
          @nav.back()
        } else {
          @nav.push_url("#/")
        },
      )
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
      on_new=if model.place is Index(_) { emit(CreateRequested) } else { none },
    )
    return ({ ..model, index, }, command, io)
  }
  let previous = model
  let (model, command) = reduce(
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
  let (model, settle_command) = settle(
    model,
    emit,
    editor,
    io,
    remember_hint,
    fresh_id~,
  )
  let model = release_anchor_on_text_change(previous, model)
  let (model, sign_in_command) = update_sign_in(
    model,
    SignIn(@sign_in.Refresh),
    emit,
    io,
    remember_hint,
  )
  let model = { ..model, index: settle_index(previous, model), }
  let model = settle_cli_tokens(model, msg)
  let focus = match (model.place, model.page) {
    (Index(_), _) => none
    (_, Editing(editing)) if previous.place is Index(_) ||
      !(previous.page is Editing(before) &&
      before.generation == editing.generation) =>
      focus_editor_after_render(editing.mode)
    _ if previous.cli_tokens.is_open() && !model.cli_tokens.is_open() =>
      @browser.focus_after_render("loomark-more-actions", prevent_scroll=true)
    _ => none
  }
  let shown = match msg {
    UrlChanged(url) => Some(Route::parse(url).unwrap_or(AtIndex))
    // This has a command of its own.
    NotesRequested(_) if model.route() == Some(AtIndex) => Some(AtIndex)
    _ => previous.route()
  }
  (
    model,
    batch([
      command,
      settle_command,
      sign_in_command,
      history(shown, model.route()),
      focus,
    ]),
    io,
  )
}
