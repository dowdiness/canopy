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
fn Model::change_editor_mode(
  self : Self,
  kind : @editor.Mode,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
) -> (Self, @rabbita.Cmd) {
  guard self.page is Editing(editing) else { return (self, @cmd.none) }
  let previous = editing.mode
  let mode = previous.chosen(kind)
  guard mode != previous else { return (self, @cmd.none) }
  // A held anchor is still the reading position: measuring it again would
  // only add each pane's rounding. This includes one waiting for a Preview
  // that is still being prepared.
  let capture = match editing.reading_anchor {
    Some(_) => @cmd.none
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
    editing.documents.text(editing.activation.key).unwrap_or(""),
    previous.kind(),
    mode.kind(),
    emit.map(event => PreviewEvent(event)),
  )
  (
    self.with_page(Editing({ ..editing, mode, preview, })),
    @cmd.batch([capture, command]),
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
fn export_payload(editing : EditingDocument) -> (String, String) {
  let text = editing.documents.text(editing.activation.key).unwrap_or("")
  let name = @document_lead.derive_name(text)
  let filename = if !name.is_empty() { name + ".md" } else { "untitled.md" }
  (filename, text)
}

///|
fn EditingDocument::deletion_blocks_document_changes(self : Self) -> Bool {
  let key = self.activation.key
  self.documents.delete_status(key) is Some(DeletePending) ||
  (self.deletion is DeleteConfirmation(target) && target == key)
}

///|
fn EditingDocument::can_activate(self : Self) -> Bool {
  !self.documents.is_composing(self.activation.key) &&
  !self.deletion_blocks_document_changes()
}

///|
fn activate_surface(
  activation : Activation,
  text : String,
  mode : EditorMode,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
) -> (@editor.EditorState, @rabbita.Cmd) {
  let (preview, command) = editor.activate(
    activation.generation,
    text,
    mode.kind(),
    emit.map(event => PreviewEvent(event)),
  )
  (preview, @cmd.batch([command, focus_editor_after_render(mode)]))
}

///|
fn EditingDocument::activate(
  self : Self,
  target : @documents.ActivationTarget,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
) -> (EditingDocument, @rabbita.Cmd) {
  let document = target.document
  let activation = {
    key: target.key,
    generation: self.activation.generation + 1,
  }
  let (preview, surface) = activate_surface(
    activation,
    document.text(),
    self.mode,
    emit,
    editor,
  )
  let remember = match target.resume_hint {
    Some(hint) => hint.remember()
    None => @cmd.none
  }
  let documents = self.documents.discard_untouched(self.activation.key)
  (
    {
      ..self,
      documents,
      activation,
      preview,
      menu_open: false,
      reading_anchor: None,
    },
    @cmd.batch([surface, remember]),
  )
}

///|
fn activate_open(
  model : Model,
  command : @rabbita.Cmd,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
) -> (Model, @rabbita.Cmd) {
  guard model.page is Editing(editing) &&
    !model.sign_in.blocks_editing() &&
    editing.can_activate() &&
    model.page.saved_documents() is Some(saved) else {
    return (model, command)
  }
  let (replication, opened, effect) = model.replication.take_selection(saved)
  let command = @cmd.batch([
    command,
    effect.map_or(@cmd.none, value => run_replication_effect(saved, value, emit)),
  ])
  guard opened is Some(opened) &&
    editing.documents.open_replica(opened.replica())
    is Opened(documents, target) else {
    return ({ ..model, replication, }, command)
  }
  let (editing, activation_command) = { ..editing, documents, }.activate(
    target, emit, editor,
  )
  (
    { ..model, page: Editing(editing), replication, },
    @cmd.batch([command, activation_command]),
  )
}

///|
fn install_document_transition(
  editing : EditingDocument,
  transition : @documents.Transition,
) -> EditingDocument {
  { ..editing, documents: transition.model, }
}

///|
fn document_update_notice(error : @documents.UpdateError) -> String {
  match error {
    DocumentMissing(_) => "This document is no longer available."
    PendingDeletion(_) =>
      "This document is being deleted. Saving cannot be retried."
    CompositionInProgress(_) =>
      "Finish composing text before retrying the save. Your text has been retained."
    DocumentMismatch(_) =>
      "Document acknowledgment did not match the current document. The current document was retained."
    DocumentAlreadyExists(_) =>
      "This document already exists. Reopen the current document to recover."
    InvalidAcknowledgment(_) =>
      "Document storage returned an invalid acknowledgment. The current document was retained."
  }
}

///|
fn document_update(
  editing : EditingDocument,
  event : @documents.Msg,
) -> (EditingDocument, DocumentUpdate) {
  try {
    match editing.documents.update(event) {
      Applied(transition) =>
        (
          install_document_transition(editing, transition),
          DocumentUpdate::Updated(transition),
        )
      Unchanged => (editing, DocumentUpdate::Unchanged)
      Superseded => (editing, DocumentUpdate::Obsolete)
    }
  } catch {
    error => (editing, DocumentUpdate::Fault(document_update_notice(error)))
  }
}

///|
/// Why a document created with text could not be added.
priv suberror CreationFault {
  IdentityInUse
  EditRejected(@documents.EditError)
}

///|
/// An untouched New is ephemeral. Only the first edit can emit storage actions.
fn create_with_text(
  documents : @documents.Model,
  document_id : @source_repository.DocumentId,
  text : String,
  changed_at : @source_repository.ChangeTime,
) -> @documents.Transition raise CreationFault {
  let created = documents.create(document_id, changed_at) catch {
    DocumentAlreadyExists(_) => raise IdentityInUse
  }
  if text == "" {
    return created
  }
  let edit = created.model.edit(
    @documents.Key::source(document_id),
    text,
    changed_at,
  ) catch {
    error => raise EditRejected(error)
  }
  match edit {
    Changed(edited) => edited
    SameText => created
  }
}

///|
fn document_edit_notice(error : @documents.EditError) -> String {
  match error {
    DocumentMissing(_) =>
      "The document is no longer available. Reopen it to continue."
    PendingDeletion(_) =>
      "This document is being deleted and can no longer be edited."
  }
}

///|
fn initial_page(
  emit : @rabbita.Emit[Msg],
  compact : Bool,
  first_document : CreationIntent,
) -> (Page, @rabbita.Cmd) {
  (
    Loading(compact, first_document),
    @source_repository.open(emit.map(result => Opened(result))),
  )
}

///|
fn update_page(
  model : Page,
  msg : Msg,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
) -> (Page, @rabbita.Cmd) {
  match (model, msg) {
    (Loading(compact, first_document), Opened(Ready(saved, initial))) =>
      match initial {
        Some(document) => {
          let documents = @documents.Model(saved)
          let activation = {
            key: @documents.Key::source(document.id()),
            generation: 0,
          }
          let (preview, command) = activate_surface(
            activation,
            document.text(),
            Text,
            emit,
            editor,
          )
          (
            Editing({
              activation,
              documents,
              deletion: NoDeletion,
              mode: Text,
              menu_open: false,
              compact,
              preview,
              reading_anchor: None,
            }),
            command,
          )
        }
        None => {
          let documents = @documents.Model(saved)
          let opening : OpeningNewContext = {
            documents,
            mode: Text,
            compact,
            next_activation_generation: 0,
          }
          // Synced documents keep no Source, so Replicas alone still mean
          // the person has written here; only an empty repository is a first visit.
          let intent = if saved.replicas().next() is None {
            first_document
          } else {
            NewDocument
          }
          (OpeningNew(opening, intent), @cmd.none)
        }
      }
    (Loading(compact, _), Opened(OpenFailed(failure))) =>
      (Recovery(failure, compact), @cmd.none)
    (Editing(editing), PaneEngaged(pane)) =>
      (
        Editing({
          ..editing,
          mode: editing.mode.engaged(pane),
          reading_anchor: None,
        }),
        @cmd.none,
      )
    (Editing(editing), ReadingAnchored(generation, anchor)) =>
      if generation == editing.activation.generation {
        (Editing({ ..editing, reading_anchor: Some(anchor), }), @cmd.none)
      } else {
        (Editing(editing), @cmd.none)
      }
    (Editing(editing), MenuToggled) =>
      (Editing({ ..editing, menu_open: !editing.menu_open, }), @cmd.none)
    (Editing(editing), EscapePressed) =>
      (
        Editing({ ..editing, menu_open: false, }),
        if editing.menu_open {
          focus_after_render("loomark-more-actions")
        } else {
          @cmd.none
        },
      )
    (Editing(editing), ExportRequested) => {
      let (filename, text) = export_payload(editing)
      (Editing(editing), @browser.download(filename, text))
    }
    (Editing(editing), PreviewEvent(event)) => {
      let (preview, command) = editor.update(
        editing.preview,
        editing.activation.generation,
        editing.documents.text(editing.activation.key).unwrap_or(""),
        event,
        emit.map(event => PreviewEvent(event)),
      )
      (Editing({ ..editing, preview, }), command)
    }
    (Loading(_, first_document), ViewportChanged(width)) =>
      (Loading(compact_viewport(width), first_document), @cmd.none)
    (OpeningNew(opening, creation), ViewportChanged(width)) =>
      (
        OpeningNew({ ..opening, compact: compact_viewport(width), }, creation),
        @cmd.none,
      )
    (Recovery(failure, _), ViewportChanged(width)) =>
      (Recovery(failure, compact_viewport(width)), @cmd.none)
    (Editing(editing), ViewportChanged(width)) => {
      let compact = compact_viewport(width)
      (
        Editing({ ..editing, compact, }),
        if compact {
          @sidebar.sidebar_focus("loomark-document-sidebar")
        } else {
          @cmd.none
        },
      )
    }
    (Editing(editing), DeleteRequested(document_id)) =>
      if editing.deletion != NoDeletion ||
        editing.documents.text(document_id) is None {
        (Editing(editing), @cmd.none)
      } else {
        match editing.documents.delete_status(document_id) {
          Some(Deletable)
          | Some(DeleteFailed(_))
          | Some(DeletePersistenceFailed(_)) =>
            (
              Editing({
                ..editing,
                deletion: DeleteConfirmation(document_id),
                menu_open: false,
              }),
              @cmd.none,
            )
          _ => (Editing(editing), @cmd.none)
        }
      }
    (Editing(editing), DeleteCancelled) =>
      match editing.deletion {
        DeleteConfirmation(target) =>
          (
            Editing({ ..editing, deletion: NoDeletion, }),
            focus_after_render("loomark-delete-\{target}"),
          )
        NoDeletion => (Editing(editing), @cmd.none)
      }
    _ => (model, @cmd.none)
  }
}

///|
fn Page::documents_state(self : Self) -> @documents.Model? {
  match self {
    Editing(editing) => Some(editing.documents)
    OpeningNew(preparing, _) => Some(preparing.documents)
    Loading(_, _) | Recovery(_, _) => None
  }
}

///|
fn Page::saved_documents(self : Self) -> @source_repository.SavedDocuments? {
  self.documents_state().map(documents => documents.snapshot())
}

///|
fn Page::begin_fork(
  self : Self,
  write : @source_repository.ReplicaWrite,
) -> Page? {
  guard write is @source_repository.ReplicaWrite::Fork(replica, recovery) else {
    return None
  }
  match self {
    Editing(editing) => {
      let documents = editing.documents.begin_fork(write) catch {
        _ => return None
      }
      let original = @documents.Key::replica(
        replica.account(),
        replica.document_id(),
      )
      let activation = if editing.activation.key == original {
        { ..editing.activation, key: @documents.Key::source(recovery.id()), }
      } else {
        editing.activation
      }
      Some(Editing({ ..editing, documents, activation, }))
    }
    OpeningNew(opening, creation) => {
      let documents = opening.documents.begin_fork(write) catch {
        _ => return None
      }
      Some(OpeningNew({ ..opening, documents, }, creation))
    }
    Loading(_, _) | Recovery(_, _) => None
  }
}

///|
fn Page::project_account(
  self : Self,
  account : @source_repository.AccountId,
) -> Self {
  match self {
    Editing(editing) =>
      Editing({
        ..editing,
        documents: editing.documents.project_account(account),
      })
    OpeningNew(opening, creation) =>
      OpeningNew(
        { ..opening, documents: opening.documents.project_account(account), },
        creation,
      )
    Loading(_, _) | Recovery(_, _) => self
  }
}

///|
fn Page::hide_accounts(self : Self) -> Self {
  match self {
    Editing(editing) =>
      Editing({ ..editing, documents: editing.documents.hide_accounts(), })
    OpeningNew(opening, creation) =>
      OpeningNew(
        { ..opening, documents: opening.documents.hide_accounts(), },
        creation,
      )
    Loading(_, _) | Recovery(_, _) => self
  }
}

///|
fn persist_replica(
  saved : @source_repository.SavedDocuments,
  attempt : @replica_persistence.Attempt,
  emit : @rabbita.Emit[Msg],
) -> @rabbita.Cmd {
  @source_repository.persist_replica_write(
    saved,
    attempt.write(),
    emit.map(result => Sync(ReplicaWriteCompleted(attempt, result))),
  )
}

///|
fn submit_replica(
  model : Model,
  write : @source_repository.ReplicaWrite,
  emit : @rabbita.Emit[Msg],
) -> (Model, @rabbita.Cmd) {
  guard model.page.saved_documents() is Some(saved) else {
    return (model, @cmd.none)
  }
  apply_replication(model, saved, model.replication.submit(write), emit)
}

///|
fn apply_replication(
  model : Model,
  saved : @source_repository.SavedDocuments,
  transition : (@replication.State, @replication.Effect?),
  emit : @rabbita.Emit[Msg],
) -> (Model, @rabbita.Cmd) {
  let (replication, effect) = transition
  (
    { ..model, replication, },
    effect.map_or(@cmd.none, value => run_replication_effect(saved, value, emit)),
  )
}

///|
/// Apply child actions before returning from the current root update. Only
/// browser work becomes a Cmd; Documents-to-Replication handoffs stay atomic.
fn apply_document_actions(
  model : Model,
  actions : ArrayView[@documents.Action],
  emit : @rabbita.Emit[Msg],
) -> (Model, @rabbita.Cmd) {
  guard !actions.is_empty() && model.page.saved_documents() is Some(saved) else {
    return (model, @cmd.none)
  }
  let commands = []
  let replication = actions.fold(init=model.replication, (state, action) => {
    let (next, effect) = match action {
      SaveReplica(edit) => state.save_local(edit.durable(), edit.document())
      DeleteReplica(edit) => state.delete_local(edit.durable(), edit.document())
      StoreReplica(write) => state.submit(write)
      RetryReplica(account, document_id) =>
        state.retry_document(account, document_id)
      ArmMaximum(id) => {
        commands.push(
          @cmd.delay(emit(DocumentMaximumElapsed(id)), AUTOSAVE_MAXIMUM_MS),
        )
        return state
      }
      PersistSource(operation) => {
        commands.push(
          @source_repository.save(
            saved,
            operation.document,
            emit.map(result => {
              match result {
                @source_repository.SaveResult::Stored(document) =>
                  DocumentSaved(operation, document)
                SaveFailed(failure) => DocumentSaveFailed(operation, failure)
              }
            }),
          ),
        )
        return state
      }
      DeleteSource(operation) => {
        commands.push(
          @source_repository.delete(
            saved,
            operation.document_id,
            emit.map(result => {
              match result {
                @source_repository.DeleteResult::Deleted(document_id) =>
                  DocumentDeleted(operation, document_id)
                DeleteFailed(failure) =>
                  DocumentDeleteFailed(operation, failure)
              }
            }),
          ),
        )
        return state
      }
    }
    if effect is Some(effect) {
      commands.push(run_replication_effect(saved, effect, emit))
    }
    next
  })
  ({ ..model, replication, }, @cmd.batch(commands))
}

///|
fn run_sync_action(
  action : @sync.Action,
  saved : @source_repository.SavedDocuments,
  emit : @rabbita.Emit[Msg],
) -> @rabbita.Cmd {
  match action {
    CreateOperation(attempt) =>
      @source_repository.operation_id(
        emit.map(result => Sync(OperationPrepared(attempt, result))),
      )
    Deliver(attempt, operation) =>
      @document_http.deliver(
        attempt.account(),
        attempt.document_id(),
        operation,
        emit.map(result => Sync(DeliveryCompleted(attempt, result))),
      )
    GetRemote(attempt) =>
      @document_http.get(
        attempt.account(),
        attempt.document_id(),
        emit.map(result => Sync(RemoteCompleted(attempt, result))),
      )
    OpenRemote(attempt) =>
      @document_http.get(
        attempt.account(),
        attempt.document_id(),
        emit.map(result => Sync(OpenCompleted(attempt, result))),
      )
    CreateRecovery(attempt) =>
      emit(Sync(RecoveryCreated(attempt, @source_repository.create(saved))))
  }
}

///|
fn run_replication_effect(
  saved : @source_repository.SavedDocuments,
  effect : @replication.Effect,
  emit : @rabbita.Emit[Msg],
) -> @rabbita.Cmd {
  match effect {
    Persist(attempt) => persist_replica(saved, attempt, emit)
    Network(action) => run_sync_action(action, saved, emit)
  }
}

///|
fn run_replication_effects(
  saved : @source_repository.SavedDocuments,
  effects : Array[@replication.Effect],
  emit : @rabbita.Emit[Msg],
) -> @rabbita.Cmd {
  @cmd.batch(effects.map(effect => run_replication_effect(saved, effect, emit)))
}

///|
fn discover(
  sync : @sync.State,
  account : @source_repository.AccountId,
  emit : @rabbita.Emit[Msg],
) -> (@sync.State, @rabbita.Cmd) {
  let (sync, discovery) = sync.begin_discovery()
  match discovery {
    Some(id) =>
      (
        sync,
        @document_http.discover(
          account,
          emit.map(result => Sync(DiscoveryCompleted(account, id, result))),
        ),
      )
    None => (sync, @cmd.none)
  }
}

///|
fn settle_replica(
  model : Model,
  replica : @source_repository.DocumentReplica,
  emit : @rabbita.Emit[Msg],
) -> (Model, @rabbita.Cmd) {
  guard model.page.saved_documents() is Some(saved) else {
    return (model, @cmd.none)
  }
  apply_replication(
    model,
    saved,
    model.replication.settle_replica(replica),
    emit,
  )
}

///|
fn settle_account(
  model : Model,
  account : @source_repository.AccountId,
  emit : @rabbita.Emit[Msg],
  retry_failed~ : Bool,
) -> (Model, @rabbita.Cmd) {
  guard model.page.saved_documents() is Some(saved) else {
    return (model, @cmd.none)
  }
  let (replication, effects) = model.replication.settle_account(
    saved,
    account,
    retry_failed~,
  )
  let model = { ..model, replication, }
  (model, run_replication_effects(saved, effects, emit))
}

///|
fn resolve_changed_account(
  sync : @sync.State,
  account : @source_repository.AccountId,
  emit : @rabbita.Emit[Msg],
) -> (@sync.State, @rabbita.Cmd) {
  guard sync.session() is @sync.Session::Current(current, _) &&
    current == account else {
    return (sync, @cmd.none)
  }
  let result = Some(sync.begin_lookup()) catch { _ => None }
  match result {
    None => (sync, @cmd.none)
    Some((sync, lookup_id)) =>
      (
        sync,
        @account_http.resolve(
          emit.map(value => Sync(AccountResolved(lookup_id, value))),
        ),
      )
  }
}

///|
fn initial_state(
  emit : @rabbita.Emit[Msg],
  compact : Bool,
  first_document : CreationIntent,
  screen : Screen,
) -> (Model, @rabbita.Cmd) {
  let (page, page_command) = initial_page(emit, compact, first_document)
  (
    {
      page,
      screen,
      // In front exactly while the index is the screen in front.
      index: if screen is Browsing(_) {
        empty_index()
      } else {
        empty_index().covered()
      },
      replication: @replication.State(),
      sign_in: @sign_in.SignIn(),
      focus_mode: false,
      imports_pending: 0,
      navigation_epoch: 0,
    },
    @cmd.batch([
      page_command,
      @cmd.perform(failed => emit(AuthenticationReturned(failed)), () => {
        consume_authentication_error()
      }),
    ]),
  )
}

///|
fn update_delete(
  model : Model,
  key : @documents.Key,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
) -> (Model, @rabbita.Cmd) {
  match model.page {
    Editing(editing) =>
      try {
        match editing.documents.delete(key) {
          Accepted(transition) => {
            let editing = install_document_transition(editing, transition)
            let (model, activation) = model.reconcile_active(
              editing, emit, editor, @cmd.none,
            )
            let (model, persistence) = apply_document_actions(
              model,
              transition.effects,
              emit,
            )
            (model, @cmd.batch([activation, persistence]))
          }
          AlreadyPending => (model, @cmd.none)
        }
      } catch {
        @documents.DeleteError::DocumentMissing(_) =>
          (
            { ..model, page: Editing(editing), },
            notify(
              emit, "The document is no longer available. Refresh the document list and try again.",
            ),
          )
        @documents.DeleteError::OwnershipTransferInProgress(_) =>
          (
            { ..model, page: Editing(editing), },
            notify(
              emit, "This document is being transferred and cannot be deleted yet.",
            ),
          )
        @documents.DeleteError::ReplicaMissing(_) =>
          (
            { ..model, page: Editing(editing), },
            notify(
              emit, "The synchronized document is unavailable. Retry after synchronization recovers.",
            ),
          )
      }
    _ => (model, @cmd.none)
  }
}

///|
fn begin_logout(
  model : Model,
  emit : @rabbita.Emit[Msg],
) -> (Model, @rabbita.Cmd) {
  let result = Some(model.sync().begin_logout()) catch { _ => None }
  guard result is Some((sync, attempt)) else { return (model, @cmd.none) }
  let model = model.with_sync(sync)
  (
    model,
    @account_http.sign_out(emit.map(result => LogoutCompleted(attempt, result))),
  )
}

///|
fn begin_account_lookup(
  model : Model,
  emit : @rabbita.Emit[Msg],
) -> (Model, @rabbita.Cmd) {
  let result = Some(model.sync().begin_lookup()) catch { _ => None }
  guard result is Some((sync, lookup_id)) else { return (model, @cmd.none) }
  (
    model.with_sync(sync),
    @account_http.resolve(
      emit.map(result => Sync(AccountResolved(lookup_id, result))),
    ),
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
    | RetryOpeningNewCreation
    | DeleteRequested(_)
    | DeleteConfirmed(_)
    | DeleteCancelled
    | DocumentSelected(_)
    | StartSync(_)
    | AcceptRemote(_)
    | IndexDeleteRequested(_)
    | LogoutRequested => true
    Notify(_)
    | NotificationFocusReturn
    | Opened(_)
    | CompositionEnded(_)
    | ModeSelected(_)
    | FocusModeToggled
    | ReadingAnchored(_, _)
    | MenuToggled
    | EscapePressed
    | ImportReadCompleted(_, _)
    | ExportRequested
    | PreviewEvent(_)
    | PaneEngaged(_)
    | ViewportChanged(_)
    | DocumentMaximumElapsed(_)
    | DocumentSaved(_, _)
    | DocumentSaveFailed(_, _)
    | DocumentDeleted(_, _)
    | DocumentDeleteFailed(_, _)
    | ApplyPendingEdit(_, _)
    | VisibilityChanged(_)
    | PageRestored
    | RetryAccount
    | RetrySync(_)
    | RetrySelection(_)
    | SignIn(_)
    | LogoutCompleted(_, _)
    | AuthenticationReturned(_)
    | IndexMsg(_)
    | UrlRequested(_)
    | UrlChanged(_)
    | NotesRequested
    | Sync(_) => false
  }
}

///|
fn Model::navigated(self : Self) -> Self {
  { ..self, navigation_epoch: self.navigation_epoch + 1, }
}

///|
fn create_document(
  model : Model,
  intent : CreationIntent,
  fresh : (@source_repository.SavedDocuments) -> @source_repository.CreateResult,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
) -> (Model, @rabbita.Cmd) {
  let opening = match model.page {
    OpeningNew(context, _) => context
    Editing(editing) if editing.can_activate() =>
      OpeningNewContext::{
        documents: editing.documents,
        compact: editing.compact,
        mode: editing.mode,
        next_activation_generation: editing.activation.generation + 1,
      }
    _ => return (model, @cmd.none)
  }
  guard fresh(opening.documents.snapshot()) is Created(id, time) else {
    return (model, notify(emit, "A new document could not be created."))
  }
  let text = match intent {
    NewDocument => ""
    Example(text) => text
  }
  let created = create_with_text(opening.documents, id, text, time) catch {
    IdentityInUse =>
      return (
        model,
        notify(
          emit, "The new document identity is already in use. Retry to create a fresh identity.",
        ),
      )
    EditRejected(error) =>
      return (model, notify(emit, document_edit_notice(error)))
  }
  let activation = {
    key: @documents.Key::source(id),
    generation: opening.next_activation_generation,
  }
  let (preview, surface) = activate_surface(
    activation,
    text,
    opening.mode,
    emit,
    editor,
  )
  let page = Editing({
    activation,
    documents: match model.page {
      Editing(before) => created.model.discard_untouched(before.activation.key)
      _ => created.model
    },
    preview,
    mode: opening.mode,
    compact: opening.compact,
    deletion: NoDeletion,
    menu_open: false,
    reading_anchor: None,
  })
  let (next, save) = apply_document_actions(
    model.with_page(page),
    created.effects,
    emit,
  )
  let command = @cmd.batch([
    surface,
    save,
    if intent is Example(_) {
      caret_at_start_after_render()
    } else {
      @cmd.none
    },
  ])
  if model.page is Editing(_) {
    (next.navigated().cancel_selection(), command)
  } else {
    (next, command)
  }
}

///|
/// Keep the original range: equal resulting strings do not imply equal edits.
priv enum InputDecision {
  Ignore
  Restore(String, String?)
  Accepted(@documents.Transition, String, @text_change.TextChange)
}

///|
fn EditingDocument::accept_input(
  self : Self,
  generation : Int32,
  change : @text_change.TextChange,
  changed_at : @source_repository.ChangeTime,
) -> InputDecision {
  guard generation == self.activation.generation else { return Ignore }
  let key = self.activation.key
  let before = self.documents.text(key).unwrap_or("")
  guard !self.deletion_blocks_document_changes() &&
    change.apply(before) is Some(text) else {
    return Restore(before, None)
  }
  let edit = self.documents.edit(key, text, changed_at) catch {
    error => return Restore(before, Some(document_edit_notice(error)))
  }
  match edit {
    SameText => Ignore
    Changed(transition) => Accepted(transition, text, change)
  }
}

///|
fn reduce(
  model : Model,
  msg : Msg,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
  fresh : (@source_repository.SavedDocuments) -> @source_repository.CreateResult,
) -> (Model, @rabbita.Cmd) {
  let model = interrupt_sign_in(model, msg)
  let msg = match msg {
    InputChanged(generation, input, time) =>
      match editor.admit(input) {
        None => return (model, @cmd.none)
        Some(change) => TextChanged(generation, change, time)
      }
    _ => msg
  }
  match msg {
    TextChanged(generation, change, time) if model.page is Editing(editing) =>
      match editing.accept_input(generation, change, time) {
        Ignore => (model, @cmd.none)
        Restore(text, reason) =>
          (
            model,
            @cmd.batch([
              editor.restore(text),
              reason.map_or(@cmd.none, message => notify(emit, message)),
            ]),
          )
        Accepted(transition, text, accepted) => {
          let (preview, render) = editor.accepted(
            editing.preview,
            generation,
            text,
            accepted,
            emit.map(event => PreviewEvent(event)),
          )
          let page = Editing({
            ..editing,
            documents: transition.model,
            preview,
          })
          let (model, save) = apply_document_actions(
            model.with_page(page),
            transition.effects,
            emit,
          )
          (model, @cmd.batch([render, save]))
        }
      }
    CompositionStarted(generation) if model.page is Editing(editing) &&
      generation == editing.activation.generation &&
      !editing.deletion_blocks_document_changes() =>
      update_documents(
        model.navigated(),
        CompositionStarted(editing.activation.key),
        emit,
        editor,
      )
    CreateRequested if model.page is Editing(_) =>
      create_document(model, NewDocument, fresh, emit, editor)
    ExampleSelected(owner, text) if model.page is Editing(editing) &&
      editing.activation == owner =>
      create_document(model, Example(text), fresh, emit, editor)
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
      guard result is Ok(bytes) &&
        decode_import(bytes) is Some(text) &&
        model.page.documents_state() is Some(documents) &&
        fresh(documents.snapshot()) is Created(id, time) &&
        documents.document(@documents.Key::source(id)) is None else {
        return (model, notify(emit, "The Markdown file could not be imported."))
      }
      let (model, save) = update_documents(
        model,
        Imported(id, text, time),
        emit,
        editor,
      )
      guard epoch == model.navigation_epoch &&
        model.page is Editing(editing) &&
        editing.deletion is NoDeletion &&
        editing.can_activate() &&
        editing.documents.selectable_document(@documents.Key::source(id))
        is Some(target) else {
        return (model, save)
      }
      let (editing, surface) = editing.activate(target, emit, editor)
      (model.with_page(Editing(editing)), @cmd.batch([save, surface]))
    }
    ModeSelected(kind) => model.change_editor_mode(kind, emit, editor)
    FocusModeToggled | EscapePressed if msg is FocusModeToggled ||
      model.focus_mode => {
      guard model.page is Editing(editing) &&
        editing.can_activate() &&
        editing.deletion is NoDeletion &&
        !model.sign_in.blocks_editing() else {
        return (model, @cmd.none)
      }
      let model = {
        ..model,
        focus_mode: !model.focus_mode,
        page: Editing({ ..editing, menu_open: false, }),
      }
      // Toggling never focuses the textarea, so it cannot summon a keyboard.
      (model, retain_editor_focus_after_render())
    }
    AuthenticationReturned(_) | PageRestored | SignIn(_) =>
      update_sign_in(model, msg, emit)
    LogoutRequested => begin_logout(model, emit)
    LogoutCompleted(attempt, result) => {
      let confirmed = match result {
        @account_http.LogoutResult::SignedOut => true
        Unconfirmed => false
      }
      let transition = Some(model.sync().logged_out(attempt, confirmed)) catch {
        _ => None
      }
      guard transition is Some((sync, selection)) else {
        return (model, @cmd.none)
      }
      let page = match selection {
        Some(@sync.AccountSelection::NoAccountSelected) =>
          model.page.hide_accounts()
        _ => model.page
      }
      (
        model.with_sync(sync).with_page(page),
        if confirmed {
          @cmd.none
        } else {
          notify(emit, "Couldn’t confirm sign-out. Retry sign-out.")
        },
      )
    }
    ApplyPendingEdit(document_id, revision) =>
      update_documents(
        model,
        @documents.Msg::ApplyPendingEdit(document_id, revision),
        emit,
        editor,
      )
    DocumentMaximumElapsed(id) =>
      update_documents(model, @documents.Msg::MaximumElapsed(id), emit, editor)
    DocumentSaved(operation, document) =>
      update_documents(
        model,
        @documents.Msg::Saved(operation, document),
        emit,
        editor,
      )
    DocumentSaveFailed(operation, failure) =>
      update_documents(
        model,
        @documents.Msg::SaveFailed(operation, failure),
        emit,
        editor,
      )
    DocumentDeleted(operation, document_id) =>
      update_documents(
        model,
        @documents.Msg::Deleted(operation, document_id),
        emit,
        editor,
      )
    DocumentDeleteFailed(operation, failure) =>
      update_documents(
        model,
        @documents.Msg::DeleteFailed(operation, failure),
        emit,
        editor,
      )
    CompositionEnded(generation) =>
      match model.page {
        Editing(editing) if generation == editing.activation.generation =>
          update_documents(
            model,
            @documents.Msg::CompositionEnded(editing.activation.key),
            emit,
            editor,
          )
        _ => (model, @cmd.none)
      }
    DeleteConfirmed(document_id) =>
      match model.page {
        Editing(editing) if editing.deletion == DeleteConfirmation(document_id) =>
          update_delete(
            { ..model, page: Editing({ ..editing, deletion: NoDeletion, }), },
            document_id,
            emit,
            editor,
          )
        _ => (model, @cmd.none)
      }
    VisibilityChanged(true) =>
      match model.page {
        Editing(_) =>
          update_documents(
            model,
            @documents.Msg::VisibilityFlushAll,
            emit,
            editor,
          )
        _ => (model, @cmd.none)
      }
    RetryAccount => begin_account_lookup(model, emit)
    StartSync(action) => {
      guard model.sync().session() is @sync.Session::Current(current, _) &&
        current == action.account() &&
        model.page is Editing(editing) else {
        return (model, @cmd.none)
      }
      let (documents, effects) = editing.documents.start_sync(action) catch {
        _ => return (model, @cmd.none)
      }
      let editing = { ..editing, documents, }
      apply_document_actions(
        { ..model, page: Editing(editing), },
        effects,
        emit,
      )
    }
    AcceptRemote(action) => {
      guard model.page is Editing(editing) &&
        editing.activation.key is @documents.Key::Replica(account, document_id) &&
        model.sync().session() is @sync.Session::Current(current, _) &&
        current == account &&
        model.replication.status(account, document_id)
        is @replica_persistence.Status::Current &&
        editing.documents.snapshot().replica(account, document_id)
        is Some(replica) else {
        return (model, @cmd.none)
      }
      let known_remote = model.sync().remote_head(document_id)
      let accepted = Some(
        editing.documents.accept_remote(replica, known_remote, action),
      ) catch {
        _ => None
      }
      guard accepted is Some(accepted) else { return (model, @cmd.none) }
      match accepted {
        @documents.RemoteAcceptance::Opened(documents, target, write) => {
          let (editing, activate) = { ..editing, documents, }.activate(
            target, emit, editor,
          )
          let (model, persist) = submit_replica(
            { ..model, page: Editing(editing), },
            write,
            emit,
          )
          (model, @cmd.batch([activate, persist]))
        }
        Removed(documents, write) => {
          let (model, activate) = model.reconcile_active(
            { ..editing, documents, },
            emit,
            editor,
            @cmd.none,
          )
          let (model, persist) = submit_replica(model, write, emit)
          (model, @cmd.batch([activate, persist]))
        }
      }
    }
    RetrySync(action) => {
      guard model.page.saved_documents() is Some(saved) else {
        return (model, @cmd.none)
      }
      let result = Some(model.replication.retry_sync(saved, action)) catch {
        _ => None
      }
      guard result is Some((replication, effect)) else {
        return (model, @cmd.none)
      }
      let model = { ..model, replication, }
      (model, run_replication_effect(saved, effect, emit))
    }
    RetrySelection(action) => {
      guard model.page.saved_documents() is Some(saved) else {
        return (model, @cmd.none)
      }
      let result = Some(model.replication.retry_selection(saved, action)) catch {
        _ => None
      }
      guard result is Some((replication, effect)) else {
        return (model, @cmd.none)
      }
      ({ ..model, replication, }, run_replication_effect(saved, effect, emit))
    }
    Sync(AccountResolved(lookup_id, result)) => {
      let (sync, selection) = model.sync().resolved(lookup_id, result)
      let (page, sync, command) = match selection {
        Some(@sync.AccountSelection::AccountSelected(account)) => {
          let page = model.page.project_account(account)
          let model = model.with_sync(sync)
          let model = { ..model, page, }
          let (model, schedule) = settle_account(
            model,
            account,
            emit,
            retry_failed=true,
          )
          let (sync, discovery) = discover(model.sync(), account, emit)
          return (model.with_sync(sync), @cmd.batch([schedule, discovery]))
        }
        Some(@sync.AccountSelection::NoAccountSelected) =>
          (model.page.hide_accounts(), sync, @cmd.none)
        None => (model.page, sync, @cmd.none)
      }
      (model.with_sync(sync).with_page(page), command)
    }
    Sync(DiscoveryCompleted(account, id, result)) => {
      let entries = match result {
        @document_http.DiscoveryResult::Discovered(entries) => Some(entries)
        AccountChanged | Unavailable => None
      }
      let (sync, accepted) = model.sync().discovered(account, id, entries)
      guard accepted else { return (model, @cmd.none) }
      match result {
        @document_http.DiscoveryResult::Discovered(_) =>
          settle_account(
            model.with_sync(sync),
            account,
            emit,
            retry_failed=false,
          )
        AccountChanged => {
          let (sync, command) = resolve_changed_account(sync, account, emit)
          (model.with_sync(sync), command)
        }
        Unavailable => (model.with_sync(sync), @cmd.none)
      }
    }
    Sync(ReplicaWriteCompleted(attempt, result)) => {
      guard model.page.documents_state() is Some(_) else {
        return (model, @cmd.none)
      }
      let (replication, completion) = model.replication.complete(
        attempt, result,
      ) catch {
        _ => return (model, @cmd.none)
      }
      let mounted = match model.page {
        Editing(editing) => Some(editing.activation.key)
        Loading(_, _) | OpeningNew(_, _) | Recovery(_, _) => None
      }
      let document_message = @documents.Msg::from_replica_completion(
        attempt.write(),
        completion,
        mounted,
      )
      let model = { ..model, replication, }
      let (model, page_command) = match document_message {
        Some(event) => update_documents(model, event, emit, editor)
        None => (model, @cmd.none)
      }
      let (model, continuation) = match completion {
        @replica_persistence.Completion::Current(write) => {
          let replica = write.replica()
          match model.page.saved_documents() {
            Some(saved) =>
              match saved.replica(replica.account(), replica.document_id()) {
                Some(durable) => settle_replica(model, durable, emit)
                None => (model, @cmd.none)
              }
            None => (model, @cmd.none)
          }
        }
        Superseded(_, next) =>
          match model.page.saved_documents() {
            Some(saved) => (model, persist_replica(saved, next, emit))
            None => (model, @cmd.none)
          }
        Retryable(_, _, _) | Failed(_, _) => (model, @cmd.none)
      }
      (model, @cmd.batch([page_command, continuation]))
    }
    Sync(OperationPrepared(attempt, result)) =>
      match result {
        None => {
          let sync = model.sync().planning_failed(attempt) catch {
              _ => return (model, @cmd.none)
            }
          (model.with_sync(sync), @cmd.none)
        }
        Some(operation_id) => {
          guard model.page.saved_documents() is Some(saved) &&
            saved.replica(attempt.account(), attempt.document_id())
            is Some(durable) &&
            model.replication.status(attempt.account(), attempt.document_id())
            is @replica_persistence.Status::Current else {
            let sync = model.sync().planning_failed(attempt) catch {
                _ => return (model, @cmd.none)
              }
            return (model.with_sync(sync), @cmd.none)
          }
          let (sync, write) = model
            .sync()
            .prepared(attempt, durable, operation_id) catch {
              _ => return (model, @cmd.none)
            }
          submit_replica(model.with_sync(sync), write, emit)
        }
      }
    Sync(DeliveryCompleted(attempt, result)) => {
      let account = attempt.account()
      guard model.page.saved_documents() is Some(saved) else {
        return (model, @cmd.none)
      }
      let transition = model.replication.finish_delivery(saved, attempt, result) catch {
        // A delayed response cannot complete a different durable operation.
        _ => return (model, @cmd.none)
      }
      let (model, command) = apply_replication(model, saved, transition, emit)
      if result is @replication.DeliveryResult::AccountChanged {
        let (sync, lookup) = resolve_changed_account(
          model.sync(),
          account,
          emit,
        )
        (model.with_sync(sync), lookup)
      } else {
        (model, command)
      }
    }
    Sync(OpenCompleted(attempt, result)) => {
      let account = attempt.account()
      match result {
        @document_http.RemoteResult::Found(remote) => {
          guard model.page.saved_documents() is Some(saved) else {
            return (model, @cmd.none)
          }
          let transition = model.replication.opened(saved, attempt, remote) catch {
            _ => return (model, @cmd.none)
          }
          apply_replication(model, saved, transition, emit)
        }
        AccountChanged | Unavailable => {
          let sync = model.sync().open_failed(attempt) catch {
              _ => return (model, @cmd.none)
            }
          if result is AccountChanged {
            let (sync, lookup) = resolve_changed_account(sync, account, emit)
            (model.with_sync(sync), lookup)
          } else {
            (model.with_sync(sync), @cmd.none)
          }
        }
      }
    }
    Sync(RemoteCompleted(attempt, result)) => {
      let account = attempt.account()
      let document_id = attempt.document_id()
      guard model.page.saved_documents() is Some(saved) &&
        saved.replica(account, document_id) is Some(durable) else {
        return (model, @cmd.none)
      }
      match result {
        @document_http.RemoteResult::Found(remote) => {
          let transition = model.replication.receive_remote(
            durable, attempt, remote,
          ) catch {
            _ => return (model, @cmd.none)
          }
          apply_replication(model, saved, transition, emit)
        }
        AccountChanged | Unavailable => {
          let base = model.replication.head(durable)
          let sync = model.sync().remote_failed(base, attempt) catch {
              _ => return (model, @cmd.none)
            }
          if result is AccountChanged {
            let (sync, command) = resolve_changed_account(sync, account, emit)
            (model.with_sync(sync), command)
          } else {
            (model.with_sync(sync), @cmd.none)
          }
        }
      }
    }
    Sync(RecoveryCreated(attempt, result)) => {
      guard result is @source_repository.CreateResult::Created(recovery_id, _) &&
        model.page.saved_documents() is Some(saved) &&
        saved.replica(attempt.account(), attempt.document_id()) is Some(durable) else {
        let sync = model.sync().recovery_failed(attempt) catch {
            _ => return (model, @cmd.none)
          }
        return (model.with_sync(sync), @cmd.none)
      }
      let (sync, fork) = model
        .sync()
        .recover(model.replication.head(durable), attempt, recovery_id) catch {
          _ => return (model, @cmd.none)
        }
      // Consume the ID request even if deletion still owns the working copy.
      let model = model.with_sync(sync)
      guard model.page.begin_fork(fork) is Some(page) else {
        return (model, @cmd.none)
      }
      submit_replica({ ..model, page, }, fork, emit)
    }
    DocumentSelected(key) =>
      select_document(model.navigated().cancel_selection(), key, emit, editor)
    message => {
      let (page, command) = update_page(model.page, message, emit, editor)
      let model = model.with_page(page)
      if message is (Opened(_) | VisibilityChanged(false)) {
        let (model, account_command) = begin_account_lookup(model, emit)
        (model, @cmd.batch([command, account_command]))
      } else {
        (model, command)
      }
    }
  }
}

///|
fn select_document(
  model : Model,
  key : @documents.Key,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
) -> (Model, @rabbita.Cmd) {
  guard model.page is Editing(editing) && editing.can_activate() else {
    return (model.cancel_selection(), @cmd.none)
  }
  if key is Replica(account, id) &&
    editing.documents.text(key) is None &&
    model.sync().session() is Current(current, _) &&
    current == account &&
    model.sync().remote_entry(id) is Some(Present(_, _, _, _)) {
    let saved = editing.documents.snapshot()
    return apply_replication(
      model,
      saved,
      model.replication.select(saved, id),
      emit,
    )
  }
  guard key != editing.activation.key &&
    editing.documents.selectable_document(key) is Some(target) else {
    return (model.cancel_selection(), @cmd.none)
  }
  let (editing, command) = editing.activate(target, emit, editor)
  (model.with_page(Editing(editing)), command)
}

///|
/// An anchor names an offset in the text it was taken from.
fn release_anchor_on_text_change(previous : Model, model : Model) -> Model {
  guard model.page is Editing(editing) &&
    editing.reading_anchor is Some(_) &&
    previous.page is Editing(before) &&
    before.activation == editing.activation else {
    return model
  }
  let text_before = before.documents.text(before.activation.key)
  let text_after = editing.documents.text(editing.activation.key)
  match (text_before, text_after) {
    (Some(before), Some(after)) if physical_equal(before, after) ||
      before == after => model
    _ => model.with_page(Editing({ ..editing, reading_anchor: None, }))
  }
}

///|
fn update(
  model : Model,
  msg : Msg,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
  fresh~ : (@source_repository.SavedDocuments) -> @source_repository.CreateResult = @source_repository.create,
) -> (Model, @rabbita.Cmd) {
  update_after_browse(model, msg, browse(model, msg), emit, editor, fresh)
}

///|
/// The rest of an update once `browse` has said what the screen does with
/// `msg`. A forwarded message goes on to `reduce` without passing `browse`
/// again, as does the choice `settle_screen` forwards for a startup URL;
/// passing `browse` would take it for a new choice made on the index.
fn update_after_browse(
  previous : Model,
  msg : Msg,
  browsed : Browse,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
  fresh : (@source_repository.SavedDocuments) -> @source_repository.CreateResult,
) -> (Model, @rabbita.Cmd) {
  let (model, command) = match browsed {
    Handled(model, command) => (model, command)
    Forward(model, msg) => reduce(model, msg, emit, editor, fresh)
  }
  let (model, command) = match model.page {
    OpeningNew(_, intent) if !(previous.page is OpeningNew(_, _)) ||
      msg is RetryOpeningNewCreation => {
      let (next, open) = create_document(model, intent, fresh, emit, editor)
      (next, @cmd.batch([command, open]))
    }
    _ => (model, command)
  }
  let model = release_anchor_on_text_change(previous, model)
  let (model, command) = activate_open(model, command, emit, editor)
  let (model, sign_in_command) = update_sign_in(
    model,
    SignIn(@sign_in.Refresh),
    emit,
  )
  let deletion_notification = match
    deletion_error(previous.page, model.page, msg) {
    Some(message) => notify(emit, message)
    None => @cmd.none
  }
  let (model, screen_command) = match settle_screen(model) {
    Handled(model, command) => (model, command)
    Forward(model, msg) =>
      update_after_browse(model, msg, Forward(model, msg), emit, editor, fresh)
  }
  (
    model,
    @cmd.batch([command, sign_in_command, deletion_notification, screen_command]),
  )
}

///|
fn update_documents(
  model : Model,
  event : @documents.Msg,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
) -> (Model, @rabbita.Cmd) {
  match model.page {
    Editing(editing) => {
      let active = editing.activation
      let (updated, outcome) = document_update(editing, event)
      let actions = match outcome {
        DocumentUpdate::Updated(transition) => transition.effects
        DocumentUpdate::Unchanged
        | DocumentUpdate::Obsolete
        | DocumentUpdate::Fault(_) => []
      }
      let updated = match event {
        @documents.Msg::Promoted(write) if active.key
          is @documents.Key::Source(id) &&
          id == write.replica().document_id() => {
          let replica = write.replica()
          let key = @documents.Key::replica(
            replica.account(),
            replica.document_id(),
          )
          if updated.documents.text(active.key) is None &&
            updated.documents.text(key) is Some(_) {
            { ..updated, activation: { ..active, key, }, }
          } else {
            updated
          }
        }
        _ => updated
      }
      let notification = match outcome {
        DocumentUpdate::Fault(message) => notify(emit, message)
        _ => @cmd.none
      }
      let (model, command) = model.reconcile_active(
        updated, emit, editor, notification,
      )
      let (model, save) = apply_document_actions(model, actions, emit)
      (model, @cmd.batch([command, save]))
    }
    OpeningNew(opening, creation) =>
      try {
        match opening.documents.update(event) {
          Applied(transition) =>
            apply_document_actions(
              model.with_page(
                OpeningNew(
                  { ..opening, documents: transition.model, },
                  creation,
                ),
              ),
              transition.effects,
              emit,
            )
          Unchanged | Superseded => (model, @cmd.none)
        }
      } catch {
        error => (model, notify(emit, document_update_notice(error)))
      }
    Loading(_, _) | Recovery(_, _) => (model, @cmd.none)
  }
}

///|
fn Model::reconcile_active(
  self : Self,
  editing : EditingDocument,
  emit : @rabbita.Emit[Msg],
  editor : @editor.MarkdownEditor,
  prior : @rabbita.Cmd,
) -> (Self, @rabbita.Cmd) {
  let active_id = editing.activation.key
  if editing.documents.text(active_id) is Some(_) {
    (self.with_page(Editing(editing)), prior)
  } else {
    // Deletion interrupts imports even if creating the replacement fails.
    let model = self.navigated()
    match editing.documents.next_document(active_id) {
      Some(target) => {
        let (editing, command) = editing.activate(target, emit, editor)
        (model.with_page(Editing(editing)), @cmd.batch([prior, command]))
      }
      None => {
        let opening : OpeningNewContext = {
          documents: editing.documents,
          mode: editing.mode,
          compact: editing.compact,
          next_activation_generation: editing.activation.generation + 1,
        }
        (model.with_page(OpeningNew(opening, NewDocument)), prior)
      }
    }
  }
}
