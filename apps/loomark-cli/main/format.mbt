///|
fn scope_to_json(scope : @ops.Scope, content? : String) -> Json {
  let lines : Json = [scope.lines.start, scope.lines.end]
  let json : Map[String, Json] = { "id": scope.id.as_str(), "lines": lines }
  match scope.kind {
    Document => json["kind"] = "document"
    Preamble => json["kind"] = "preamble"
    Section(depth~, title~) => {
      json["kind"] = "section"
      json["depth"] = Json(depth)
      json["title"] = Json(title)
    }
  }
  if content is Some(content) {
    json["content"] = Json(content)
  }
  Json::object(json)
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
/// The scopes of a document, each with its text when it was asked for by ID.
fn document_to_json(
  snapshot : @ops.Snapshot,
  scopes : Array[Json],
) -> Map[String, Json] {
  {
    "source_hash": snapshot.source_hash().as_str(),
    "scopes": Json::array(scopes),
    "diagnostics": snapshot
    .diagnostics()
    .iter()
    .map(diagnostic_to_json)
    .collect(),
  }
}

///|
fn outcome_to_json(
  outcome : @ops.EditOutcome,
  dry_run~ : Bool,
  include_content~ : Bool,
) -> Map[String, Json] {
  let obj : Map[String, Json] = Map([])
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
  obj
}

///|
/// Why a document could not be read or edited as asked.
fn explain_refusal(refusal : @ops.EditRefusal) -> Map[String, Json] {
  match refusal {
    StaleSource(expected_hash~, actual_hash~) =>
      {
        "code": "stale_source",
        "retryable": false,
        "next": "the document changed: read it again and edit what it says now",
        "expected_hash": expected_hash.as_str(),
        "actual_hash": actual_hash.as_str(),
      }
    UnknownScope(scope~) =>
      {
        "code": "unknown_scope",
        "retryable": false,
        "next": "read the document without --scope and use one of its scope ids",
        "scope": scope.as_str(),
      }
    NoMatch(scope~) =>
      {
        "code": "no_match",
        "retryable": false,
        "next": "read the scope and copy `old` exactly from its content",
        "scope": scope.as_str(),
      }
    MultipleMatches(scope~, lines~) =>
      {
        "code": "multiple_matches",
        "retryable": false,
        "next": "make `old` longer, so that it occurs once",
        "scope": scope.as_str(),
        "lines": lines.iter().collect(),
      }
    InvalidEncoding(reason~) =>
      {
        "code": "invalid_encoding",
        "retryable": false,
        "next": "save the text as UTF-8",
        "detail": reason,
      }
    OuterStructureChanged(reason~, line~) =>
      {
        "code": "outer_structure_changed",
        "retryable": false,
        "next": "keep the change inside its scope, or edit the scope around it",
        "detail": reason,
        "line": line,
      }
    NewDiagnostics(diagnostics~) =>
      {
        "code": "new_diagnostics",
        "retryable": false,
        "next": "correct the new text where the diagnostics point",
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
fn format_list_text(found : Map[String, Json]) -> String {
  let lines = []
  if found.get("documents") is Some(Array(documents)) {
    for document in documents {
      let field = name => {
        if document is Object(fields) && fields.get(name) is Some(String(text)) {
          text
        } else {
          ""
        }
      }
      let line = [field("state"), field("path"), field("title")]
        .iter()
        .filter(text => text != "")
        .collect()
        .join("  ")
      lines.push("\{line}\n")
    }
  }
  lines.join("")
}
