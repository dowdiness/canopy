///|
#derive(Eq)
priv struct EditorInput {
  activation : Activation
  show_new_document_hint : Bool
  disabled : Bool
  read_only : Bool
  mode : @editor.Mode
  preview : @editor.EditorState
  japanese : Bool
}

///|
fn build_editor_view(
  input : Val[EditorInput?],
  compact : Val[Bool],
  editor : MarkdownEditor,
  emit : Emit[Msg],
) -> Val[Html] {
  fn editor_panels(orientation : @rui.SeparatorOrientation) -> Val[Html] {
    @rui.resizable_panel_group_with_input(
      id="loomark-editor-panels",
      input~,
      default_size=50,
      min=25,
      max=75,
      orientation~,
      aria_label="Resize editor and preview",
      class="min-h-0 min-w-0 w-full flex-1",
      (scope, input) => {
        match input {
          Some(input) => {
            let split = input.mode == Split
            let text_visible = input.mode != Preview
            let preview_visible = input.mode != Text
            [
              @rui.resizable_panel(
                scope~,
                side=@rui.FirstPanel,
                class="flex min-h-0 min-w-0 overflow-hidden bg-lm-paper",
                attrs=Attrs::build()
                  .id("loomark-text-pane")
                  .on_wheel(_ => emit(PaneEngaged(TextPane)))
                  .on_pointerdown(_ => emit(PaneEngaged(TextPane)))
                  .on_keydown(_ => emit(PaneEngaged(TextPane))),
                style=if split {
                  ["display:block;overflow:hidden"]
                } else if text_visible {
                  ["display:block;flex:1 1 100%;overflow:hidden"]
                } else {
                  // Unseen and taking no room, rather than `display: none`. It
                  // collapses only across the panels, so the text keeps its
                  // wrapping and scroll position; and its display, position,
                  // and overflow stay the same in every mode, since Firefox
                  // drops the text's native Undo history when any of them
                  // changes.
                  match orientation {
                    @rui.Horizontal =>
                      [
                        "display:block;flex:0 0 100%;margin-inline-end:-100%;visibility:hidden;overflow:hidden",
                      ]
                    @rui.Vertical =>
                      [
                        "display:block;flex:0 0 0;visibility:hidden;overflow:hidden",
                      ]
                  }
                },
                text_area_view(
                  emit,
                  editor,
                  input.activation,
                  japanese=input.japanese,
                  show_new_document_hint=input.show_new_document_hint,
                  disabled=input.disabled,
                  read_only=input.read_only,
                ),
              ),
              @rui.resizable_handle(
                scope~,
                with_handle=true,
                aria_label="Resize editor and preview",
                class="loomark-divider",
                attrs=Attrs::build().hidden(!split),
                style=if split { [] } else { ["display:none"] },
              ),
              @rui.resizable_panel(
                scope~,
                side=@rui.SecondPanel,
                class="flex min-h-0 min-w-0 overflow-hidden bg-lm-paper",
                attrs=content_language(input.japanese)
                  .hidden(!preview_visible)
                  .on_wheel(_ => emit(PaneEngaged(PreviewPane)))
                  .on_pointerdown(_ => emit(PaneEngaged(PreviewPane)))
                  .on_keydown(_ => emit(PaneEngaged(PreviewPane))),
                style=if split {
                  ["overflow:hidden"]
                } else if preview_visible {
                  ["display:block;flex:1 1 100%;overflow:hidden"]
                } else {
                  ["display:none;overflow:hidden"]
                },
                editor.preview_view(input.preview, id="loomark-preview-scroll"),
              ),
            ]
          }
          None => []
        }
      },
    )
  }

  compact.switch_by(
    compact => {
      editor_panels(if compact { @rui.Vertical } else { @rui.Horizontal })
    },
    by=compact => if compact { "compact" } else { "wide" },
  )
}

///|
fn mode_name(mode : @editor.Mode) -> String {
  match mode {
    Text => "Text"
    Preview => "Preview"
    Split => "Split"
  }
}

///|
fn mode_dom_id(mode : @editor.Mode) -> String {
  "loomark-mode-\{mode_name(mode).to_lower()}"
}

///|
fn mode_tab(
  mode : @editor.Mode,
  selected_mode : @editor.Mode,
  emit : Emit[Msg],
) -> Html {
  let name = mode_name(mode)
  let icon_class = "pointer-events-none block size-4"
  let icon = match mode {
    Text => @view.text_mode_icon(icon_class)
    Preview => @view.preview_mode_icon(icon_class)
    Split => @view.split_mode_icon(icon_class)
  }
  @rui.tabs_trigger(
    value=name.to_lower(),
    selected=mode == selected_mode,
    controls="loomark-editor-panel",
    id=mode_dom_id(mode),
    on_value_change=@cmd.Emit(_ => emit(ModeSelected(mode))),
    title=name,
    class="loomark-mode-button",
    attrs=Attrs::build().aria_label(name),
    style=[
      "width:2.25rem;height:2.25rem;min-height:2.25rem;flex:none;padding:0",
    ],
    icon,
  )
}

///|
fn mode_content(mode : @editor.Mode, content : Html) -> Html {
  @rui.tabs_content(
    value=mode_name(mode).to_lower(),
    selected=true,
    labelledby=mode_dom_id(mode),
    id="loomark-editor-panel",
    class="min-h-0 min-w-0 flex-1 flex-col overflow-hidden",
    style=["display:flex"],
    content,
  )
}

///|
fn text_area_view(
  emit : Emit[Msg],
  editor : MarkdownEditor,
  activation : Activation,
  show_new_document_hint~ : Bool,
  japanese~ : Bool,
  disabled? : Bool,
  read_only? : Bool,
) -> Html {
  @html.div(
    class="loomark-source-frame h-full min-h-0 w-full min-w-0",
    attrs=content_language(japanese)
      .spellcheck(false)
      .data_set(
        "new-document-hint",
        if show_new_document_hint {
          "true"
        } else {
          "false"
        },
      ),
    Map([
      (
        "activation-\{activation.generation}",
        editor.input_view(
          "Text",
          input => {
            emit(
              InputChanged(
                activation.generation,
                input,
                @sync_browser.now_change_time(),
              ),
            )
          },
          composing => {
            emit(
              if composing {
                CompositionStarted(activation.generation)
              } else {
                CompositionEnded(activation.generation)
              },
            )
          },
          disabled?,
          read_only?,
          rows=24,
          // Changing this attribute splits Chromium's native typing undo group.
          placeholder="Start writing…",
          autofocus=true,
          class="loomark-source m-0 block h-full min-h-0 w-full min-w-0 resize-none rounded-none border-0 bg-transparent font-lm-writing text-lm-ink caret-lm-accent outline-0 [tab-size:2]",
        ),
      ),
      (
        "writing-focus",
        @html.div(
          id=WRITING_FOCUS_LAYER_ID,
          class="loomark-writing-dimming",
          attrs=Attrs::build().aria_hidden("true").inert(true),
          ([] : Array[Html]),
        ),
      ),
    ]),
  )
}

///|
fn content_language(japanese : Bool) -> Attrs {
  let attrs = Attrs::build()
  if japanese {
    attrs.lang("ja")
  } else {
    attrs
  }
}
