///|
fn view(
  model : Val[Model],
  emit : Emit[Msg],
  editor : MarkdownEditor,
) -> Val[Html] {
  let page = model.map(m => m.page)
  let compact = model.map(m => m.compact)
  let focus_mode = model.map(m => m.focus_mode)
  let profile = model
    .map(m => m.active_doc().map(doc => doc.text))
    .map(source => source.map(text_profile))
  let japanese = profile.map(p => p is Some({ japanese: true, .. }))
  let editor_input : Val[EditorInput?] = model.map2(japanese, (m, japanese) => {
    match m.page {
      Editing(editing) =>
        Some({
          generation: editing.generation,
          show_new_document_hint: document_durability(m) is Some(NotStarted),
          disabled: m.sign_in.blocks_editing(),
          read_only: editing.deletion_blocks_document_changes(m.workspace),
          mode: editing.mode.kind(),
          preview: editing.preview,
          japanese,
        })
      Loading(_, _) | OpeningNew(_, _) | Recovery(_) => None
    }
  })
  let editor_panes = build_editor_view(editor_input, compact, editor, emit)
  let durability = model.map(document_durability)
  let sync_input = model.map(sync_status_input)
  let sync_status = sync_input.view(input => render_sync_status(input, emit))
  let sync_attention = sync_input.map(input => {
    render_sync_attention(input, emit)
  })
  let recent_seeds = model.map(m => {
    match m.page {
      Editing(editing) => recent_document_seeds(m, editing)
      Loading(_, _) | OpeningNew(_, _) | Recovery(_) => @vector.Vector([])
    }
  })
  let delete_confirmation = page.map(p => {
    match p {
      Editing(editing) => editing.delete_target
      Loading(_, _) | OpeningNew(_, _) | Recovery(_) => None
    }
  })
  let sidebar_state = @sidebar.SidebarProviderState::SidebarProviderState(true)
  let recent_documents_view = @recent_documents.build(
    input=recent_seeds,
    visible=sidebar_state.visible(),
    can_create=model.map(m => {
      match m.page {
        Editing(editing) =>
          editing.can_activate(m.workspace) && !m.sign_in.blocks_editing()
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
  let account_controls = model
    .map(account_controls_input)
    .view(input => account_controls(input, emit))
  let tools = model
    .map(document_tools_input)
    .view(input => {
      match input {
        None => @html.nothing
        Some(input) => sidebar_tools(input, sidebar_state.collapse(), emit)
      }
    })
  let toolbar = model
    .map(toolbar_input)
    .view4(account_controls, sync_status, focus_mode, (
      input,
      account,
      sync_status,
      focus_mode,
    ) => {
      match input {
        None => @html.nothing
        Some(input) =>
          document_toolbar(input, account, sync_status, focus_mode, emit)
      }
    })
  let mode = page.map(p => {
    match p {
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
  let characters = profile.map(p => p.map(p => p.characters))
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
          mode, durability, attention, focus_mode, characters, emit,
        )
      None => @html.nothing
    }
  })
  let phase = page.map(p => {
    match p {
      Loading(_, _) => LoadingScreen
      OpeningNew(_, _) => OpeningNewScreen
      Recovery(failure) => RecoveryScreen(failure)
      Editing(_) => EditingScreen
    }
  })
  let creation_action = @html.button(
    class="mt-4 inline-flex h-8 cursor-pointer items-center justify-center rounded-sm border border-lm-rule bg-lm-paper px-3 text-sm font-medium text-lm-ink hover:bg-lm-accent-soft",
    on_click=emit(RetryOpeningNewCreation),
    "Retry creating",
  )
  let focus_disabled = model.map(m => {
    match m.page {
      Editing(editing) =>
        !editing.can_activate(m.workspace) ||
        editing.delete_target is Some(_) ||
        m.sign_in.blocks_editing()
      _ => true
    }
  })
  let focus_controls = focus_mode.map2(focus_disabled, (focused, disabled) => {
    (focused, focus_mode_toggle(focused, disabled, emit(FocusModeToggled)))
  })
  let browsing = model.map(m => m.screen is Browsing(_) && m.page is Editing(_))
  let has_index = model.map(m => !(m.screen is Embedded))
  let index = has_index.switch_by(
    has_index => {
      if has_index {
        @document_index.view(
          model.map(m => m.index),
          on_delete=emit.map(id => IndexDeleteRequested(id)),
          emit.map(msg => IndexMsg(msg)),
        )
      } else {
        Val::constant(@html.nothing)
      }
    },
    by=has_index => if has_index { "index" } else { "none" },
  )
  let cli_tokens = @cli_token_panel.view(
    model.map(m => m.cli_tokens),
    emit.map(event => CliTokens(event)),
  )
  let dialogs = recent_documents_view
    .dialog()
    .map2(cli_tokens, (delete, cli_tokens) => {
      @html.fragment([delete, cli_tokens])
    })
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
    dialogs,
    (phase, compact, navigation, tools, controls, editor, dialogs) => {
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
        dialogs,
        creation_action,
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
    generation: editing.generation,
    disabled: model.sign_in.blocks_editing(),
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
