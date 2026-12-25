///|
extern "C" fn stdin_is_terminal() -> Bool = "loomark_stdin_is_terminal"

///|
/// Typing also reappears when a signal ends the program.
extern "C" fn hide_typing() -> Bool = "loomark_hide_typing"

///|
extern "C" fn show_typing() -> Unit = "loomark_show_typing"

///|
fn typed_by_a_person() -> Bool {
  stdin_is_terminal()
}

///|
/// The only wait without a time limit: the person may still have to create the
/// token in a browser.
async fn ask_for_token(server : ServerAddress) -> String? {
  guard hide_typing() else { raise Failed(TypingNotHidden) }
  defer show_typing()
  @stdio.stderr.write(
    (
      $|Create a CLI token at \{server.value()} (More actions > CLI tokens).
      $|Paste it here and press Enter. It stays hidden: 
    ),
  )
  let entered = read_line()
  @stdio.stderr.write("\n")
  entered
}

///|
async fn read_line() -> String? {
  @stdio.stdin.read_until("\n") catch {
    // Bytes that are not text cannot be a token.
    _ => raise Failed(NotAToken)
  }
}
