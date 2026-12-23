///|
fn scope_to_json(scope : @ops.Scope) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["id"] = Json::string(scope.id.as_str())
  match scope.kind {
    Document => obj["kind"] = Json::string("document")
    Preamble => obj["kind"] = Json::string("preamble")
    Section(depth~, title~) => {
      obj["kind"] = Json::string("section")
      obj["depth"] = Json::number(depth.to_double())
      obj["title"] = Json::string(title)
    }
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
    "source_hash": snapshot.source_hash().as_str(),
    "scopes": snapshot.scopes().iter().map(scope_to_json).collect(),
    "diagnostics": snapshot
    .diagnostics()
    .iter()
    .map(diagnostic_to_json)
    .collect(),
  }
}

///|
fn scope_content_to_json(
  source_hash : @ops.SourceHash,
  entry : @ops.ScopeContent,
) -> Json {
  {
    "source_hash": source_hash.as_str(),
    "scope": scope_to_json(entry.scope),
    "content": entry.content,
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
  obj["source_hash"] = Json::string(outcome.source_hash.as_str())
  if outcome.target_scope is Some(id) {
    obj["target_scope"] = Json::string(id.as_str())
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
        "expected_hash": expected_hash.as_str(),
        "actual_hash": actual_hash.as_str(),
      }
    UnknownScope(scope~) =>
      { "status": "refused", "code": "unknown_scope", "scope": scope.as_str() }
    NoMatch(scope~) =>
      { "status": "refused", "code": "no_match", "scope": scope.as_str() }
    MultipleMatches(scope~, lines~) =>
      {
        "status": "refused",
        "code": "multiple_matches",
        "scope": scope.as_str(),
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
  guard parsed is Object(fields) else {
    raise @args.CliError("edit spec must be a JSON object")
  }
  for key, _ in fields {
    match key {
      "expected_hash" | "scope" | "content" | "old" | "new" => ()
      _ => raise @args.CliError("unknown field \"\{key}\" in edit spec")
    }
  }
  guard fields.get("expected_hash") is Some(String(raw_hash)) &&
    @ops.SourceHash::parse(raw_hash) is Some(expected_hash) else {
    raise @args.CliError(
      "edit spec field \"expected_hash\" must be a non-empty string",
    )
  }
  guard fields.get("scope") is Some(String(raw_scope)) &&
    @ops.ScopeId::parse(raw_scope) is Some(scope) else {
    raise @args.CliError("edit spec field \"scope\" must be a non-empty string")
  }
  let op : @ops.EditOp = match
    (fields.get("content"), fields.get("old"), fields.get("new")) {
    (Some(_), Some(_), _) | (Some(_), _, Some(_)) =>
      raise @args.CliError(
        "edit spec cannot combine \"content\" with \"old\"/\"new\"",
      )
    (Some(String(content)), None, None) => Replace(scope~, content~)
    (None, Some(String(raw_old)), Some(String(new_))) => {
      guard @ops.MatchPattern::parse(raw_old) is Some(old) else {
        raise @args.CliError(
          "edit spec field \"old\" must be a non-empty string",
        )
      }
      ReplaceExact(scope~, old~, new=new_)
    }
    _ =>
      raise @args.CliError(
        "edit spec requires either \"content\" (string) or both \"old\" and \"new\" (strings)",
      )
  }
  { expected_hash, op, }
}

///|
fn format_outline_text(snapshot : @ops.Snapshot) -> String {
  let lines : Array[String] = [
    "source_hash: \{snapshot.source_hash().as_str()}",
  ]
  for scope in snapshot.scopes() {
    let summary = match scope.kind {
      Document => "document"
      Preamble => "preamble"
      Section(depth~, title~) => "h\{depth} \{title}"
    }
    lines.push(
      "  \{scope.id.as_str()}  L\{scope.lines.start}-\{scope.lines.end}  \{summary}",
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
      "refused [stale_source]: expected \{expected_hash.as_str()}, actual \{actual_hash.as_str()}\n"
    UnknownScope(scope~) =>
      "refused [unknown_scope]: unknown scope \"\{scope.as_str()}\"\n"
    NoMatch(scope~) =>
      "refused [no_match]: target text not found in scope \"\{scope.as_str()}\"\n"
    MultipleMatches(scope~, lines~) => {
      let line_list = lines.iter().map(l => l.to_string()).collect().join(", ")
      "refused [multiple_matches]: multiple matches in scope \"\{scope.as_str()}\" at lines \{line_list}\n"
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
