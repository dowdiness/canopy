///|
extern "C" fn stdin_is_terminal() -> Bool = "loomark_stdin_is_terminal"

///|
/// Typing also reappears when a signal ends the program.
extern "C" fn hide_typing() -> Bool = "loomark_hide_typing"

///|
extern "C" fn show_typing() -> Unit = "loomark_show_typing"

///|
async fn ask_for_token(server : ServerAddress) -> String? {
  @stdio.stderr.write(
    "Create a CLI token at \{server.value()} (More actions > CLI tokens).\n",
  )
  @stdio.stderr.write("Paste it here and press Enter. It stays hidden: ")
  let entered = read_line()
  @stdio.stderr.write("\n")
  entered
}

///|
async fn read_line() -> String? {
  @stdio.stdin.read_until("\n") catch {
    // Input that is closed or not text holds no token.
    _ => raise Failed(NoToken)
  }
}
