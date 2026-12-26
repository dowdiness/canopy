///|
/// Readers find the old content or the new, never a part, even after a crash.
/// An interrupted replacement leaves a file that `is_unfinished` tells apart.
pub async fn replace(
  path : String,
  content : String,
  permission~ : Int32,
) -> Unit {
  put(path, content, permission~, over_existing=true)
}

///|
/// Whether a file of this name is what an interrupted replacement left. It is
/// hidden, and in the folder of the file that was to be replaced.
pub fn is_unfinished(name : String) -> Bool {
  name.has_prefix(UNFINISHED) && name.has_suffix(".tmp")
}

///|
const UNFINISHED : String = ".loomark-"

///|
/// The same for a file that must not exist yet. False when something has its
/// name, even one that differs only in what the file system ignores.
pub async fn create(
  path : String,
  content : String,
  permission~ : Int32,
) -> Bool {
  put(path, content, permission~, over_existing=false) catch {
    @os_error.OSError(_) as error if error.is_EEXIST() => return false
    error => raise error
  }
  true
}

///|
/// Make sure that a power cut cannot undo what was created, replaced or removed
/// in a folder.
pub async fn settle(folder : String) -> Unit {
  let folder = @fs.open(folder, mode=ReadOnly)
  defer folder.close()
  folder.sync()
}

///|
async fn put(
  path : String,
  content : String,
  permission~ : Int32,
  over_existing~ : Bool,
) -> Unit {
  guard @env.rand(8) is Some(random) else { fail("no random numbers") }
  // Its own short name fits wherever the name of the file does.
  let folder = path[:path.rev_find("/").map_or(0, at => at + 1)]
  let unfinished = "\{folder}\{UNFINISHED}\{@hex.encode(random)}.tmp"
  // The first failure is the one worth reporting.
  errdefer @async.protect_from_cancel(() => {
    @fs.remove(unfinished, allow_missing=true) catch {
      _ => ()
    }
  })
  @fs.write_file(
    unfinished,
    content,
    create_mode=CreateNew,
    permission=0o600,
    sync=Full,
  )
  @fs.chmod(unfinished, permission)
  @fs.rename(unfinished, path, replace=over_existing)
}

///|
/// Replace the content of a file that exists. A symbolic link keeps pointing to it, and
/// its permission bits stay the same.
pub async fn rewrite(path : String, content : String) -> Unit {
  let target = @fs.realpath(path)
  let permission = permission_of(@utf8.encode("\{target}\u{0}"))
  guard permission >= 0 else { fail("cannot examine \{target}") }
  replace(target, content, permission~)
}

///|
#borrow(path)
extern "C" fn permission_of(path : Bytes) -> Int32 = "loomark_permission_of"
