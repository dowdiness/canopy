///|
pub type File = @dom.File

///|
#external
pub type FontFaceSet

///|
pub(all) struct KeyPress {
  key : String
  modified : Bool
  composing : Bool
}

///|
pub extern "js" fn now() -> Double = "() => Date.now()"

///|
pub extern "js" fn document_window(document : @dom.Document) -> @dom.Window = "d => d.defaultView"

///|
pub extern "js" fn document_fonts(document : @dom.Document) -> @dom.EventTarget = "d => d.fonts"

///|
pub extern "js" fn document_font_faces(document : @dom.Document) -> FontFaceSet = "d => d.fonts"

///|
pub extern "js" fn document_timeline_time(
  document : @dom.Document,
) -> @dom_js.Nullable[Double] = "d => d.timeline.currentTime"

///|
pub extern "js" fn element_document(element : @dom.Element) -> @dom.Document = "e => e.ownerDocument"

///|
pub extern "js" fn observe_border_box(
  observer : @dom.ResizeObserver,
  element : @dom.Element,
) -> Unit = "(o, e) => o.observe(e, { box: 'border-box' })"

///|
pub extern "js" fn visual_viewport_scale(
  viewport : @dom.VisualViewport,
) -> Double = "v => v.scale"

///|
pub extern "js" fn window_outer_height(window : @dom.Window) -> Double = "w => w.outerHeight"

///|
pub extern "js" fn window_is_framed(window : @dom.Window) -> Bool = "w => w.self !== w.top"

///|
pub extern "js" fn save_data_requested(window : @dom.Window) -> Bool = "w => w.navigator.connection?.saveData === true"

///|
pub extern "js" fn has_notes_predecessor() -> Bool = "() => window.history.state?.loomarkFromNotes === true"

///|
pub extern "js" fn load_font_faces(
  faces : FontFaceSet,
  font : String,
  text : String,
) -> Unit = "(f, font, text) => { f.load(font, text).catch(() => {}) }"

///|
pub extern "js" fn when_font_faces_ready(
  faces : FontFaceSet,
  callback : () -> Unit,
) -> Unit = "(f, cb) => { f.ready.then(() => cb()) }"

///|
extern "js" fn when_fonts_ready(
  fonts : @dom.EventTarget,
  callback : () -> Unit,
) -> Unit = "(f, cb) => { f.ready.then(() => cb()) }"

///|
pub extern "js" fn request_idle(
  window : @dom.Window,
  timeout_ms : Int32,
  callback : () -> Unit,
) -> Unit = "(w, t, cb) => typeof w.requestIdleCallback === 'function' ? w.requestIdleCallback(() => cb(), { timeout: t }) : w.setTimeout(() => cb(), 0)"

///|
pub extern "js" fn document_text_middle(
  document : @dom.Document,
  text : @dom.Node,
  start : Int32,
  end : Int32,
) -> Double =
  #| (d, t, s, e) => { const r = d.createRange(); r.setStart(t, s); r.setEnd(t, e); const b = r.getBoundingClientRect(); return b.top + b.height / 2; }

///|
pub extern "js" fn text_range_rects(
  text : @dom.Node,
  start : Int32,
  end : Int32,
) -> @dom.DOMRectList =
  #| (t, s, e) => { const r = t.ownerDocument.createRange(); r.setStart(t, s); r.setEnd(t, e); return r.getClientRects(); }

///|
pub extern "js" fn replace_text_data(
  text : @dom.Node,
  offset : Int32,
  count : Int32,
  data : String,
) -> Unit = "(t, o, c, d) => t.replaceData(o, c, d)"

///|
pub fn parse_css_number(value : String) -> Double {
  let view = value[:]
  @string.parse_double(view.strip_suffix("px").unwrap_or(view)) catch {
    _ => @double.not_a_number
  }
}

///|
pub fn key_press(event : @dom.KeyboardEvent) -> KeyPress {
  {
    key: event.key(),
    modified: event.ctrl_key() || event.meta_key() || event.alt_key(),
    composing: event.is_composing(),
  }
}

///|
extenum @cmd.Extension += {
  Read(File, (Result[Bytes, Error]) -> @cmd.Cmd)
  Download(String, String)
  PushDocument(String)
  ReplaceDocument(String)
}

///|
extern "js" fn push_entry(href : String) -> Unit = "h => window.history.pushState({loomarkFromNotes:true}, '', h)"

///|
extern "js" fn replace_entry(href : String) -> Unit = "h => window.history.replaceState(window.history.state, '', h)"

///|
let browser_op : @cmd.Op = @cmd.Op()
  ..on_debug(extension => {
    match extension {
      PushDocument(href) => @debug.Repr("NavPushDocument(\{href})")
      ReplaceDocument(href) => @debug.Repr("NavReplaceDocument(\{href})")
      _ => raise @cmd.Unhandled
    }
  })
  ..on_invoke((extension, context) => {
    match extension {
      Read(file, done) =>
        @cmd.Async(() => done(Ok(file.as_blob().bytes()) catch { e => Err(e) }))
      Download(filename, text) => {
        @dom_boundary.download_text(filename, text) catch {
          _ => ()
        }
        @cmd.None
      }
      PushDocument(href) => {
        push_entry(href)
        @cmd.Ready(context.inject_url_changed(@dom.window().current_url()))
      }
      ReplaceDocument(href) => {
        replace_entry(href)
        @cmd.Ready(context.inject_url_changed(@dom.window().current_url()))
      }
      _ => raise @cmd.Unhandled
    }
  })

///|
pub fn read(file : File, emit : @cmd.Emit[Result[Bytes, Error]]) -> @cmd.Cmd {
  browser_op.request(Read(file, result => emit(result)))
}

///|
pub fn download(filename : String, text : String) -> @cmd.Cmd {
  browser_op.request(Download(filename, text))
}

///|
pub fn push_document(href : String) -> @cmd.Cmd {
  browser_op.request(PushDocument(href))
}

///|
pub fn replace_document(href : String) -> @cmd.Cmd {
  browser_op.request(ReplaceDocument(href))
}
