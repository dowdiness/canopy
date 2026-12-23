///|
fn scope_to_json(scope : @ops.Scope) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["id"] = Json::string(scope.id.0)
  match scope.kind {
    Document => obj["kind"] = Json::string("document")
    Preamble => obj["kind"] = Json::string("preamble")
    Section(depth~) => {
      obj["kind"] = Json::string("section")
      obj["depth"] = Json::number(depth.to_double())
    }
  }
  if scope.title is Some(title) {
    obj["title"] = Json::string(title)
  }
  obj["lines"] = [
    Json::number(scope.lines.start.to_double()),
    Json::number(scope.lines.end.to_double()),
  ]
  Json::object(obj)
}

///|
fn diagnostic_to_json(diag : @ops.DiagnosticItem) -> Json {
  {
    "code": diag.code,
    "message": diag.message,
    "line": diag.line,
    "column": diag.column,
  }
}

///|
fn outline_to_json(snapshot : @ops.Snapshot) -> Json {
  {
    "source_hash": snapshot.source_hash(),
    "scopes": snapshot.scopes().iter().map(scope_to_json).collect(),
    "diagnostics": snapshot.diagnostics().iter().map(diagnostic_to_json).collect(),
  }
}

///|
fn scope_content_to_json(
  source_hash : String,
  scope : @ops.Scope,
  content : String,
) -> Json {
  {
    "source_hash": source_hash,
    "scope": scope_to_json(scope),
    "content": content,
  }
}

///|
fn outcome_to_json(
  outcome : @ops.EditOutcome,
  dry_run~ : Bool,
  include_content~ : Bool,
) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["status"] = Json::string("ok")
  if dry_run {
    obj["dry_run"] = Json::boolean(true)
  }
  obj["source_hash"] = Json::string(outcome.source_hash)
  if outcome.target_scope is Some(id) {
    obj["target_scope"] = Json::string(id.0)
  }
  if include_content {
    obj["content"] = Json::string(outcome.source)
  }
  obj["diagnostics"] = Json::array(
    outcome.diagnostics.iter().map(diagnostic_to_json).collect(),
  )
  Json::object(obj)
}

///|
fn refusal_to_json(refusal : @ops.EditRefusal) -> Json {
  match refusal {
    StaleSource(expected_hash~, actual_hash~) =>
      {
        "status": "refused",
        "code": "stale_source",
        "expected_hash": expected_hash,
        "actual_hash": actual_hash,
      }
    UnknownScope(scope~) =>
      { "status": "refused", "code": "unknown_scope", "scope": scope.0 }
    EmptyMatchPattern(scope~) =>
      { "status": "refused", "code": "empty_match_pattern", "scope": scope.0 }
    NoMatch(scope~) =>
      { "status": "refused", "code": "no_match", "scope": scope.0 }
    MultipleMatches(scope~, lines~) =>
      {
        "status": "refused",
        "code": "multiple_matches",
        "scope": scope.0,
        "lines": lines.iter().collect(),
      }
    InvalidEncoding(reason~) =>
      { "status": "refused", "code": "invalid_encoding", "reason": reason }
    OuterStructureChanged(reason~, line~) =>
      {
        "status": "refused",
        "code": "outer_structure_changed",
        "reason": reason,
        "line": line,
      }
    NewDiagnostics(diagnostics~) =>
      {
        "status": "refused",
        "code": "new_diagnostics",
        "diagnostics": diagnostics.iter().map(diagnostic_to_json).collect(),
      }
  }
}

///|
fn parse_edit_spec(raw : String) -> @ops.EditRequest raise @args.CliError {
  let parsed = @json.parse(raw[:], reject_duplicate_keys=true) catch {
    err => raise @args.CliError("invalid JSON spec: \{err}")
  }
  match parsed {
    {
      "expected_hash": String(expected_hash),
      "scope": String(scope),
      "content": String(content),
      "old": _,
      ..
    }
    | {
      "expected_hash": String(expected_hash),
      "scope": String(scope),
      "content": String(content),
      "new": _,
      ..
    } => {
      ignore((expected_hash, scope, content))
      raise @args.CliError(
        "edit spec cannot combine \"content\" with \"old\"/\"new\"",
      )
    }
    {
      "expected_hash": String(expected_hash),
      "scope": String(scope),
      "content": String(content),
      ..
    } if !expected_hash.is_empty() && !scope.is_empty() =>
      { expected_hash, op: Replace(scope=@ops.ScopeId(scope), content~) }
    {
      "expected_hash": String(expected_hash),
      "scope": String(scope),
      "old": String(old),
      "new": String(new_),
      ..
    } if !expected_hash.is_empty() && !scope.is_empty() => {
      if old.is_empty() {
        raise @args.CliError("edit spec field \"old\" must be non-empty")
      }
      {
        expected_hash,
        op: ReplaceExact(scope=@ops.ScopeId(scope), old~, new=new_),
      }
    }
    _ =>
      raise @args.CliError(
        "edit spec requires non-empty \"expected_hash\", \"scope\", and either \"content\" or \"old\"+\"new\"",
      )
  }
}

///|
fn format_outline_text(snapshot : @ops.Snapshot) -> String {
  let lines : Array[String] = ["source_hash: \{snapshot.source_hash()}"]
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
    EmptyMatchPattern(scope~) =>
      "refused [empty_match_pattern]: empty match pattern for scope \"\{scope.0}\"\n"
    NoMatch(scope~) =>
      "refused [no_match]: target text not found in scope \"\{scope.0}\"\n"
    MultipleMatches(scope~, lines~) => {
      let line_list = lines.iter().map(l => l.to_string()).collect().join(", ")
      "refused [multiple_matches]: multiple matches in scope \"\{scope.0}\" at lines \{line_list}\n"
    }
    InvalidEncoding(reason~) => "refused [invalid_encoding]: \{reason}\n"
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
