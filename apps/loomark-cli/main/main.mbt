///|
priv suberror ExitWith {
  Usage(String)
  Refusal(@ops.EditRefusal, @args.OutputFormat)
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
async fn run_read(
  input : @args.InputSource,
  scopes : ReadOnlyArray[@ops.ScopeId],
  format : @args.OutputFormat,
) -> Unit raise ExitWith {
  let bytes = read_input_bytes(input)
  let snapshot = @ops.Snapshot::from_bytes(bytes) catch {
    refusal => raise Refusal(refusal, format)
  }
  match format {
    Raw => {
      let id = if scopes.is_empty() { @ops.ScopeId("doc") } else { scopes[0] }
      let content = snapshot.read_scope(id) catch {
        refusal => raise Refusal(refusal, format)
      }
      write_stdout(content)
    }
    Json | Text if scopes.is_empty() => {
      let out = match format {
        Json => outline_to_json(snapshot).stringify() + "\n"
        Text => format_outline_text(snapshot)
        Raw => ""
      }
      write_stdout(out)
    }
    Json | Text => {
      let entries : Array[(@ops.Scope, String)] = []
      for id in scopes {
        let content = snapshot.read_scope(id) catch {
          refusal => raise Refusal(refusal, format)
        }
        entries.push((snapshot.scope(id).unwrap(), content))
      }
      let builder = StringBuilder()
      for i in 0..<entries.length() {
        let (scope, content) = entries[i]
        match format {
          Json => {
            builder.write_string(
              scope_content_to_json(snapshot.source_hash(), scope, content).stringify(),
            )
            builder.write_char('\n')
          }
          Text => {
            if i > 0 {
              builder.write_char('\n')
            }
            builder.write_string(content)
            if !content.has_suffix("\n"[:]) {
              builder.write_char('\n')
            }
          }
          Raw => ()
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
  format : @args.OutputFormat,
) -> Unit raise ExitWith {
  let raw_spec = read_spec_string(spec)
  let request = parse_edit_spec(raw_spec) catch {
    @args.CliError(msg) => raise Usage(msg)
  }
  let bytes = read_input_bytes(input)
  let snapshot = @ops.Snapshot::from_bytes(bytes) catch {
    refusal => raise Refusal(refusal, format)
  }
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
        Some(id) => " target_scope=\{id.0}"
        None => ""
      }
      "\{mode} source_hash=\{outcome.source_hash}\{scope_str}\n"
    }
    (Raw, _) => outcome.source
  }
  write_stdout(out)
}

///|
async fn run(cli_args : ArrayView[String]) -> Unit raise ExitWith {
  let cmd = @args.parse_args(cli_args) catch {
    @args.CliError(msg) => raise Usage(msg)
  }
  match cmd {
    Help => write_stdout(@args.help_text())
    Version => write_stdout(@args.version_text() + "\n")
    Read(input~, scopes~, format~) => run_read(input, scopes, format)
    Edit(input~, spec~, dry_run~, format~) =>
      run_edit(input, spec, dry_run, format)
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
        Json | Raw => refusal_to_json(refusal).stringify() + "\n"
      }
      @stdio.stdout.write(out) catch {
        _ => ()
      }
      @env.exit(2)
    }
    Usage(msg) => {
      @stdio.stderr.write("error: \{msg}\n") catch {
        _ => ()
      }
      @env.exit(1)
    }
  }
}
