///|
/// Every command that could not do what was asked explains itself with the same
/// members: `code` for programs, `retryable`, and `next` for whoever continues.
priv suberror Failed {
  Failed(Map[String, Json])
}

///|
/// What a command prints.
priv enum Output {
  /// Exactly this text.
  Shown(String)
  /// What the command found out or did, also when it could not finish.
  Found(Map[String, Json], error~ : Map[String, Json]?)
}

///|
async fn read_text(source : @args.InputSource) -> String {
  let path = match source {
    Stdin => "-"
    File(path) => path
  }
  let bytes = try {
    match source {
      Stdin => @stdio.stdin.read_all().binary()
      File(path) => @fs.read_file(path).binary()
    }
  } catch {
    error =>
      raise Failed({
        "code": "unreadable_input",
        "retryable": false,
        "next": "check that the file exists and may be read",
        "path": path,
        "detail": @debug.to_string(error),
      })
  }
  @ops.decode_utf8(bytes) catch {
    refusal => {
      let explanation = explain_refusal(refusal)
      explanation["path"] = Json(path)
      raise Failed(explanation)
    }
  }
}

///|
async fn read_edit_request(spec : @args.SpecSource) -> @ops.EditRequest {
  let text = match spec {
    Inline(text) => text
    From(source) => read_text(source)
  }
  parse_edit_spec(text) catch {
    @args.CliError(message) =>
      raise Failed({
        "code": "invalid_spec",
        "retryable": false,
        "next": "correct the edit spec: `loomark --help` shows examples",
        "detail": message,
      })
  }
}

///|
async fn run_read(
  input : @args.InputSource,
  scopes : ReadOnlyArray[@ops.ScopeId],
  format : @args.RenderFormat,
) -> Output {
  let snapshot = @ops.Snapshot::parse(read_text(input))
  let chosen = scopes.map(id => snapshot.read_scope(id)) catch {
    refusal => raise Failed(explain_refusal(refusal))
  }
  match format {
    Json => {
      let shown = if scopes.is_empty() {
        snapshot.scopes().iter().map(scope => scope_to_json(scope)).collect()
      } else {
        chosen
        .iter()
        .map(entry => scope_to_json(entry.scope, content=entry.content))
        .collect()
      }
      Found(document_to_json(snapshot, shown), error=None)
    }
    Text =>
      match chosen {
        // The text exactly, so that it can be written to a file.
        [entry, ..] => Shown(entry.content)
        [] => Shown(format_outline_text(snapshot))
      }
  }
}

///|
async fn run_edit(
  input : @args.InputSource,
  spec : @args.SpecSource,
  dry_run : Bool,
  format : @args.RenderFormat,
) -> Output {
  let request = read_edit_request(spec)
  let snapshot = @ops.Snapshot::parse(read_text(input))
  let outcome = snapshot.apply_edit(request) catch {
    refusal => raise Failed(explain_refusal(refusal))
  }
  if !dry_run && input is File(path) {
    @files.rewrite(path, outcome.source) catch {
      error =>
        raise Failed({
          "code": "file_not_saved",
          "retryable": false,
          "next": "the file is unchanged: remove the cause in `detail`, then run the command again",
          "path": path,
          "detail": @debug.to_string(error),
        })
    }
  }
  match (format, input) {
    (Json, _) =>
      Found(
        outcome_to_json(outcome, dry_run~, include_content=input is Stdin),
        error=None,
      )
    (Text, Stdin) => Shown(outcome.source)
    (Text, File(_)) => {
      let mode = if dry_run { "ok (dry-run)" } else { "ok" }
      let scope_str = match outcome.target_scope {
        Some(id) => " target_scope=\{id.as_str()}"
        None => ""
      }
      Shown("\{mode} source_hash=\{outcome.source_hash.as_str()}\{scope_str}\n")
    }
  }
}

///|
async fn run_account(
  command : async (@account.CredentialsFile) -> Map[String, Json],
) -> Output {
  let file = @account.CredentialsFile::located(
    xdg_config_home=@env.get_env_var("XDG_CONFIG_HOME"),
    home=@env.get_env_var("HOME"),
  )
  let found = try {
    guard file is Some(file) else { raise @account.Failed(NoCredentialsFolder) }
    command(file)
  } catch {
    @account.Failed(problem) => raise Failed(problem.explain())
    error => raise error
  }
  Found(found, error=None)
}

///|
async fn run(arguments : ArrayView[String]) -> Output {
  let command = @args.parse_args(arguments) catch {
    @args.CliError(message) =>
      raise Failed({
        "code": "invalid_arguments",
        "retryable": false,
        "next": "correct the command: `loomark --help` shows how it is used",
        "detail": message,
      })
  }
  match command {
    Help => Shown(@args.help_text())
    Version => Shown(@args.version_text() + "\n")
    Read(input~, scopes~, format~) => run_read(input, scopes, format)
    Edit(input~, spec~, dry_run~, format~) =>
      run_edit(input, spec, dry_run, format)
    Login(server~) => run_account(file => @account.login(server, file))
    Logout => run_account(@account.logout)
    Whoami => run_account(@account.whoami)
  }
}

///|
/// What to print, and the exit status that goes with it.
async fn answer(arguments : ArrayView[String]) -> (String, Int32) {
  let output = run(arguments) catch {
    Failed(error) => Found({}, error=Some(error))
    error =>
      Found(
        {},
        error=Some({
          "code": "unexpected",
          "retryable": false,
          "next": "report this as a defect of loomark",
          "detail": @debug.to_string(error),
        }),
      )
  }
  output.print()
}

///|
/// The status and the exit status always say the same.
fn Output::print(self : Output) -> (String, Int32) {
  let (found, error) = match self {
    Shown(text) => return (text, 0)
    Found(found, error~) => (found, error)
  }
  let (status, exit_code) = if error is Some(_) {
    ("failed", 1)
  } else if found.contains("attention") {
    ("attention", 2)
  } else {
    ("ok", 0)
  }
  let result : Map[String, Json] = { "status": Json(status) }
  result.merge_in_place(found)
  if error is Some(error) {
    result["error"] = Json::object(error)
  }
  (Json::object(result).stringify() + "\n", exit_code)
}

///|
async fn main {
  let (output, exit_code) = answer(@env.args()[1:])
  @stdio.stdout.write(output) catch {
    _ => @env.exit(1)
  }
  if exit_code != 0 {
    @env.exit(exit_code)
  }
}
