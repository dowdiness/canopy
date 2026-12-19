///|
priv enum Attachment[C] {
  AwaitingRender
  Attached(C)
  Detached
}

///|
priv struct AfterRender[C] {
  mut state : Attachment[C]
  release : (C) -> Unit
}

///|
fn[C] AfterRender::AfterRender(
  scheduler : &@cmd.Scheduler,
  attach : (AfterRender[C]) -> C?,
  release~ : (C) -> Unit,
) -> AfterRender[C] {
  let connection = { state: AwaitingRender, release, }
  scheduler.add(
    @cmd.custom_cmd(kind=@cmd.after_render, _ => {
      if connection.state is AwaitingRender {
        connection.state = match attach(connection) {
          Some(attached) => Attached(attached)
          None => Detached
        }
      }
    }),
  )
  connection
}

///|
fn[C] AfterRender::after_render(
  self : AfterRender[C],
  scheduler : &@cmd.Scheduler,
  action : (C) -> Unit,
) -> Unit {
  scheduler.add(
    @cmd.custom_cmd(kind=@cmd.after_render, _ => {
      if self.state is Attached(attached) {
        action(attached)
      }
    }),
  )
}

///|
fn[C] AfterRender::with_attached(
  self : AfterRender[C],
  action : (C) -> Unit,
) -> Unit {
  if self.state is Attached(attached) {
    action(attached)
  }
}

///|
fn[C] AfterRender::detach(self : AfterRender[C]) -> Unit {
  let previous = self.state
  self.state = Detached
  if previous is Attached(attached) {
    (self.release)(attached)
  }
}

///|
priv enum FocusTarget {
  CurrentMode
  FocusModeToggle
  RecentDocuments
}

///|
fn editor_focus_target(
  mode : EditorMode,
  editor_inert~ : Bool,
  mode_element_inert~ : Bool,
) -> FocusTarget {
  if editor_inert {
    RecentDocuments
  } else if mode == Preview && mode_element_inert {
    FocusModeToggle
  } else {
    CurrentMode
  }
}

///|
fn focus_after_render(id : String) -> @cmd.Cmd {
  @cmd.custom_cmd(kind=AfterRender, _ => {
    if @dom.document().get_element_by_id(id).to_option() is Some(el) {
      focus_element(el)
    }
  })
}

///|
fn focus_editor_after_render(mode : EditorMode) -> @cmd.Cmd {
  @cmd.custom_cmd(kind=AfterRender, scheduler => {
    let doc = @dom.document()
    let mode_el = doc.get_element_by_id(editor_focus_id(mode)).to_option()
    match
      editor_focus_target(
        mode,
        editor_inert=editor_is_inert(doc),
        mode_element_inert=mode_el is Some(el) && is_inert(el),
      ) {
      CurrentMode => if mode_el is Some(el) { focus_element(el) }
      FocusModeToggle =>
        if doc.get_element_by_id("loomark-focus-toggle").to_option() is Some(el) {
          focus_element(el)
        }
      RecentDocuments => scheduler.queue_command(focus_recent_documents())
    }
  })
}

///|
fn retain_editor_focus_after_render() -> @cmd.Cmd {
  @cmd.custom_cmd(kind=AfterRender, scheduler => {
    if editor_is_inert(@dom.document()) {
      scheduler.queue_command(focus_recent_documents())
    }
  })
}

///|
fn focus_recent_documents() -> @cmd.Cmd {
  @sidebar.sidebar_focus("loomark-document-sidebar")
}

///|
fn editor_is_inert(document : @dom.Document) -> Bool {
  document.get_element_by_id("loomark-editor").to_option() is Some(el) &&
  is_inert(el)
}

///|
fn is_inert(element : @dom.Element) -> Bool {
  element.closest("[inert]") is Some(_)
}

///|
fn focus_element(element : @dom.Element) -> Unit {
  guard !element.has_attribute("disabled") &&
    !is_inert(element) &&
    element.get_client_rects().length() > 0 &&
    element.to_html_element() is Some(target) else {
    return
  }
  target.focus_with_options(prevent_scroll=true)
}

///|
fn caret_at_start_after_render() -> @cmd.Cmd {
  @cmd.custom_cmd(kind=AfterRender, _ => {
    if editor_text_area() is Some(area) {
      area.set_selection_range(0, 0)
      @dom.IsElement::as_element(area).set_scroll_top(0)
    }
  })
}

///|
const READING_FACE_IDLE_TIMEOUT_MS : Int32 = 2000

///|
fn load_writing_face(
  window : @dom.Window,
  faces : @browser.FontFaceSet,
) -> Unit {
  guard !@browser.save_data_requested(window) else { return }
  @browser.load_font_faces(faces, @fonts.WRITING_FACE, @fonts.WRITING_SAMPLE)
}

///|
priv suberror ReadingFaceSubscription {
  Load(String)
}

///|
fn reading_face_subscription(
  window : @dom.Window,
  faces : @browser.FontFaceSet,
  text : String,
) -> @sub.Sub {
  @sub.custom_sub(
    "loomark.reading-face",
    @sub.Scope::Local,
    ReadingFaceSubscription::Load(text),
    (payload, _) => {
      guard payload is ReadingFaceSubscription::Load(text) else { return None }
      let mut active = true
      let mut loaded = text
      fn load_when_idle(text : String) -> Unit {
        @browser.when_font_faces_ready(faces, () => {
          @browser.request_idle(window, READING_FACE_IDLE_TIMEOUT_MS, () => {
            guard active else { return }
            let chars = @fonts.distinct_characters(text)
            for font in @fonts.reading_faces() {
              @browser.load_font_faces(faces, font, chars)
            }
          })
        })
      }

      load_when_idle(text)
      Some({
        unload: _ => active = false,
        update_tagger: payload => {
          guard payload is ReadingFaceSubscription::Load(next) &&
            !physical_equal(next, loaded) else {
            return
          }
          loaded = next
          load_when_idle(next)
        },
      })
    },
  )
}

///|
const WRITING_FOCUS_LAYER_ID : String = "loomark-writing-focus"

///|
fn report_browser_error(message : String, error : @js.Any) -> Unit {
  @js.global().get("console").call("error", [@js.any(message), error]) |> ignore
}

///|
priv suberror WritingFocusSubscription {
  Refresh(@editor.EditorState, focus_mode~ : Bool)
}

///|
fn writing_focus_subscription(
  activation : Int32,
  focus_mode : Bool,
  preview : @editor.EditorState,
) -> @sub.Sub {
  @sub.custom_sub(
    "loomark.writing-focus(\{activation})",
    @sub.Scope::Local,
    WritingFocusSubscription::Refresh(preview, focus_mode~),
    (payload, scheduler) => {
      guard payload is WritingFocusSubscription::Refresh(preview, focus_mode~) else {
        return None
      }
      let mut previous_preview = preview
      let mut dims = focus_mode
      let connection = AfterRender(
        scheduler,
        connection => {
          guard editor_text_area() is Some(text_area) &&
            @dom.document()
            .get_element_by_id(WRITING_FOCUS_LAYER_ID)
            .to_option()
            is Some(layer) &&
            layer.to_html_element() is Some(dimming_layer) else {
            report_browser_error(
              "Loomark rendered no text area and writing-focus layer:",
              @js.any(activation),
            )
            return None
          }
          Some(
            @writing_focus_browser.connect(text_area, dimming_layer, dims~, on_failure=error => {
              report_browser_error(
                "Loomark could not update writing focus:", error,
              )
              connection.detach()
            }) catch {
              @js.JsError(error) => {
                report_browser_error(
                  "Loomark could not connect writing focus:", error,
                )
                return None
              }
            },
          )
        },
        release=focus => focus.disconnect(),
      )
      Some({
        unload: _ => connection.detach(),
        update_tagger: payload => {
          guard payload is WritingFocusSubscription::Refresh(next, focus_mode~) else {
            return
          }
          dims = focus_mode
          connection.with_attached(focus => focus.set_dims(focus_mode))
          if previous_preview != next {
            previous_preview = next
            connection.after_render(scheduler, focus => focus.refresh())
          }
        },
      })
    },
  )
}

///|
fn EditorMode::kind(self : Self) -> @editor.Mode {
  match self {
    Text => Text
    Preview => Preview
    Split(..) => Split
  }
}

///|
fn EditorMode::reading_pane(self : Self) -> ScrollPane {
  match self {
    Text => TextPane
    Preview => PreviewPane
    Split(reading~) => reading
  }
}

///|
fn EditorMode::chosen(self : Self, kind : @editor.Mode) -> EditorMode {
  match kind {
    Text => Text
    Preview => Preview
    Split => Split(reading=self.reading_pane())
  }
}

///|
fn EditorMode::engaged(self : Self, pane : ScrollPane) -> EditorMode {
  match self {
    Split(..) => Split(reading=pane)
    mode => mode
  }
}

///|
fn ScrollPane::name(self : Self) -> String {
  match self {
    TextPane => "text"
    PreviewPane => "preview"
  }
}

///|
fn editor_text_area() -> @dom.HTMLTextAreaElement? {
  guard @dom.document().get_element_by_id(EDITOR_TEXT_ID).to_option()
    is Some(el) else {
    return None
  }
  @dom.IsEventTarget::to_html_text_area_element(el)
}

///|
fn editor_preview_scroll() -> @dom.Element? {
  @dom.document().get_element_by_id("loomark-preview-scroll").to_option()
}

///|
fn capture_reading_anchor(
  pane : ScrollPane,
  anchored : @rabbita.Emit[@viewport.ReadingAnchor],
) -> @rabbita.Cmd {
  @cmd.custom_cmd(scheduler => {
    guard editor_text_area() is Some(area) else { return }
    let anchor = match pane {
      TextPane => @viewport.text_reading_anchor(area)
      PreviewPane =>
        editor_preview_scroll().bind(preview => {
          @viewport.preview_reading_anchor(area, preview)
        })
    }
    if anchor is Some(anchor) {
      scheduler.add(anchored(anchor))
    }
  })
}

///|
priv suberror PreviewAnchorSubscription {
  Hold
}

///|
fn preview_anchor_subscription(
  anchor : @viewport.ReadingAnchor,
  scrolled_away : @rabbita.Cmd,
  activation : Int32,
  compact : Bool,
) -> @sub.Sub {
  @sub.custom_sub(
    "loomark.preview-anchor(\{activation},\{compact},\{anchor.offset},\{anchor.top})",
    @sub.Scope::Local,
    PreviewAnchorSubscription::Hold,
    (_, scheduler) => {
      let connection : AfterRender[() -> Unit] = AfterRender(
        scheduler,
        connection => {
          guard editor_preview_scroll() is Some(scroll) else { return None }
          Some(
            @viewport.hold_preview_anchor(scroll, anchor, () => {
              connection.with_attached(_ => scheduler.add(scrolled_away))
            }),
          )
        },
        release=release => release(),
      )
      Some({ unload: _ => connection.detach(), update_tagger: _ => (), })
    },
  )
}

///|
fn notify(emit : @rabbita.Emit[Msg], message : String) -> @rabbita.Cmd {
  emit(Notify(message))
}

///|
fn deletion_error(before : Page, after : Page, msg : Msg) -> String? {
  let key = match msg {
    DocumentDeleteFailed(operation, _) => operation.key
    Sync(ReplicaWriteCompleted(attempt, Err(_))) => {
      let replica = attempt.write().replica()
      @documents.Key::replica(replica.account(), replica.document_id())
    }
    _ => return None
  }
  let status = fn(page : Page) {
    match page {
      Editing(editing) => editing.documents.delete_status(key)
      OpeningNew(opening, _) => opening.documents.delete_status(key)
      _ => None
    }
  }
  let next = status(after)
  guard status(before) != next else { return None }
  match next {
    Some(@documents.DeleteStatus::DeleteFailed(failure)) => {
      let reason = match failure {
        InvalidSource => "The document is no longer available."
        StorageUnavailable => "Browser storage is unavailable."
        QuotaExceeded => "Browser storage is full."
        WriteFailed => "Browser storage failed while deleting the document."
      }
      Some("The document was not deleted. " + reason)
    }
    Some(@documents.DeleteStatus::DeletePersistenceFailed(failure)) => {
      let reason = match failure {
        InvalidReplica => "The synchronized document state is invalid."
        StorageUnavailable => "Browser storage is unavailable."
        QuotaExceeded => "Browser storage is full."
        WriteFailed => "Browser storage failed while saving the deletion."
      }
      Some("The deletion was not saved. " + reason)
    }
    _ => None
  }
}
