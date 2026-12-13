///|
/// Only an entry pushed from Notes has a known predecessor. Replacing its
/// document must preserve that fact across reload and history traversal.
pub extern "js" fn has_notes_predecessor() -> Bool =
  #| () => window.history.state?.loomarkFromNotes === true

///|
extern "js" fn push_entry(href : String) -> Unit =
  #| href => window.history.pushState({loomarkFromNotes:true}, '', href)

///|
extern "js" fn replace_entry(href : String) -> Unit =
  #| href => window.history.replaceState(window.history.state, '', href)

///|
extenum @cmd.Extension += {
  PushDocument(String)
  ReplaceDocument(String)
}

///|
let history_op : @cmd.Op = @cmd.Op()
  ..on_debug(extension => {
    match extension {
      PushDocument(href) => @debug.Repr("NavPushDocument(\{href})")
      ReplaceDocument(href) => @debug.Repr("NavReplaceDocument(\{href})")
      _ => raise @cmd.Unhandled
    }
  })
  ..on_invoke((extension, context) => {
    match extension {
      PushDocument(href) => push_entry(href)
      ReplaceDocument(href) => replace_entry(href)
      _ => raise @cmd.Unhandled
    }
    @cmd.Ready(context.inject_url_changed(@dom.window().current_url()))
  })

///|
pub fn push_document(href : String) -> @cmd.Cmd {
  history_op.request(PushDocument(href))
}

///|
pub fn replace_document(href : String) -> @cmd.Cmd {
  history_op.request(ReplaceDocument(href))
}
