// File load/save FFI — bridges the language-agnostic `@io` transport to this
// editor's existing text I/O. Outbound goes through the injected `@io.FileHost`
// (typed DI, mirroring how `ws.mbt` calls methods on an injected JsWebSocket);
// inbound delivery is handle-routed exactly like `ws_on_message`.

///|
/// Inject the JS host that performs the actual picker/write. Call once at
/// startup: `lambdaModule.register_file_host({ save, open })`.
#export_name("register_file_host")
pub fn register_file_host(host : @js.Any) -> Unit {
  @io.register_host(host)
}

///|
/// Open a file picker and load the chosen file's text into editor `handle`.
/// Asynchronous — returns immediately; the host reads the file and calls
/// `on_file_opened` below. A cancelled picker is a no-op.
#export_name("load_file")
pub fn load_file(handle : Int32) -> Unit {
  @io.request_open(handle)
}

///|
/// Host callback: replace editor `handle`'s document with loaded file
/// `content`, recording the change so the load is undoable (same path as
/// `LoadExample` / CodeMirror edits in the app). `timestamp_ms` orders the
/// undo entry. A miss on `handle` (editor already destroyed) drops the content.
#export_name("on_file_opened")
pub fn on_file_opened(
  handle : Int32,
  content : String,
  timestamp_ms : Int32,
) -> Unit raise {
  set_text_and_record(handle, content, timestamp_ms)
}

///|
/// Save editor `handle`'s current text to a file named `suggested_name`.
#export_name("save_file")
pub fn save_file(handle : Int32, suggested_name : String) -> Unit raise Failure {
  @io.save_text(get_text(handle), suggested_name)
}
