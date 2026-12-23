///|
async fn read_input_bytes(input : @args.InputSource) -> Result[Bytes, String] {
  match input {
    Stdin =>
      try Ok(@stdio.stdin.read_all().binary()) catch {
        err => Err("failed to read stdin: \{err}")
      }
    File(path) =>
      try Ok(@fs.read_file(path[:]).binary()) catch {
        err => Err("failed to read file \"\{path}\": \{err}")
      }
  }
}

///|
async fn read_spec_string(spec : @args.SpecSource) -> Result[String, String] {
  match spec {
    Inline(raw) => Ok(raw)
    Stdin => {
      let bytes = try @stdio.stdin.read_all().binary() catch {
        err => return Err("failed to read spec from stdin: \{err}")
      }
      match @ops.decode_utf8(bytes) {
        Ok(text) => Ok(text)
        Err(_) => Err("edit spec on stdin is not valid UTF-8")
      }
    }
    File(path) => {
      let bytes = try @fs.read_file(path[:]).binary() catch {
        err => return Err("failed to read spec file \"\{path}\": \{err}")
      }
      match @ops.decode_utf8(bytes) {
        Ok(text) => Ok(text)
        Err(_) => Err("edit spec file \"\{path}\" is not valid UTF-8")
      }
    }
  }
}

///|
async fn write_file_atomic(
  path : String,
  content : String,
) -> Result[Unit, String] {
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
    Ok(())
  } catch {
    err => {
      @fs.remove(tmp_path[:], allow_missing=true) catch {
        _ => ()
      }
      Err("failed to write file \"\{path}\": \{err}")
    }
  }
}

///|
fn format_outline_text(snapshot : @ops.Snapshot) -> String {
  let lines : Array[String] = []
  lines.push("source_hash: \{snapshot.source_hash()}")
  for scope in snapshot.scopes() {
    let kind_str = match scope.kind {
      Document => "document"
      Preamble => "preamble"
      Section(depth~) => "h\{depth}"
    }
    let title_part = match scope.title {
      Some(t) => " \{t}"
      None => ""
    }
    lines.push(
      "  \{scope.id.0}  \{kind_str}  L\{scope.lines.start}-\{scope.lines.end}\{title_part}",
    )
  }
  let diags = snapshot.diagnostics()
  if !diags.is_empty() {
    lines.push("diagnostics:")
    for d in diags {
      lines.push("  L\{d.line}:\{d.column} [\{d.code}] \{d.message}")
    }
  }
  lines.join("\n") + "\n"
}

///|
fn format_refusal_text(refusal : @ops.EditRefusal) -> String {
  match refusal {
    StaleSource(expected_hash~, actual_hash~) =>
      "refused [stale_source]: expected \{expected_hash}, actual \{actual_hash}\n"
    UnknownScope(scope~) =>
      "refused [unknown_scope]: unknown scope \"\{scope.0}\"\n"
    NoMatch(scope~) =>
      "refused [no_match]: target text not found in scope \"\{scope.0}\"\n"
    MultipleMatches(scope~, lines~) => {
      let line_list = lines.iter().map(l => l.to_string()).collect().join(", ")
      "refused [multiple_matches]: multiple matches in scope \"\{scope.0}\" at lines \{line_list}\n"
    }
    InvalidEncoding(reason~) =>
      "refused [invalid_encoding]: \{reason}\n"
    OuterStructureChanged(reason~, line~) =>
      "refused [outer_structure_changed]: \{reason} (line \{line})\n"
    NewDiagnostics(diagnostics~) => {
      let lines : Array[String] = ["refused [new_diagnostics]:"]
      for d in diagnostics {
        lines.push("  L\{d.line}:\{d.column} [\{d.code}] \{d.message}")
      }
      lines.join("\n") + "\n"
    }
  }
}

///|
async fn emit_refusal(
  refusal : @ops.EditRefusal,
  format : @args.OutputFormat,
) -> Unit {
  let out = match format {
    Json => refusal.to_json().stringify() + "\n"
    Text => format_refusal_text(refusal)
  }
  @stdio.stdout.write(out) catch {
    _ => ()
  }
  @env.exit(2)
}

///|
async fn emit_error(message : String) -> Unit {
  @stdio.stderr.write("error: \{message}\n") catch {
    _ => ()
  }
  @env.exit(1)
}

///|
async fn run_read(
  input : @args.InputSource,
  scopes : ReadOnlyArray[@ops.ScopeId],
  raw : Bool,
  format : @args.OutputFormat,
) -> Unit {
  let bytes = match read_input_bytes(input) {
    Ok(b) => b
    Err(msg) => return emit_error(msg)
  }
  let snapshot = match @ops.Snapshot::from_bytes(bytes) {
    Ok(s) => s
    Err(refusal) => return emit_refusal(refusal, format)
  }
  if raw {
    let target_id = if scopes.is_empty() {
      @ops.ScopeId("doc")
    } else {
      scopes[0]
    }
    match snapshot.read_scope(target_id) {
      Ok(content) =>
        @stdio.stdout.write(content) catch {
          err => return emit_error("failed to write stdout: \{err}")
        }
      Err(refusal) => return emit_refusal(refusal, format)
    }
    return
  }
  if scopes.is_empty() {
    let out = match format {
      Json => snapshot.outline_json().stringify() + "\n"
      Text => format_outline_text(snapshot)
    }
    @stdio.stdout.write(out) catch {
      err => return emit_error("failed to write stdout: \{err}")
    }
    return
  }
  let entries : Array[(Json, String)] = []
  for id in scopes {
    match snapshot.scope_content_json(id) {
      Ok(json) => {
        let content = snapshot.read_scope(id).unwrap()
        entries.push((json, content))
      }
      Err(refusal) => return emit_refusal(refusal, format)
    }
  }
  let builder = StringBuilder()
  for i in 0..<entries.length() {
    let (json, content) = entries[i]
    match format {
      Json => {
        builder.write_string(json.stringify())
        builder.write_char('\n')
      }
      Text => {
        if i > 0 {
          builder.write_string("\n")
        }
        builder.write_string(content)
        if !content.has_suffix("\n"[:]) {
          builder.write_char('\n')
        }
      }
    }
  }
  @stdio.stdout.write(builder.to_string()) catch {
    err => return emit_error("failed to write stdout: \{err}")
  }
}

///|
async fn run_edit(
  input : @args.InputSource,
  spec : @args.SpecSource,
  dry_run : Bool,
  intent : String?,
  format : @args.OutputFormat,
) -> Unit {
  let raw_spec = match read_spec_string(spec) {
    Ok(s) => s
    Err(msg) => return emit_error(msg)
  }
  let request = match
    @ops.parse_edit_request_json(raw_spec, intent_override=intent) {
    Ok(r) => r
    Err(msg) => return emit_error(msg)
  }
  let bytes = match read_input_bytes(input) {
    Ok(b) => b
    Err(msg) => return emit_error(msg)
  }
  let snapshot = match @ops.Snapshot::from_bytes(bytes) {
    Ok(s) => s
    Err(refusal) => return emit_refusal(refusal, format)
  }
  let outcome = match snapshot.apply_edit(request) {
    Ok(o) => o
    Err(refusal) => return emit_refusal(refusal, format)
  }
  if !dry_run {
    match input {
      File(path) =>
        match write_file_atomic(path, outcome.source) {
          Ok(_) => ()
          Err(msg) => return emit_error(msg)
        }
      Stdin => ()
    }
  }
  let include_content = input is Stdin
  let out = match format {
    Json =>
      outcome.to_json(dry_run~, include_content~).stringify() + "\n"
    Text => {
      let mode = if dry_run { "ok (dry-run)" } else { "ok" }
      let scope_str = match outcome.target_scope {
        Some(id) => " target_scope=\{id.0}"
        None => ""
      }
      "\{mode} source_hash=\{outcome.source_hash}\{scope_str}\n"
    }
  }
  @stdio.stdout.write(out) catch {
    err => return emit_error("failed to write stdout: \{err}")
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
  match @args.parse_args(cli_args) {
    Err(msg) => emit_error(msg)
    Ok(Help) =>
      @stdio.stdout.write(@args.help_text()) catch {
        err => emit_error("failed to write stdout: \{err}")
      }
    Ok(Version) =>
      @stdio.stdout.write(@args.version_text() + "\n") catch {
        err => emit_error("failed to write stdout: \{err}")
      }
    Ok(Read(input~, scopes~, raw~, format~)) =>
      run_read(input, scopes, raw, format)
    Ok(Edit(input~, spec~, dry_run~, intent~, format~)) =>
      run_edit(input, spec, dry_run, intent, format)
  }
}
