///|
/// Readers find the old content or the new, never a part, even after a crash.
/// What an interrupted replacement leaves is named `<path>.<random>.tmp`.
pub async fn replace(
  path : String,
  content : String,
  permission~ : Int32,
) -> Unit {
  guard @env.rand(8) is Some(random) else { fail("no random numbers") }
  let unfinished = "\{path}.\{@hex.encode(random)}.tmp"
  errdefer @fs.remove(unfinished, allow_missing=true)
  @fs.write_file(
    unfinished,
    content,
    create_mode=CreateNew,
    permission=0o600,
    sync=Full,
  )
  @fs.chmod(unfinished, permission)
  @fs.rename(unfinished, path)
  let folder = @fs.open(folder_of(path), mode=ReadOnly)
  defer folder.close()
  folder.sync()
}

///|
/// Replace the content of a file that exists. A link keeps pointing to it, and
/// whoever could not read it before still cannot.
pub async fn rewrite(path : String, content : String) -> Unit {
  let target = @fs.realpath(path)
  let permission = permission_of(@utf8.encode("\{target}\u{0}"))
  guard permission >= 0 else { fail("cannot examine \{target}") }
  replace(target, content, permission~)
}

///|
#borrow(path)
extern "C" fn permission_of(path : Bytes) -> Int32 = "loomark_permission_of"

///|
fn folder_of(path : String) -> String {
  match path.rev_find("/") {
    Some(0) => "/"
    Some(end) => path[:end].to_owned()
    None => "."
  }
}
