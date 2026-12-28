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
    .map(m => m.active_doc().map(Doc::text))
    .map(source => source.map(text_profile))
  let japanese = profile.map(p => p is Some({ japanese: true, .. }))
  let editor_input : Val[EditorInput?] = model.map2(japanese, (m, japanese) => {
    match m.page {
      Editing(editing) =>
        Some({
          generation: editing.generation,
          show_new_document_hint: m.page is Editing({ target: Draft(_), .. }),
          disabled: m.sign_in.blocks_editing(),
          read_only: m.confirming is Some(_),
          mode: editing.mode.kind(),
          preview: editing.preview,
          japanese,
        })
      Loading(_, _) | StorageUnavailable => None
    }
  })
  let editor_panes = build_editor_view(editor_input, compact, editor, emit)
  let save_state = model.map(active_save_state)
  let sync_input = model.map(sync_status_input)
  let sync_status = sync_input.view(input => render_sync_status(input, emit))
  let sync_attention = sync_input.map(input => {
    render_sync_attention(input, emit)
  })
  let recent_seeds = model.map(m => {
    match m.page {
      Editing(editing) => recent_document_seeds(m, editing)
      Loading(_, _) | StorageUnavailable => @vector.Vector([])
    }
  })
  let delete_confirmation = model.map(m => m.confirming.map(asked => asked.id))
  let sidebar_state = @sidebar.SidebarProviderState::SidebarProviderState(true)
  let recent_documents_view = @recent_documents.build(
    input=recent_seeds,
    visible=sidebar_state.visible(),
    can_create=model.map(m => {
      m.can_change_document() && !m.sign_in.blocks_editing()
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
  let footer = mode.view5(save_state, sync_attention, characters, focus_mode, (
    mode,
    save_state,
    attention,
    characters,
    focus_mode,
  ) => {
    match mode {
      Some(mode) =>
        document_footer(
          mode, save_state, attention, focus_mode, characters, emit,
        )
      None => @html.nothing
    }
  })
  let phase = page.map(p => {
    match p {
      Loading(_, _) => LoadingScreen
      StorageUnavailable => StorageUnavailableScreen
      Editing(_) => EditingScreen
    }
  })
  let focus_disabled = model.map(m => {
    !m.can_change_document() || m.sign_in.blocks_editing()
  })
  let focus_controls = focus_mode.map2(focus_disabled, (focused, disabled) => {
    (focused, focus_mode_toggle(focused, disabled, emit(FocusModeToggled)))
  })
  let browsing = model.map(m => m.place is Index(_) && m.page is Editing(_))
  let has_index = model.map(m => !(m.place is Embedded(_)))
  let index = has_index.switch_by(
    has_index => {
      if has_index {
        @document_index.view(
          model.map(m => m.index),
          notice=model
            .map(m => m.unreadable.length())
            .view(count => unreadable_notice(count, emit)),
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
fn unreadable_notice(count : Int32, emit : Emit[Msg]) -> Html {
  let message = match count {
    0 => return @html.nothing
    1 => "1 item in this browser can’t be read. It stays as it is."
    _ =>
      "\{count} items in this browser can’t be read. They stay as they are."
  }
  @html.div(
    class="mb-4 flex flex-wrap items-baseline gap-x-3 text-[13px] text-lm-muted",
    [
      @html.span(message),
      @html.button(
        type_="button",
        class="cursor-pointer border-0 bg-transparent p-0 text-lm-ink underline underline-offset-2",
        on_click=emit(UnreadableSaved),
        "Save to a file",
      ),
    ],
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
    can_create: model.can_change_document() && !model.sign_in.blocks_editing(),
    menu_open: editing.menu_open,
    import_disabled: model.sign_in.blocks_editing(),
    has_notes: !(model.place is Embedded(_)),
  })
}
