///|
const EDITOR_TEXT_ID : String = "loomark-text"

///|
const WRITING_FOCUS_LAYER_ID : String = "loomark-writing-focus"

///|
extern "js" fn consume_authentication_error() -> Bool =
  #| () => {
  #|   const url = new URL(window.location.href);
  #|   if (!url.searchParams.has("error")) return false;
  #|   url.searchParams.delete("error");
  #|   url.searchParams.delete("error_description");
  #|   window.history.replaceState(window.history.state, "", url.href);
  #|   return true;
  #| }

///|
extern "js" fn load_url(url : String) =
  #| url => window.location.assign(url)

///|
extern "js" fn listen_for_page_restore(callback : () -> Unit) -> () -> Unit =
  #| callback => {
  #|   const listener = event => { if (event.persisted) callback(); };
  #|   window.addEventListener("pageshow", listener);
  #|   return () => window.removeEventListener("pageshow", listener);
  #| }

///|
fn report_browser_error(message : String, error : @js.Any) -> Unit {
  @js.global().get("console").call("error", [@js.any(message), error]) |> ignore
}

///|
priv enum FocusTarget {
  CurrentMode
  FocusModeToggle
  RecentDocuments
}

///|
fn editor_focus_id(mode : EditorMode) -> String {
  match mode {
    Text | Split(..) => EDITOR_TEXT_ID
    Preview => mode_dom_id(Preview)
  }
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
fn is_inert(element : @dom.Element) -> Bool {
  element.closest("[inert]") is Some(_)
}

///|
fn editor_is_inert(document : @dom.Document) -> Bool {
  document.get_element_by_id("loomark-editor").to_option() is Some(el) &&
  is_inert(el)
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
fn focus_editor_after_render(mode : EditorMode) -> Cmd {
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
      RecentDocuments =>
        scheduler.queue_command(
          @sidebar.sidebar_focus("loomark-document-sidebar"),
        )
    }
  })
}

///|
fn retain_editor_focus_after_render() -> Cmd {
  @cmd.custom_cmd(kind=AfterRender, scheduler => {
    if editor_is_inert(@dom.document()) {
      scheduler.queue_command(
        @sidebar.sidebar_focus("loomark-document-sidebar"),
      )
    }
  })
}

///|
fn editor_text_area() -> @dom.HTMLTextAreaElement? {
  @dom.document()
  .get_element_by_id(EDITOR_TEXT_ID)
  .to_option()
  .bind(@dom.IsEventTarget::to_html_text_area_element)
}

///|
fn editor_preview_scroll() -> @dom.Element? {
  @dom.document().get_element_by_id("loomark-preview-scroll").to_option()
}

///|
fn caret_at_start_after_render() -> Cmd {
  @cmd.custom_cmd(kind=AfterRender, _ => {
    if editor_text_area() is Some(area) {
      area.set_selection_range(0, 0)
      @dom.IsElement::as_element(area).set_scroll_top(0)
    }
  })
}

///|
/// Do what gives the text area another text, and put the selection and the
/// scroll position back.
fn keeping_caret(before~ : String, after~ : String, replace : Cmd) -> Cmd {
  @cmd.custom_cmd(scheduler => {
    guard editor_text_area() is Some(area) else {
      scheduler.add(replace)
      return
    }
    let start = area.get_selection_start()
    let end = area.get_selection_end()
    let element = @dom.IsElement::as_element(area)
    let top = element.get_scroll_top()
    scheduler.add(replace)
    scheduler.add(
      @cmd.custom_cmd(_ => {
        area.set_selection_range(
          @sync_core.moved_place(start, before~, after~),
          @sync_core.moved_place(end, before~, after~),
        )
        element.set_scroll_top(top)
      }),
    )
  })
}

///|
fn load_writing_face(
  window : @dom.Window,
  faces : @browser.FontFaceSet,
) -> Unit {
  if !@browser.save_data_requested(window) {
    @browser.load_font_faces(faces, @fonts.WRITING_FACE, @fonts.WRITING_SAMPLE)
  }
}

///|
fn capture_reading_anchor(
  pane : ScrollPane,
  anchored : Emit[@viewport.ReadingAnchor],
) -> Cmd {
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
