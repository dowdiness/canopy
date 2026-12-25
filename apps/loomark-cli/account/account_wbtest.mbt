///|
let secret : String = "loomark_" + "ab".repeat(32)

///|
/// A server that answers every request the same way and remembers what it was
/// asked.
async fn with_server(
  status : Int32,
  body : String,
  work : async (ServerAddress, Array[String]) -> Unit,
) -> Unit {
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let asked = []
    group.spawn_bg(no_wait=true, () => {
      defer server.close()
      server.run_forever((request, _, connection) => {
        let shown = request.headers.get("Authorization").unwrap_or("-")
        let account = request.headers.get("X-Loomark-Account").unwrap_or("-")
        asked.push(
          "\{@debug.to_string(request.meth)} \{request.path} \{shown} \{account}",
        )
        connection
        ..send_response(status, "", extra_headers={
          "Location": "/somewhere-else",
        })
        ..write(body)
        .end_response()
      })
    })
    let address = ServerAddress::parse("http://127.0.0.1:\{server.addr.port()}").unwrap()
    work(address, asked)
  })
}

///|
async fn with_file(work : async (CredentialsFile) -> Unit) -> Unit {
  let home = @fs.tmpdir(prefix="loomark-account-")
  defer @fs.rmdir(home, recursive=true)
  work(CredentialsFile::located(xdg_config_home=None, home=Some(home)).unwrap())
}

///|
let account_reply : String =
  #|{"id":"u1","name":"Mia","token":{"id":"t1","name":"laptop","scope":"read_write","createdAt":0,"expiresAt":1774396800000,"lastUsedAt":null}}

///|
let invalid_token_reply : String =
  #|{"error":"invalid_token"}

///|
fn saved(server : ServerAddress) -> Credentials raise {
  {
    server,
    account: @protocol.AccountId::parse("u1"),
    token_id: "t1",
    secret: @cli_token.Secret::parse(secret).unwrap(),
  }
}

///|
/// The code of the problem, after checking that its words keep the secret.
async fn code_of(work : async () -> Json) -> String {
  try work() catch {
    Failed(problem) => {
      let json = Json::object(problem.explain())
      assert_false(json.stringify().contains(secret))
      guard json is { "code": String(code), .. } else { fail("no code") }
      code
    }
    error => raise error
  } noraise {
    _ => "ok"
  }
}

///|
test "a server address is a host reached safely" {
  for
    text in [
      "https://loomark.example", "https://loomark.example:8443", "http://localhost:8787",
      "http://127.0.0.1",
    ] {
    assert_eq(
      ServerAddress::parse(text).map(address => address.value()),
      Some(text),
    )
    assert_eq(ServerAddress::parse(text + "/"), ServerAddress::parse(text))
  }
  for
    text in [
      "", "loomark.example", "http://loomark.example", "http://localhost.example",
      "http://127.0.0.1.example", "https://", "https://person@loomark.example", "https://loomark.example/path",
      "https://loomark.example?x", "https://loomark.example\nx", "https://loomark.example:0",
      "https://loomark.example:65536", "https://loomark.example:99999999999999999999",
      "ftp://localhost",
    ] {
    assert_eq(ServerAddress::parse(text), None)
  }
}

///|
test "credentials live in the person's settings folder" {
  let path = (xdg_config_home, home) => {
    CredentialsFile::located(xdg_config_home~, home~).map(file => file.path())
  }
  assert_eq(
    path(None, Some("/home/mia")),
    Some("/home/mia/.config/loomark/credentials.json"),
  )
  assert_eq(
    path(Some("/x"), Some("/home/mia")),
    Some("/x/loomark/credentials.json"),
  )
  assert_eq(
    path(Some("relative"), Some("/home/mia")),
    Some("/home/mia/.config/loomark/credentials.json"),
  )
  assert_eq(path(None, None), None)
  assert_eq(path(Some(""), Some("")), None)
}

///|
async test "login keeps an accepted token and says what it may do" {
  with_server(200, account_reply, (server, asked) => {
    with_file(file => {
      let answer = accept_token(Some("\u{1a}  \{secret}\u{a0}\r"), server, file)
      assert_eq(answer, {
        "status": "ok",
        "server": Json(server.value()),
        "account": "Mia",
        "token": {
          "name": "laptop",
          "scope": "read_write",
          "expires_at": "2026-03-25T00:00:00Z",
        },
        "credentials": Json(file.path()),
      })
      assert_eq(asked, ["Get /api/account Bearer \{secret} -"])
      assert_true(file.load() == Some(saved(server)))
      assert_eq(whoami(file), answer)
    })
  })
}

///|
async test "a token that is missing or malformed is never sent" {
  with_server(200, account_reply, (server, asked) => {
    with_file(file => {
      for
        row in (
          [
            (None, "no_token"),
            (Some(""), "no_token"),
            (Some(" \r"), "no_token"),
            (Some("password"), "not_a_token"),
            (Some(secret + "0"), "not_a_token"),
            (Some("Bearer " + secret), "not_a_token"),
          ] : Array[(String?, String)]) {
        let (entered, code) = row
        assert_eq(code_of(() => accept_token(entered, server, file)), code)
      }
      assert_eq(asked, [])
      assert_true(file.load() is None)
    })
  })
}

///|
async test "a login that fails leaves the earlier credentials" {
  for
    row in [
      (401, invalid_token_reply, "invalid_token"),
      (401, "", "unexpected_reply"),
      (302, "", "unexpected_reply"),
      (404, "<html>", "unexpected_reply"),
      (200, "<html>", "unexpected_reply"),
      (200, "{\"id\":\"u1\",\"name\":\"Mia\"}", "unexpected_reply"),
      (
        200,
        account_reply.replace(old="1774396800000", new="8900000000000000"),
        "unexpected_reply",
      ),
      (503, "{\"error\":\"account_unavailable\"}", "server_unavailable"),
    ] {
    let (status, body, code) = row
    with_server(status, body, (server, asked) => {
      with_file(file => {
        let earlier = saved(public_server)
        file.save(earlier)
        assert_eq(code_of(() => accept_token(Some(secret), server, file)), code)
        assert_eq(asked.length(), 1)
        assert_true(file.load() == Some(earlier))
      })
    })
  }
}

///|
async test "logout ends the token on the server and forgets it" {
  with_server(200, "{\"id\":\"t1\"}", (server, asked) => {
    with_file(file => {
      file.save(saved(server))
      assert_eq(logout(file), { "status": "ok" })
      assert_eq(asked, ["Delete /api/cli-tokens/t1 Bearer \{secret} u1"])
      assert_true(file.load() is None)
      assert_eq(logout(file), { "status": "ok" })
      assert_eq(asked.length(), 1)
    })
  })
}

///|
async test "logout keeps a token it could not end, unless it had ended already" {
  for
    row in [
      (401, invalid_token_reply, "ok"),
      (403, "{\"error\":\"token_cannot_manage_tokens\"}", "unexpected_reply"),
      (503, "", "server_unavailable"),
      (200, "<html>maintenance</html>", "unexpected_reply"),
      (200, "{\"id\":\"another\"}", "unexpected_reply"),
    ] {
    let (status, body, code) = row
    with_server(status, body, (server, _) => {
      with_file(file => {
        file.save(saved(server))
        assert_eq(code_of(() => logout(file)), code)
        assert_eq(file.load() is None, code == "ok")
      })
    })
  }
}

///|
async test "logout before any login creates nothing" {
  with_file(file => {
    assert_eq(logout(file), { "status": "ok" })
    assert_false(@fs.exists(file.folder))
  })
}

///|
#borrow(path)
extern "C" fn permission_of(path : Bytes) -> Int32 = "loomark_permission_of"

///|
async test "only this device's user may read the credentials" {
  with_file(file => {
    file.save(saved(public_server))
    let permission = path => permission_of(@utf8.encode("\{path}\u{0}"))
    assert_eq(permission(file.path()), 0o600)
    assert_eq(permission(file.folder), 0o700)
  })
}

///|
async test "whoami without usable credentials says what to do" {
  with_file(file => {
    assert_eq(code_of(() => whoami(file)), "not_logged_in")
    file.save(saved(public_server))
    for text in ["", "{}", "{\"secret\":\"\{secret}\"}"] {
      @fs.write_file(file.path(), text, create_mode=CreateOrTruncate)
      assert_eq(code_of(() => whoami(file)), "credentials_unreadable")
    }
  })
}

///|
async test "credentials that cannot be saved are reported" {
  let blocked = { folder: "/dev/null/loomark", }
  assert_eq(
    code_of(() => {
      blocked.save(saved(public_server))
      Json::null()
    }),
    "credentials_not_changed",
  )
}

///|
async test "the next login or logout removes what an interrupted login left" {
  with_file(file => {
    let leave_unfinished = () => {
      @fs.write_file(file.path() + ".ab.tmp", secret, create_mode=CreateNew)
    }
    file.save(saved(public_server))
    leave_unfinished()
    file.save(saved(public_server))
    assert_eq(@fs.readdir(file.folder), ["credentials.json"])
    @fs.remove(file.path())
    leave_unfinished()
    assert_eq(logout(file), { "status": "ok" })
    assert_eq(@fs.readdir(file.folder), [])
  })
}

///|
async test "commands that change the credentials take turns" {
  with_file(file => {
    let order = []
    @async.with_task_group(group => {
      for name in ["a", "b", "c"] {
        group.spawn_bg(() => {
          file.take_turn(() => {
            order.push(name)
            @async.sleep(20)
            order.push(name)
          })
        })
      }
    })
    guard order is [a, b, c, d, e, f] else { fail("not every turn ran") }
    assert_true(a == b && c == d && e == f)
  })
}
