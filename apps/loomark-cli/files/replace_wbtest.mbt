///|
async fn with_folder(work : async (String) -> Unit) -> Unit {
  let folder = @fs.tmpdir(prefix="loomark-files-")
  defer @fs.rmdir(folder, recursive=true)
  work(folder)
}

///|
async test "rewriting keeps a link and leaves nothing else behind" {
  with_folder(folder => {
    @fs.write_file("\{folder}/note.md", "old", create_mode=CreateNew)
    @fs.symlink(target="note.md", "\{folder}/link.md")
    rewrite("\{folder}/link.md", "new")
    assert_eq(@fs.read_file("\{folder}/note.md").text(), "new")
    assert_true(@fs.kind("\{folder}/link.md", follow_symlink=false) is SymLink)
    assert_eq(@fs.readdir(folder, sort=true), ["link.md", "note.md"])
  })
}

///|
async test "rewriting keeps the permission bits" {
  with_folder(folder => {
    let path = "\{folder}/note.md"
    @fs.write_file(path, "old", create_mode=CreateNew)
    for permission in [0o400, 0o600, 0o640, 0o755] {
      @fs.chmod(path, permission)
      rewrite(path, "new \{permission}")
      assert_eq(permission_of(@utf8.encode("\{path}\u{0}")), permission)
      assert_eq(@fs.read_file(path).text(), "new \{permission}")
    }
  })
}

///|
async test "a replacement that fails changes nothing" {
  with_folder(folder => {
    let path = "\{folder}/note.md"
    @fs.mkdir(path)
    let failed = try replace(path, "new", permission=0o600) catch {
      _ => true
    } noraise {
      _ => false
    }
    assert_true(failed)
    assert_eq(@fs.readdir(folder), ["note.md"])
  })
}
