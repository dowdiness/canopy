// Real files, and a real connection to a made-up server.

///|
priv struct Desk {
  folder : String
  cloud : FakeCloud
  credentials : @account.CredentialsFile
  folders : SyncedFolders
  /// Answers a request about documents in another way than the cloud would.
  mut answer_instead : async (@http.RequestMethod, String) -> (Int32, String)?
  mut scope : String
  mut account : String
}

///|
async fn Desk::answer(
  self : Desk,
  verb : @http.RequestMethod,
  path : String,
  body : String,
) -> (Int32, String) {
  if path == "/api/account" {
    let token =
      $|{"id":"\{self.account}","name":"Mia","token":{"id":"t1","name":"laptop","scope":"\{self.scope}","createdAt":0,"expiresAt":1774396800000,"lastUsedAt":null}}
    return (200, token)
  }
  if (self.answer_instead)(verb, path) is Some(answer) {
    return answer
  }
  if path.strip_prefix("/api/documents/") is Some(id) {
    let id = @protocol.DocumentId::parse(id.to_owned())
    if verb is Get {
      let document = (self.cloud : &Cloud).open(id)
      return match @protocol.encode_remote_document(id, document) {
        Some(answer) => (200, answer.stringify())
        None => (404, "{\"error\":\"not_found\"}")
      }
    }
    let operation : @protocol.Operation = @json.from_json(@json.parse(body))
    return match (self.cloud : &Cloud).send(id, operation) {
      Some(revision) =>
        (
          200,
          @protocol.encode_receipt({ id, operation_id: operation.id, revision, }).stringify(),
        )
      None => (409, "{\"error\":\"revision_conflict\"}")
    }
  }
  // One document on each page.
  let entries = (self.cloud : &Cloud).list()
  let from = match path.strip_prefix("/api/documents?after=") {
    None => 0
    Some(id) =>
      entries
      .search_by(entry => entry.document_id().value()[:] == id)
      .map_or(0, at => at + 1)
  }
  let documents = entries.iter().drop(from).take(1).collect()
  let next = if from + 1 < entries.length() {
    Some(documents[0].document_id().value())
  } else {
    None
  }
  (200, @protocol.encode_discovery_page({ documents, next, }).stringify())
}

///|
async fn at_desk(work : async (Desk) -> Unit) -> Unit {
  let home = @fs.realpath(@fs.tmpdir(prefix="loomark-folder-"))
  defer @fs.rmdir(home, recursive=true)
  let desk = Desk::{
    folder: "\{home}/notes",
    cloud: {
      documents: Map([]),
      paths: Map([]),
      answers: Map([]),
      deleted: [],
      after_each_change: () => (),
    },
    credentials: @account.CredentialsFile::located(
      xdg_config_home=None,
      home=Some(home),
    ).unwrap(),
    folders: SyncedFolders::located(xdg_data_home=None, home=Some(home)).unwrap(),
    answer_instead: (_, _) => None,
    scope: "read_write",
    account: "u1",
  }
  @fs.mkdir(desk.folder)
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    group.spawn_bg(no_wait=true, () => {
      defer server.close()
      server.run_forever((request, body, connection) => {
        let body = body.read_all().text()
        let (status, text) = desk.answer(request.meth, request.path, body)
        connection
        ..send_response(status, "", extra_headers={ "Location": "/elsewhere" })
        ..write(text)
        .end_response()
      })
    })
    let secret = "loomark_" + "ab".repeat(32)
    @fs.mkdir("\{home}/.config/loomark", recursive=true)
    @fs.write_file(
      "\{home}/.config/loomark/credentials.json",
      "{\"server\":\"http://127.0.0.1:\{server.addr.port()}\",\"account\":\"u1\",\"token_id\":\"t1\",\"secret\":\"\{secret}\"}",
      create_mode=CreateNew,
    )
    work(desk)
  })
}

///|
async fn Desk::write(self : Desk, path : String, text : String) -> Unit {
  let path = "\{self.folder}/\{path}"
  @fs.mkdir(folder_of(path), recursive=true, allow_exist=true)
  @fs.write_file(path, text, create_mode=CreateOrTruncate)
}

///|
async fn Desk::text_of(self : Desk, path : String) -> String {
  @fs.read_file("\{self.folder}/\{path}").text()
}

///|
fn Desk::texts(self : Desk) -> Array[String] {
  sorted(self.cloud.live().map(id => self.cloud.documents[id].1.unwrap_or("?")))
}

///|
/// What a run found, and the code of its failure.
async fn Desk::run(self : Desk, start~ : Bool = false) -> (Json, String) {
  let (found, error) = sync(self.folder, start~, self.credentials, self.folders)
  let code = match error {
    None => "ok"
    Some({ "code": String(code), .. }) => code
    Some(_) => "no code"
  }
  (Json::object(found), code)
}

///|
/// Run without a failure, and list the code and path of what needs attention.
async fn Desk::attention(self : Desk) -> Array[String] {
  let (found, code) = self.run()
  assert_eq(code, "ok")
  guard found is { "attention": Array(asked), .. } else { return [] }
  asked.map(item => {
    guard item is { "code": String(code), .. } else { "no code" }
    match item {
      { "path": String(path), .. } => "\{code} \{path}"
      _ => code
    }
  })
}

///|
async fn Desk::begin(self : Desk) -> Unit {
  let (found, code) = self.run(start=true)
  assert_eq(code, "ok")
  assert_false(found is { "attention": _, .. })
}

///|
fn Desk::add(self : Desk, text : String, path? : String) -> Unit raise {
  let id = @protocol.DocumentId::parse(new_id())
  self.cloud.documents[id] = (revision(1), Some(text))
  if path is Some(path) {
    self.cloud.paths[id] = @protocol.DocumentPath::parse(path)
  }
}

///|
async test "a cloud document meets what is at its path" {
  at_desk(desk => {
    desk.write("same.md", "# Same")
    desk.write("notes/other.md", "# Mine")
    desk.write("new.md", "# New")
    desk.add("# Same", path="Same.md")
    desk.add("# Theirs", path="Notes/Other.md")
    desk.add("# Far", path="x/y/far.md")
    // The same text as a file, but the document has a place of its own.
    desk.add("# New", path="copy.md")
    let (found, _) = desk.run()
    guard found
      is {
        "attention": [
          {
            "files_to_send": ["new.md"],
            "same_path": ["notes/other.md", "same.md"],
            "documents_to_receive": Number(4, ..),
            ..
          },
        ],
        ..
      } else {
      fail(found.stringify())
    }
    let (_, code) = desk.run(start=true)
    assert_eq(code, "ok")
    assert_eq(desk.attention(), ["conflict"])
    assert_eq(desk.text_of("notes/other.md"), "# Theirs")
    assert_eq(desk.text_of("notes/other.recovery.md"), "# Mine")
    assert_eq(desk.text_of("x/y/far.md"), "# Far")
    assert_eq(desk.states(), [
      "copy.md synced", "new.md synced", "notes/other.md synced", "notes/other.recovery.md recovery",
      "same.md synced", "x/y/far.md synced",
    ])
    assert_eq(desk.texts().length(), 5)
  })
}

///|
async test "nothing is written outside the folder or where files are ignored" {
  at_desk(desk => {
    let outside = "\{desk.folder}/../outside"
    @fs.mkdir(outside)
    @fs.symlink(target="../outside", "\{desk.folder}/link")
    @fs.symlink(target="../outside", "\{desk.folder}/hidden")
    @fs.symlink(target="../outside/x.md", "\{desk.folder}/x.md")
    desk.write("file", "a file, no folder")
    @fs.mkdir("\{desk.folder}/work")
    desk.write(".loomarkignore", "hidden\nwork/\n")
    desk.write("moves.md", "# Moves")
    for path in ["link/a.md", "hidden/a.md", "file/a.md", "x.md", "Work/a.md"] {
      desk.add("# At \{path}", path~)
    }
    let (_, code) = desk.run(start=true)
    assert_eq(code, "ok")
    let expected = [
      "not_a_file file/a.md", "not_a_file hidden/a.md", "not_a_file link/a.md", "not_a_file x.md",
    ]
    assert_eq(sorted(desk.attention()), sorted(expected))
    // A move is no other way to get there.
    let id = desk.cloud.paths
      .iter()
      .find_first(entry => entry.1.value() == "moves.md")
      .unwrap().0
    let move_to = path => {
      desk.cloud.documents[id] = (
        after(desk.cloud.documents[id].0),
        desk.cloud.documents[id].1,
      )
      desk.cloud.paths[id] = @protocol.DocumentPath::parse(path)
    }
    move_to("link/moves.md")
    assert_true(desk.attention().contains("not_a_file link/moves.md"))
    assert_eq(desk.text_of("moves.md"), "# Moves")
    assert_eq(@fs.readdir(outside), [])
    assert_eq(@fs.readdir("\{desk.folder}/work"), [])
    // It moves to where files are ignored, and stays as it is there.
    move_to("WORK/moves.md")
    assert_eq(sorted(desk.attention()), sorted(expected))
    assert_eq(desk.text_of("work/moves.md"), "# Moves")
    desk.write("work/moves.md", "# Moves, private")
    assert_eq(sorted(desk.attention()), sorted(expected))
    assert_eq(desk.cloud.documents[id].1, Some("# Moves"))
  })
}

///|
async test "a file whose name no document can have is not sent" {
  at_desk(desk => {
    desk.write("a\\b.md", "# A")
    desk.write("ok.md", "# Ok")
    let (_, code) = desk.run(start=true)
    assert_eq(code, "ok")
    assert_eq(desk.attention(), ["unsupported_name a\\b.md"])
    assert_eq(desk.states(), [
      "a\\b.md blocked unsupported_name", "ok.md synced",
    ])
    @fs.rename("\{desk.folder}/ok.md", "\{desk.folder}/not\\ok.md")
    desk.write("not\\ok.md", "# Ok, edited\n# Ok")
    assert_eq(desk.attention(), [
      "unsupported_name not\\ok.md", "unsupported_name a\\b.md",
    ])
    assert_eq(desk.texts(), ["# Ok, edited\n# Ok"])
    @fs.rename("\{desk.folder}/not\\ok.md", "\{desk.folder}/sub.md")
    let (found, _) = desk.run()
    guard found
      is {
        "moved": [{ "from": "ok.md", "to": "sub.md", "in": "cloud", .. }],
        ..
      } else {
      fail(found.stringify())
    }
  })
}

///|
async test "a file that has the text of a document, but no name for it" {
  at_desk(desk => {
    desk.write("a\\b.md", "# A")
    desk.add("# A")
    ignore(desk.run(start=true))
    assert_eq(desk.attention(), ["unsupported_name a\\b.md"])
    assert_eq(desk.states(), ["a\\b.md blocked unsupported_name"])
  })
}

///|
async test "a folder is synced only after somebody agreed" {
  at_desk(desk => {
    desk.write("sub/mine.md", "# Mine")
    desk.write("other.txt", "no note")
    desk.write(".hidden/x.md", "hidden")
    for text in ["# Ideas", "# ../a/b", "# Mine"] {
      desk.add(text)
    }
    let (found, code) = desk.run()
    assert_eq(code, "ok")
    guard found
      is {
        "attention": [
          {
            "code": "new_folder",
            "files_to_send": ["sub/mine.md"],
            "documents_to_receive": Number(3, ..),
            ..
          },
        ],
        ..
      } else {
      fail(found.stringify())
    }
    assert_false(@fs.exists("\{desk.folder}/.loomark.json"))
    desk.begin()
    // The same text is the same document.
    assert_eq(desk.texts(), ["# Mine", "# Ideas", "# ../a/b"])
    assert_eq(desk.text_of("Ideas.md"), "# Ideas")
    assert_eq(desk.text_of("a b.md"), "# ../a/b")
    assert_eq(desk.attention(), [])
  })
}

///|
async test "what cannot be read does not count as deleted" {
  at_desk(desk => {
    desk.write("work/plan.md", "# Plan")
    desk.write("note.md", "\u{feff}# Note")
    desk.begin()
    let before = desk.texts()
    assert_eq(before.length(), 2)
    let work = "\{desk.folder}/work"
    @fs.chmod(work, 0)
    assert_eq(desk.run().1, "unreadable_folder")
    @fs.chmod(work, 0o700)
    @fs.rename(work, "\{desk.folder}/../moved")
    @fs.symlink(target="../moved", work)
    assert_eq(desk.attention(), ["not_a_file work/plan.md"])
    @fs.remove(work)
    @fs.rename("\{desk.folder}/../moved", work)
    @fs.write_file(
      "\{desk.folder}/note.md",
      b"\xff",
      create_mode=CreateOrTruncate,
    )
    desk.write("dos.md", "a\r\nb")
    desk.write("big.md", "x".repeat(@protocol.MAX_TEXT_BYTES + 1))
    assert_eq(
      sorted(desk.attention()),
      sorted(["not_utf8 note.md", "carriage_return dos.md", "too_large big.md"]),
    )
    assert_eq(desk.texts(), before)
    // A folder that became a file is gone, though.
    @fs.rmdir(work, recursive=true)
    @fs.write_file(work, "", create_mode=CreateNew)
    ignore(desk.attention())
    assert_eq(desk.texts(), ["\u{feff}# Note"])
  })
}

///|
async test "a text with Windows line endings from the cloud stays in sync" {
  at_desk(desk => {
    desk.add("# Win\r\none")
    desk.begin()
    let id = desk.cloud.live()[0]
    desk.cloud.documents[id] = (revision(2), Some("# Win\r\none\r\ntwo"))
    assert_eq(desk.attention(), [])
    assert_eq(desk.text_of("Win.md"), "# Win\r\none\r\ntwo")
  })
}

///|
async test "a folder that is not the one that was synced is refused" {
  at_desk(desk => {
    desk.write("a.md", "# A")
    desk.begin()
    let mark = "\{desk.folder}/.loomark.json"
    let text = @fs.read_file(mark).text()
    let refused = () => {
      assert_eq(desk.run().1, "folder_remade")
      assert_eq(desk.texts(), ["# A"])
    }
    @fs.rmdir(desk.folder, recursive=true)
    @fs.mkdir(desk.folder)
    refused()
    @fs.write_file(mark, text, create_mode=CreateNew)
    refused()
    // To begin again deletes nothing.
    desk.begin()
    assert_eq(desk.text_of("a.md"), "# A")
    assert_eq(desk.texts(), ["# A"])
    @fs.mkdir("\{desk.folder}/sub")
    let (_, error) = sync(
      "\{desk.folder}/sub",
      start=true,
      desk.credentials,
      desk.folders,
    )
    assert_true(error is Some({ "code": "nested_folder", .. }))
    desk.account = "u2"
    assert_eq(desk.run().1, "other_account")
    assert_eq(desk.run(start=true).1, "other_account")
  })
}

///|
async test "what is ignored is neither read, sent nor taken for a renamed file" {
  at_desk(desk => {
    desk.write(".loomarkignore", "private/\n*.draft.md\n")
    desk.write("private/copy.md", "# Plan")
    desk.write("private/locked/x.md", "x")
    desk.write("x.draft.md", "x")
    desk.write("plan.md", "# Plan")
    desk.write("todo.md", "# Todo")
    @fs.chmod("\{desk.folder}/private/locked", 0)
    defer @async.protect_from_cancel(() => {
      @fs.chmod("\{desk.folder}/private/locked", 0o700)
    })
    desk.begin()
    assert_eq(desk.texts(), ["# Plan", "# Todo"])
    @fs.remove("\{desk.folder}/plan.md")
    assert_eq(desk.attention(), [])
    assert_eq(desk.texts(), ["# Todo"])
    // A synced file that is ignored later stays as it is on both sides.
    desk.write(".loomarkignore", "private/\n*.draft.md\ntodo.md\n")
    desk.write("todo.md", "# Todo\n\nmine")
    desk.write("other.md", "# Todo")
    assert_eq(desk.attention(), [])
    assert_eq(desk.texts(), ["# Todo", "# Todo"])
    guard list(desk.folder, Some(desk.folders))
      is {
        "documents": [
          { "path": "other.md", "state": "synced", .. },
          { "path": "todo.md", "state": "ignored", .. },
        ],
        ..
      } else {
      fail("other states")
    }
    desk.write(".loomarkignore", "private/\n*.draft.md\n")
    assert_eq(desk.attention(), [])
    assert_eq(desk.texts(), ["# Todo", "# Todo\n\nmine"])
    desk.write(".loomarkignore", "!keep.md\n")
    assert_eq(desk.run().1, "unsupported_pattern")
  })
}

///|
async test "every answer that is not the server's own is a failure" {
  at_desk(desk => {
    desk.write("a.md", "# A")
    desk.begin()
    @fs.remove("\{desk.folder}/a.md")
    desk.write("b.md", "# B\n\nother")
    let id = desk.cloud.live()[0]
    let anything = [
      (302, "", "unexpected_reply"),
      (200, "<html>", "unexpected_reply"),
      (409, "{\"error\":\"account_changed\"}", "unexpected_reply"),
      (403, "{\"error\":\"read_only_token\"}", "unexpected_reply"),
      (401, "{\"error\":\"invalid_token\"}", "invalid_token"),
      (503, "", "server_unavailable"),
    ]
    for
      request in [
        (@http.RequestMethod::Get, "/api/documents"),
        (Get, "/api/documents/\{id.value()}"),
        (Put, "/api/documents/\{id.value()}"),
      ] {
      for
        row in [
          ..anything,
          (404, "{\"error\":\"not_found\"}", "unexpected_reply"),
        ] {
        let (status, body, code) = row
        // Another revision makes the run open the document.
        desk.cloud.documents[id] = (
          after(desk.cloud.documents[id].0),
          Some("# A"),
        )
        let mut asked = 0
        desk.answer_instead = (verb, path) => {
          guard (verb, path) == request else { return None }
          asked += 1
          Some((status, body))
        }
        assert_eq((request, status, desk.run().1), (request, status, code))
        assert_eq(asked, 1)
        assert_eq(desk.texts(), ["# A"])
      }
    }
    desk.answer_instead = (_, _) => None
    assert_eq(desk.attention(), [])
    assert_eq(desk.texts(), ["# B\n\nother"])
  })
}

///|
async test "a change without an answer does not conflict with the next one" {
  at_desk(desk => {
    desk.write("a.md", "# A")
    desk.begin()
    desk.write("a.md", "# A\n\none")
    // The server takes the change, but the run ends before the answer.
    let mut end_run = () => ()
    desk.answer_instead = (verb, _) => {
      if verb is Put {
        desk.answer_instead = (_, _) => None
        let id = desk.cloud.live()[0]
        let records = desk.folders.all()[0].1
        let folder = LocalFolder::{ path: desk.folder, records, }
        guard (folder : &Folder).documents()
          is [{ sending: Some(sending), .. } as document] else {
          fail("the change was not remembered before it was sent")
        }
        ignore(
          (desk.cloud : &Cloud).send(id, {
            id: @protocol.OperationId::parse(new_id()),
            change: document.change(sending),
          }),
        )
        end_run()
        @async.sleep(5_000)
      }
      None
    }
    let finished = @async.with_task_group(group => {
      let run = group.spawn(() => desk.run(), allow_failure=true)
      end_run = () => run.cancel()
      run.wait() |> ignore
      true
    }) catch {
      _ => false
    }
    assert_false(finished)
    assert_eq(desk.texts(), ["# A\n\none"])
    desk.write("a.md", "# A\n\none\ntwo")
    assert_eq(desk.attention(), [])
    assert_eq(desk.texts(), ["# A\n\none\ntwo"])
    assert_eq(desk.cloud.answers.length(), 3)
  })
}

///|
async test "a token that may only read receives, and says what it cannot send" {
  at_desk(desk => {
    desk.write("a.md", "# A")
    desk.begin()
    desk.scope = "read"
    desk.write("a.md", "# A\n\nmine")
    desk.write("new.md", "# New")
    desk.add("# Theirs")
    assert_eq(desk.attention(), [
      "read_only_token a.md", "read_only_token new.md",
    ])
    assert_eq(desk.text_of("Theirs.md"), "# Theirs")
    assert_eq(desk.cloud.answers.length(), 1)
    guard desk.folders.describe() is [{ "unsent": Number(2, ..), .. }] else {
      fail("other folders")
    }
  })
}

///|
async test "a conflict stays until its recovery is deleted" {
  at_desk(desk => {
    desk.write("a.md", "# A\n\none\n\ntwo")
    desk.begin()
    let id = desk.cloud.live()[0]
    desk.cloud.documents[id] = (revision(2), Some("# A\n\none\n\ntwo!"))
    desk.write("a.md", "# A\n\none more\n\ntwo")
    assert_eq(desk.attention(), ["conflict a.md"])
    assert_eq(desk.text_of("a.md"), "# A\n\none\n\ntwo!")
    assert_eq(desk.text_of("a.recovery.md"), "# A\n\none more\n\ntwo")
    guard list(desk.folder, Some(desk.folders))
      is {
        "documents": [
          { "path": "a.md", "state": "synced", .. },
          {
            "path": "a.recovery.md",
            "state": "recovery",
            "of": "a.md",
            "changes": [{ "old": "one", "new": "one more", .. }],
            ..
          },
        ],
        ..
      } else {
      fail("other states")
    }
    desk.write("a.md", "# A\n\none more\n\ntwo!")
    guard list(desk.folder, Some(desk.folders))
      is { "documents": [_, { "changes": [], .. }], .. } else {
      fail("a change that was made is still listed")
    }
    @fs.remove("\{desk.folder}/a.recovery.md")
    assert_eq(desk.attention(), [])
    assert_eq(desk.texts(), ["# A\n\none more\n\ntwo!"])
  })
}

///|
async test "damaged records stop a run before it changes anything" {
  at_desk(desk => {
    desk.write("a.md", "# A")
    desk.begin()
    let records = desk.folders.all()[0].1
    let name = @fs.readdir("\{records}/documents")[0]
    @fs.write_file(
      "\{records}/documents/\{name}",
      "{",
      create_mode=CreateOrTruncate,
    )
    @fs.remove("\{desk.folder}/a.md")
    assert_eq(desk.run().1, "records_unreadable")
    assert_eq(desk.texts(), ["# A"])
  })
}

///|
async test "a document that the server refuses stops only until it is changed" {
  at_desk(desk => {
    desk.write("a.md", "# A")
    desk.begin()
    let refuse = () => {
      desk.answer_instead = (verb, _) => {
        if verb is Put {
          Some((500, ""))
        } else {
          None
        }
      }
      let (_, error) = sync(
        desk.folder,
        start=false,
        desk.credentials,
        desk.folders,
      )
      desk.answer_instead = (_, _) => None
      guard error is Some({ "path": String(path), .. }) else {
        fail("the failure does not name the document")
      }
      path
    }
    desk.write("a.md", "# A\n\nrefused")
    desk.write("b.md", "# B")
    assert_eq(refuse(), "a.md")
    desk.write("a.md", "# A\n\nmended")
    assert_eq(desk.attention(), [])
    assert_eq(desk.texts(), ["# B", "# A\n\nmended"])
    // Somebody else may change the document in the meantime.
    desk.write("a.md", "# A\n\nrefused again")
    assert_eq(refuse(), "a.md")
    for id in desk.cloud.live() {
      if desk.cloud.documents[id] is (revision, Some("# A\n\nmended")) {
        desk.cloud.documents[id] = (after(revision), Some("# A\n\ntheirs"))
      }
    }
    desk.write("a.md", "# A\n\nmended")
    desk.answer_instead = (verb, _) => {
      if verb is Get {
        None
      } else {
        Some((500, ""))
      }
    }
    assert_eq(desk.attention(), [])
    desk.answer_instead = (_, _) => None
    assert_eq(desk.text_of("a.md"), "# A\n\ntheirs")
    desk.write("a.md", "# A\n\nmended")
    assert_eq(desk.attention(), [])
    // What is ignored is not sent, even if it was tried before.
    desk.write("a.md", "# A\n\nprivate")
    assert_eq(refuse(), "a.md")
    desk.write(".loomarkignore", "a.md\nnew.md")
    assert_eq(desk.attention(), [])
    desk.write(".loomarkignore", "a.md")
    desk.write("new.md", "# New, private")
    assert_eq(refuse(), "new.md")
    assert_true(desk.states().contains("new.md new"))
    desk.write(".loomarkignore", "a.md\nnew.md")
    assert_eq(desk.attention(), [])
    assert_eq(desk.texts(), ["# B", "# A\n\nmended"])
    assert_eq(desk.states(), ["a.md ignored", "b.md synced"])
    assert_eq(desk.cloud.answers.length(), 4)
  })
}

///|
async test "files of the system among the records do no harm" {
  at_desk(desk => {
    desk.write("a.md", "# A")
    desk.begin()
    @fs.write_file("\{desk.folders.base}/.DS_Store", "x", create_mode=CreateNew)
    assert_eq(desk.attention(), [])
    let records = desk.folders.all()[0].1
    @fs.rmdir("\{records}/documents", recursive=true)
    guard desk.folders.describe()
      is [{ "error": { "code": "records_unreadable", .. }, .. }] else {
      fail("no reason")
    }
  })
}

///|
async test "a folder whose name ends like a note is a folder" {
  at_desk(desk => {
    desk.write("bundle.md/child.md", "# Child")
    desk.write("note.md", "# Note")
    desk.begin()
    @fs.rmdir("\{desk.folder}/bundle.md", recursive=true)
    @fs.write_file("\{desk.folder}/bundle.md", b"\xff", create_mode=CreateNew)
    assert_eq(desk.attention(), ["not_utf8 bundle.md"])
    assert_eq(desk.texts(), ["# Note"])
    @fs.remove("\{desk.folder}/bundle.md")
    @fs.remove("\{desk.folder}/note.md")
    @fs.mkdir("\{desk.folder}/note.md")
    assert_eq(desk.attention(), ["a_folder note.md"])
    assert_eq(desk.texts(), ["# Note"])
  })
}

///|
async fn Desk::states(self : Desk) -> Array[String] {
  let found = list(self.folder, Some(self.folders))
  guard found.get("documents") is Some(Array(documents)) else {
    fail("no documents")
  }
  documents.map(document => {
    match document {
      {
        "path": String(path),
        "state": String(state),
        "reason": String(reason),
        ..
      } => "\{path} \{state} \{reason}"
      { "path": String(path), "state": String(state), .. } => "\{path} \{state}"
      _ => fail("no state")
    }
  })
}

///|
async test "reading a folder tells what the next sync does" {
  at_desk(desk => {
    desk.write("moved.md", "# Moved\n\nsame")
    desk.write("edited.md", "# Edited\n\nold\n\nkept")
    desk.write("linked.md", "# Linked")
    desk.write("gone.md", "# Gone")
    desk.begin()
    @fs.rename("\{desk.folder}/moved.md", "\{desk.folder}/other.md")
    @fs.remove("\{desk.folder}/edited.md")
    desk.write("renamed.md", "# Edited\n\nnew\n\nkept")
    desk.write("linked.md", "# Linked\r\n")
    @fs.remove("\{desk.folder}/gone.md")
    desk.write("big.md", "x".repeat(@protocol.MAX_TEXT_BYTES + 1))
    desk.write("dos.md", "a\r\nb")
    desk.write("new.md", "# New")
    assert_eq(desk.states(), [
      "big.md blocked too_large", "dos.md blocked carriage_return", "gone.md deleted",
      "linked.md blocked carriage_return", "new.md new", "other.md changed", "renamed.md changed",
    ])
    guard desk.folders.describe() is [{ "unsent": Number(7, ..), .. }] else {
      fail("another number of files that are not in the cloud")
    }
    assert_eq(
      sorted(desk.attention()),
      sorted([
        "carriage_return dos.md", "carriage_return linked.md", "too_large big.md",
      ]),
    )
    assert_eq(desk.states(), [
      "big.md blocked too_large", "dos.md blocked carriage_return", "linked.md blocked carriage_return",
      "new.md synced", "other.md synced", "renamed.md synced",
    ])
  })
}

///|
async test "a file that is no Markdown file only by the case of its name" {
  at_desk(desk => {
    desk.write("a.md", "one")
    desk.begin()
    desk.write("Plan.MD", "mine")
    desk.write("Note.MD", "mine")
    desk.add("theirs", path="plan.md")
    let id = desk.cloud.live()[0]
    desk.cloud.documents[id] = (revision(2), Some("one"))
    desk.cloud.paths[id] = @protocol.DocumentPath::parse("note.md")
    let asked = ["path_taken Note.MD", "path_taken Plan.MD"]
    assert_eq(desk.attention(), asked)
    assert_eq(desk.attention(), asked)
    assert_eq(desk.text_of("Plan.MD"), "mine")
  })
}

///|
async test "a document whose name would be ignored is not received" {
  at_desk(desk => {
    desk.write(".loomarkignore", "Ideas.md\n")
    desk.write("a.md", "# A")
    desk.add("# Ideas")
    desk.begin()
    assert_false(@fs.exists("\{desk.folder}/Ideas.md"))
    assert_eq(desk.cloud.paths.length(), 1)
  })
}

///|
async test "a move on the disk never replaces anything" {
  at_desk(desk => {
    let folder : &Folder = LocalFolder::{ path: desk.folder, records: "", }
    desk.write("a.md", "one")
    desk.write("b.md", "two")
    @fs.symlink(target="nowhere", "\{desk.folder}/link.md")
    @fs.mkdir("\{desk.folder}/folder.md")
    for to in ["b.md", "link.md", "folder.md"] {
      assert_false(folder.rename("a.md", to), msg=to)
    }
    assert_false(folder.rename("none.md", "new.md"))
    assert_eq(desk.text_of("b.md"), "two")
    assert_true(folder.rename("a.md", "x/y/a.md"))
    assert_eq(desk.text_of("x/y/a.md"), "one")
  })
}

///|
async test "read knows a move that was cut short" {
  at_desk(desk => {
    desk.write("a.md", "one")
    desk.begin()
    let records = desk.folders.all()[0].1
    let folder : &Folder = LocalFolder::{ path: desk.folder, records, }
    folder.remember({
      ..folder.documents()[0],
      moving_to: Some("b.md"),
      agreed_path: None,
    })
    assert_true(folder.rename("a.md", "b.md"))
    desk.write("b.md", "nothing like it")
    assert_eq(desk.states(), ["b.md changed"])
  })
}
