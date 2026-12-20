///|
fn view(
  model : Val[Model],
  emit : Emit[Msg],
  editor : MarkdownEditor,
) -> Val[Html] {
  let page = model.map(model => model.page)
  let focus_mode = model.map(model => model.focus_mode)
  let profile = model
    .map(model => model.active_doc().map(doc => doc.text))
    .map(source => source.map(text_profile))
  let japanese = profile.map(profile => profile is Some({ japanese: true, .. }))
  let editor_input : Val[EditorInput?] = model.map2(japanese, (model, japanese) => {
    match model.page {
      Editing(editing) =>
        Some({
          activation: editing.activation,
          show_new_document_hint: document_durability(model) is Some(NotStarted),
          disabled: model.sign_in.blocks_editing(),
          read_only: editing.deletion_blocks_document_changes(model.workspace),
          mode: editing.mode.kind(),
          preview: editing.preview,
          japanese,
        })
      Loading(_, _) | Recovery(_, _) => None
    }
  })

  let compact = page.map(page => {
    match page {
      Loading(compact, _) => compact
      Editing(editing) => editing.compact
      Recovery(_, compact) => compact
    }
  })
  let on_editor : Emit[EditorUiEvent] = emit.map(event => {
    match event {
      InputChanged(generation, input) =>
        Msg::InputChanged(generation, input, ChangeTime::now())
      CompositionStarted(generation) => Msg::CompositionStarted(generation)
      CompositionEnded(generation) => Msg::CompositionEnded(generation)
      PaneEngaged(pane) => Msg::PaneEngaged(pane)
    }
  })
  let editor_panes = build_editor_view(editor_input, compact, editor, on_editor)
  let on_sync : Emit[SyncIntent] = emit.map(intent => {
    match intent {
      RetryAccount => Msg::RetryAccount
      StartSync(id) => Msg::StartSync(id)
      AcceptRemote(id) => Msg::AcceptRemote(id)
      RetrySync(id) => Msg::RetrySync(id)
      RetrySave(id) => Msg::RetrySave(id)
      RetryOpen(id) => Msg::RetryOpen(id)
    }
  })
  let on_account : Emit[AccountIntent] = emit.map(intent => {
    match intent {
      RetryAccount => Msg::RetryAccount
      SignIn(action) => Msg::SignIn(@sign_in.Invoke(action))
      LogoutRequested => Msg::LogoutRequested
    }
  })
  let on_document : Emit[DocumentIntent] = emit.map(intent => {
    match intent {
      CreateRequested => Msg::CreateRequested
      MenuToggled => Msg::MenuToggled
      ImportFilesSelected(files) => Msg::ImportFilesSelected(files)
      ExportRequested => Msg::ExportRequested
      ExampleSelected(activation, text) =>
        Msg::ExampleSelected(activation, text)
      NotesRequested(back) => Msg::NotesRequested(back)
    }
  })
  let on_mode = emit.map(mode => ModeSelected(mode))
  let durability = model.map(document_durability)
  let sync_input = model.map(sync_status_input)
  let sync_status = sync_input.view(input => render_sync_status(input, on_sync))
  let sync_attention = sync_input.map(input => {
    render_sync_attention(input, on_sync)
  })
  let recent_seeds = model.map(model => {
    match model.page {
      Editing(editing) => recent_document_seeds(model, editing)
      Loading(_, _) | Recovery(_, _) => @vector.Vector([])
    }
  })
  let delete_confirmation = page.map(page => {
    match page {
      Editing(editing) =>
        match editing.deletion {
          DeleteConfirmation(id) => Some(id)
          NoDeletion => None
        }
      Loading(_, _) | Recovery(_, _) => None
    }
  })
  let sidebar_state = @sidebar.SidebarProviderState::SidebarProviderState(true)
  let recent_documents_view = @recent_documents.build(
    input=recent_seeds,
    visible=sidebar_state.visible(),
    can_create=model.map(model => {
      match model.page {
        Editing(editing) =>
          editing.can_activate(model.workspace) &&
          !model.sign_in.blocks_editing()
        _ => false
      }
    }),
    compact~,
    delete_target=delete_confirmation,
    on_intent=@cmd.Emit(intent => {
      match intent {
        Create => emit(CreateRequested)
        Select(id) => emit(DocumentSelected(id))
        RequestDelete(id) => emit(DeleteRequested(id))
        CancelDelete => emit(DeleteCancelled)
        ConfirmDelete(id) => emit(DeleteConfirmed(id))
      }
    }),
    close_after_action=sidebar_state.collapse(),
  )
  let account_input = model.map(account_controls_input)
  let account_controls = account_input.view(input => {
    account_controls(input, on_account)
  })
  let tools_input = model.map(document_tools_input)
  let tools = tools_input.view(input => {
    match input {
      None => @html.nothing
      Some(input) => sidebar_tools(input, sidebar_state.collapse(), on_document)
    }
  })
  let toolbar_input = model.map(toolbar_input)
  let toolbar = toolbar_input.view4(account_controls, sync_status, focus_mode, (
    input,
    account,
    sync_status,
    focus_mode,
  ) => {
    match input {
      None => @html.nothing
      Some(input) =>
        document_toolbar(input, account, sync_status, focus_mode, on_document)
    }
  })
  let mode = page.map(page => {
    match page {
      Editing(editing) => Some(editing.mode.kind())
      _ => None
    }
  })
  let editor_view = mode.view2(editor_panes, (mode, panels) => {
    match mode {
      Some(mode) => mode_content(mode, panels)
      None => @html.nothing
    }
  })
  let characters = profile.map(profile => {
    profile.map(profile => profile.characters)
  })
  let footer = mode.view5(durability, sync_attention, characters, focus_mode, (
    mode,
    durability,
    attention,
    characters,
    focus_mode,
  ) => {
    match mode {
      Some(mode) =>
        document_footer(
          mode, durability, attention, focus_mode, characters, on_mode,
        )
      None => @html.nothing
    }
  })
  let phase = page.map(page => {
    match page {
      Loading(_, _) => LoadingScreen
      Recovery(failure, _) => RecoveryScreen(failure)
      Editing(_) => EditingScreen
    }
  })
  let focus_disabled = model.map(model => {
    match model.page {
      Editing(editing) =>
        !editing.can_activate(model.workspace) ||
        editing.deletion is DeleteConfirmation(_) ||
        model.sign_in.blocks_editing()
      _ => true
    }
  })
  let focus_controls = focus_mode.map2(focus_disabled, (focused, disabled) => {
    (focused, focus_mode_toggle(focused, disabled, emit(FocusModeToggled)))
  })
  let browsing = model.map(model => {
    model.screen is Browsing(_) && model.page is Editing(_)
  })
  let has_index = model.map(model => !(model.screen is Embedded))
  let index = has_index.switch_by(
    has_index => {
      if has_index {
        @document_index.view(
          model.map(model => model.index),
          on_delete=emit.map(id => IndexDeleteRequested(id)),
          emit.map(msg => IndexMsg(msg)),
        )
      } else {
        Val::constant(@html.nothing)
      }
    },
    by=has_index => if has_index { "index" } else { "none" },
  )
  let front = index.map2(browsing, (index, browsing) => (index, browsing))
  let controls = toolbar.map4(footer, focus_controls, front, (
    toolbar,
    footer,
    focus_controls,
    front,
  ) => (toolbar, footer, focus_controls, front))
  let layout_input = phase.map7(
    compact,
    recent_documents_view.navigation(),
    tools,
    controls,
    editor_view,
    recent_documents_view.dialog(),
    (phase, compact, navigation, tools, controls, editor, dialog) => {
      let (toolbar, footer, focus_controls, front) = controls
      let (focus_mode, focus_toggle) = focus_controls
      let (index, browsing) = front
      LayoutInput::{
        index,
        browsing,
        phase,
        focus_mode,
        focus_toggle,
        compact,
        navigation,
        tools,
        toolbar,
        editor,
        footer,
        dialog,
      }
    },
  )
  @sidebar.sidebar_provider_with_state(
    state=sidebar_state,
    input=layout_input,
    class="loomark-viewport [--rui-sidebar-width:clamp(11rem,24vw,17rem)] [--rui-sidebar-width-icon:2.75rem] max-[720px]:[--rui-sidebar-width:100vw]",
    screen_layout,
  )
}

///|
fn document_tools_input(model : Model) -> DocumentToolsInput? {
  guard model.page is Editing(editing) else { return None }
  Some({
    activation: editing.activation,
    examples_disabled: model.sign_in.blocks_editing(),
    import_disabled: model.sign_in.blocks_editing(),
  })
}

///|
fn toolbar_input(model : Model) -> ToolbarInput? {
  guard model.page is Editing(editing) else { return None }
  Some({
    can_create: editing.can_activate(model.workspace) &&
    !model.sign_in.blocks_editing(),
    menu_open: editing.menu_open,
    import_disabled: model.sign_in.blocks_editing(),
    has_notes: !(model.screen is Embedded),
  })
}
