///|
priv suberror ExitWith {
  Usage(String)
  Refusal(@ops.EditRefusal, @args.RenderFormat)
  AccountFailure(@account.Problem)
}

///|
async fn read_input_bytes(input : @args.InputSource) -> Bytes raise ExitWith {
  match input {
    Stdin =>
      @stdio.stdin.read_all().binary() catch {
        err => raise Usage("failed to read stdin: \{err}")
      }
    File(path) =>
      @fs.read_file(path[:]).binary() catch {
        err => raise Usage("failed to read file \"\{path}\": \{err}")
      }
  }
}

///|
async fn read_spec_string(spec : @args.SpecSource) -> String raise ExitWith {
  match spec {
    Inline(raw) => raw
    Stdin => {
      let bytes = @stdio.stdin.read_all().binary() catch {
          err => raise Usage("failed to read spec from stdin: \{err}")
        }
      @ops.decode_utf8(bytes) catch {
        _ => raise Usage("edit spec on stdin is not valid UTF-8")
      }
    }
    File(path) => {
      let bytes = @fs.read_file(path[:]).binary() catch {
        err => raise Usage("failed to read spec file \"\{path}\": \{err}")
      }
      @ops.decode_utf8(bytes) catch {
        _ => raise Usage("edit spec file \"\{path}\" is not valid UTF-8")
      }
    }
  }
}

///|
async fn write_file_atomic(
  path : String,
  content : String,
) -> Unit raise ExitWith {
  let tmp_path = "\{path}.loomark.tmp.\{@env.now()}"
  let bytes = @utf8.encode(content[:])
  try {
    @fs.write_file(
      tmp_path[:],
      bytes,
      create_mode=@fs.CreateMode::CreateOrTruncate,
      permission=0o644,
    )
    @fs.rename(tmp_path[:], path[:], replace=true)
  } catch {
    err => {
      @fs.remove(tmp_path[:], allow_missing=true) catch {
        _ => ()
      }
      raise Usage("failed to write file \"\{path}\": \{err}")
    }
  }
}

///|
async fn write_stdout(text : String) -> Unit raise ExitWith {
  @stdio.stdout.write(text) catch {
    err => raise Usage("failed to write stdout: \{err}")
  }
}

///|
async fn load_snapshot(
  input : @args.InputSource,
  format : @args.RenderFormat,
) -> @ops.Snapshot raise ExitWith {
  let bytes = read_input_bytes(input)
  @ops.Snapshot::from_bytes(bytes) catch {
    refusal => raise Refusal(refusal, format)
  }
}

///|
async fn run_read(request : @args.ReadRequest) -> Unit raise ExitWith {
  match request {
    Raw(input~, scope~) => {
      let snapshot = load_snapshot(input, Json)
      let entry = snapshot.read_scope(scope) catch {
        refusal => raise Refusal(refusal, Json)
      }
      write_stdout(entry.content)
    }
    Outline(input~, format~) => {
      let snapshot = load_snapshot(input, format)
      let out = match format {
        Json => outline_to_json(snapshot).stringify() + "\n"
        Text => format_outline_text(snapshot)
      }
      write_stdout(out)
    }
    Scopes(input~, scopes~, format~) => {
      let snapshot = load_snapshot(input, format)
      let entries : Array[@ops.ScopeContent] = []
      for id in scopes {
        let entry = snapshot.read_scope(id) catch {
          refusal => raise Refusal(refusal, format)
        }
        entries.push(entry)
      }
      let builder = StringBuilder()
      for i in 0..<entries.length() {
        let entry = entries[i]
        match format {
          Json => {
            builder.write_string(
              scope_content_to_json(snapshot.source_hash(), entry).stringify(),
            )
            builder.write_char('\n')
          }
          Text => {
            if i > 0 {
              builder.write_char('\n')
            }
            builder.write_string(entry.content)
            if !entry.content.has_suffix("\n"[:]) {
              builder.write_char('\n')
            }
          }
        }
      }
      write_stdout(builder.to_string())
    }
  }
}

///|
async fn run_edit(
  input : @args.InputSource,
  spec : @args.SpecSource,
  dry_run : Bool,
  format : @args.RenderFormat,
) -> Unit raise ExitWith {
  let raw_spec = read_spec_string(spec)
  let request = parse_edit_spec(raw_spec) catch {
    @args.CliError(msg) => raise Usage(msg)
  }
  let snapshot = load_snapshot(input, format)
  let outcome = snapshot.apply_edit(request) catch {
    refusal => raise Refusal(refusal, format)
  }
  if !dry_run && input is File(path) {
    write_file_atomic(path, outcome.source)
  }
  let out = match (format, input) {
    (Json, Stdin) =>
      outcome_to_json(outcome, dry_run~, include_content=true).stringify() +
      "\n"
    (Json, File(_)) =>
      outcome_to_json(outcome, dry_run~, include_content=false).stringify() +
      "\n"
    (Text, Stdin) => outcome.source
    (Text, File(_)) => {
      let mode = if dry_run { "ok (dry-run)" } else { "ok" }
      let scope_str = match outcome.target_scope {
        Some(id) => " target_scope=\{id.as_str()}"
        None => ""
      }
      "\{mode} source_hash=\{outcome.source_hash.as_str()}\{scope_str}\n"
    }
  }
  write_stdout(out)
}

///|
async fn run_account(
  command : async (@account.CredentialsFile) -> Json,
) -> Unit raise ExitWith {
  let file = @account.CredentialsFile::located(
    xdg_config_home=@env.get_env_var("XDG_CONFIG_HOME"),
    home=@env.get_env_var("HOME"),
  )
  guard file is Some(file) else { raise AccountFailure(NoCredentialsFolder) }
  let answer = command(file) catch {
    @account.Failed(problem) => raise AccountFailure(problem)
    error => raise Usage("account command failed: \{error}")
  }
  write_stdout(answer.stringify() + "\n")
}

///|
async fn run(cli_args : ArrayView[String]) -> Unit raise ExitWith {
  let cmd = @args.parse_args(cli_args) catch {
    @args.CliError(msg) => raise Usage(msg)
  }
  match cmd {
    Help => write_stdout(@args.help_text())
    Version => write_stdout(@args.version_text() + "\n")
    Read(request) => run_read(request)
    Edit(input~, spec~, dry_run~, format~) =>
      run_edit(input, spec, dry_run, format)
    Login(server~) => run_account(file => @account.login(server, file))
    Logout => run_account(@account.logout)
    Whoami => run_account(@account.whoami)
  }
}

///|
async fn main {
  let raw_args = @env.args()
  let cli_args : ArrayView[String] = if raw_args.length() > 1 {
    raw_args[1:]
  } else {
    []
  }
  run(cli_args) catch {
    Refusal(refusal, format) => {
      let out = match format {
        Text => format_refusal_text(refusal)
        Json => refusal_to_json(refusal).stringify() + "\n"
      }
      @stdio.stdout.write(out) catch {
        _ => ()
      }
      @env.exit(2)
    }
    AccountFailure(problem) => {
      let answer : Json = {
        "status": "failed",
        "error": Json::object(problem.to_json_object()),
      }
      @stdio.stdout.write(answer.stringify() + "\n") catch {
        _ => ()
      }
      @env.exit(1)
    }
    Usage(msg) => {
      @stdio.stderr.write("error: \{msg}\n") catch {
        _ => ()
      }
      @env.exit(1)
    }
  }
}
