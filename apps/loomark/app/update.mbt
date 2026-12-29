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
  host : Host,
) -> (Model, Cmd) {
  let { workspace, io, events, } = transition
  let shown = model.active_text()
  let mut model = { ..model, workspace, }
  let commands = [(host.run)(io)]
  for event in events {
    let (next, command) = match event {
      Opened(unreadable) if model.page is Loading(first_document, hint) =>
        open_first_document(
          { ..model, unreadable, },
          first_document,
          hint,
          host,
        )
      StorageUnavailable if model.page is Loading(_, _) =>
        ({ ..model, page: StorageUnavailable, }, none)
      Deleted(id) => (model.with_deleted_card(id), none)
      Replaced(id) if model.page is Editing(editing) &&
        editing.target == Registered(id) =>
        replace_shown_text(model, editing, shown, host)
      NotRemoved(_) =>
        (model, (host.emit)(Notify("The document was not deleted.")))
      LogoutCompleted(false) =>
        (
          model,
          (host.emit)(Notify("Couldn’t confirm sign-out. Retry sign-out.")),
        )
      Opened(_) | StorageUnavailable | Replaced(_) | LogoutCompleted(true) =>
        (model, none)
    }
    model = next
    commands.push(command)
  }
  (model, batch(commands))
}

///|
fn open_first_document(
  model : Model,
  first_document : CreationIntent,
  hint : DocumentId?,
  host : Host,
) -> (Model, Cmd) {
  let workspace = model.workspace
  if initial_doc(workspace, hint) is Some(id) && workspace.find(id) is Some(doc) {
    return mount_doc(model, Registered(id), doc.text(), Text, 0, host)
  }
  let is_first_visit = workspace.docs().next() is None
  create_document(
    model,
    if is_first_visit {
      first_document
    } else {
      NewDocument
    },
    host,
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
  host : Host,
) -> (Model, Cmd) {
  let (preview, surface) = host.editor.activate(
    generation,
    text,
    mode.kind(),
    host.emit.map(event => PreviewEvent(event)),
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
/// Show the text that the mounted document has now instead of `shown`. The
/// caret stays in its line.
fn replace_shown_text(
  model : Model,
  editing : EditingDocument,
  shown : String,
  host : Host,
) -> (Model, Cmd) {
  let text = model.active_text()
  let (preview, render) = host.editor.accepted(
    editing.preview,
    editing.generation,
    text,
    ReplaceAll(text),
    host.emit.map(event => PreviewEvent(event)),
  )
  (
    { ..model, page: Editing({ ..editing, preview, }), },
    batch([
      keeping_caret(before=shown, after=text, host.editor.restore(text)),
      render,
    ]),
  )
}

///|
fn activate_doc(
  model : Model,
  editing : EditingDocument,
  id : DocumentId,
  host : Host,
) -> (Model, Cmd) {
  guard model.workspace.find(id) is Some(doc) else { return (model, none) }
  let (next, surface) = mount_doc(
    model,
    Registered(id),
    doc.text(),
    editing.mode,
    editing.generation + 1,
    host,
  )
  (next, batch([surface, (host.remember)(id)]))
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
      unreadable: {},
      held: [],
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
  host : Host,
) -> (Model, Cmd) {
  let (mode, generation, place) = match model.page {
    Loading(_, _) => (EditorMode::Text, 0, model.place)
    Editing(editing) if model.can_change_document() =>
      (
        editing.mode,
        editing.generation + 1,
        model.place.with_document_in_front(),
      )
    Editing(_) | StorageUnavailable => return (model, none)
  }
  let id = (host.ids.document_id)()
  let model = { ..model.navigated(), place, }
  match intent {
    NewDocument => mount_doc(model, Draft(id), "", mode, generation, host)
    Example(text) => {
      let (model, save_cmd) = apply_ws(
        model,
        model.workspace.create_doc(id, text, (host.now)()),
        host,
      )
      let (model, surface) = mount_doc(
        model,
        Registered(id),
        text,
        mode,
        generation,
        host,
      )
      (model, batch([save_cmd, surface, caret_at_start_after_render()]))
    }
  }
}

///|
fn Model::change_editor_mode(
  self : Self,
  kind : @editor.Mode,
  host : Host,
) -> (Self, Cmd) {
  guard self.page is Editing(editing) else { return (self, none) }
  let { emit, editor, .. } = host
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
/// The person does something else than signing in.
fn interrupts_sign_in(msg : Msg) -> Bool {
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
    Notify(_)
    | Sync(_)
    | NotificationFocusReturn
    | AuthenticationReturned(_)
    | CompositionEnded(_)
    | ModeSelected(_)
    | FocusModeToggled
    | ReadingAnchored(_, _)
    | MenuToggled
    | EscapePressed
    | ImportReadCompleted(_, _)
    | ExportRequested
    | UnreadableSaved
    | PreviewEvent(_)
    | PaneEngaged(_)
    | ViewportChanged(_)
    | VisibilityChanged(_)
    | PageRestored
    | RetryAccount
    | RecheckAccount
    | RetryDocument(_)
    | DownloadRequested(_)
    | SignIn(_)
    | CliTokens(_)
    | IndexMsg(_)
    | UrlRequested(_)
    // It interrupts by itself, if the URL is not the one that Loomark set.
    | UrlChanged(_) => false
  }
}

///|
fn reduce(model : Model, msg : Msg, host : Host) -> (Model, Cmd) {
  let { emit, editor, ids, now, .. } = host
  let msg = match msg {
    UrlRequested(Internal(url)) if model.place is Index(_) &&
      Route::parse(url) is Some(AtDocument(id)) => DocumentSelected(id)
    _ => msg
  }
  let model = if interrupts_sign_in(msg) {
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
      let transition = model.workspace.apply_response(sync_msg.response(), ids~)
      if model.page is Editing({ composing: true, target: Registered(id), .. }) &&
        transition.events.any(event => event is Replaced(by) && by == id) {
        // Another text would break off the IME composition.
        ({ ..model, held: [..model.held, sync_msg], }, none)
      } else {
        apply_ws(model, transition, host)
      }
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
      let id = editing.id()
      let transition = match editing.target {
        Draft(_) => model.workspace.create_doc(id, text, time)
        Registered(_) => model.workspace.edit(id, text, time)
      }
      let (model, save_cmd) = apply_ws(model, transition, host)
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
          page: Editing({ ..editing, target: Registered(id), preview, }),
        },
        batch([save_cmd, render]),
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
      create_document(model, NewDocument, host)
    ExampleSelected(generation, text) if model.page is Editing(editing) &&
      generation == editing.generation =>
      create_document(model, Example(text), host)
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
      let id = (ids.document_id)()
      let (model, save_cmd) = apply_ws(
        model,
        model.workspace.import_doc(id, text, now(), ids~),
        host,
      )
      guard epoch == model.navigation_epoch &&
        model.page is Editing(editing) &&
        model.can_change_document() else {
        return (model, save_cmd)
      }
      let place = model.place.with_document_in_front()
      let (next, surface) = activate_doc({ ..model, place, }, editing, id, host)
      (next, batch([save_cmd, surface]))
    }
    ExportRequested if model.page is Editing(_) => {
      let (filename, text) = export_payload(model)
      (model, @browser.download(filename, text))
    }
    UnreadableSaved =>
      (
        model,
        @browser.download(
          "loomark-unreadable.json",
          @json.ToJson::to_json(model.unreadable).stringify(indent=2),
        ),
      )
    ModeSelected(kind) => model.change_editor_mode(kind, host)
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
        host,
      )
    VisibilityChanged(true) =>
      apply_ws(model, model.workspace.flush_all(ids~), host)
    // The person may come from another tab, which may have stored something.
    VisibilityChanged(false) => {
      let (model, account) = apply_ws(
        model,
        model.workspace.recheck_account(),
        host,
      )
      let (model, storage) = apply_ws(model, model.workspace.reread(), host)
      (model, batch([account, storage]))
    }
    RecheckAccount => apply_ws(model, model.workspace.recheck_account(), host)
    RetryAccount => apply_ws(model, model.workspace.retry_account(), host)
    AuthenticationReturned(true) =>
      update_sign_in(model, AuthenticationFailed, host)
    PageRestored => update_sign_in(model, PageRestored, host)
    SignIn(event) => update_sign_in(model, event, host)
    CliTokens(event) => update_cli_tokens(model, event, emit)
    LogoutRequested => apply_ws(model, model.workspace.begin_logout(), host)
    StartSync(id) =>
      apply_ws(model, model.workspace.link_to_account(id, ids~), host)
    AcceptRemote(id) =>
      apply_ws(model, model.workspace.accept_remote(id, ids~), host)
    RetryDocument(id) => apply_ws(model, model.workspace.retry(id, ids~), host)
    DownloadRequested(id) if model.place.waits_for() == Some(id) =>
      apply_ws(model, model.workspace.download(id), host)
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
      apply_ws(model, model.workspace.download(id), host)
    }
    UrlChanged(url) => follow_url(model, url, host)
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
/// Go on with what was held up by an IME composition.
fn Model::release_held(self : Self, host : Host) -> (Self, Cmd) {
  if self.held.is_empty() || self.page is Editing({ composing: true, .. }) {
    return (self, none)
  }
  ({ ..self, held: [], }, batch(self.held.map(msg => (host.emit)(Sync(msg)))))
}

///|
fn Model::update(self : Self, msg : Msg, host : Host) -> (Self, Cmd) {
  let model = self
  if msg is IndexMsg(event) {
    let (index, command) = model.index.update(
      event,
      on_new=if model.place is Index(_) {
        (host.emit)(CreateRequested)
      } else {
        none
      },
    )
    return ({ ..model, index, }, command)
  }
  let previous = model
  let (model, command) = reduce(model, msg, host)
  let (model, settle_command) = settle(model, host)
  let model = release_anchor_on_text_change(previous, model)
  let (model, sign_in_command) = update_sign_in(model, Refresh, host)
  let model = { ..model, index: settle_index(previous, model), }
  let model = settle_cli_tokens(model, msg)
  let (model, released) = model.release_held(host)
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
      released,
      history(shown, model.route()),
      focus,
    ]),
  )
}
