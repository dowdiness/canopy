///|
fn scope_to_json(scope : Scope) -> Json {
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
  match scope.title {
    Some(title) => obj["title"] = Json::string(title)
    None => ()
  }
  obj["lines"] = Json::array([
    Json::number(scope.lines.start.to_double()),
    Json::number(scope.lines.end.to_double()),
  ])
  Json::object(obj)
}

///|
pub fn DiagnosticItem::to_json(self : DiagnosticItem) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["code"] = Json::string(self.code)
  obj["message"] = Json::string(self.message)
  obj["line"] = Json::number(self.line.to_double())
  obj["column"] = Json::number(self.column.to_double())
  Json::object(obj)
}

///|
pub fn Snapshot::outline_json(self : Snapshot) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["source_hash"] = Json::string(self.source_hash)
  obj["scopes"] = Json::array(self.scopes.iter().map(scope_to_json).collect())
  obj["diagnostics"] = Json::array(
    self.diagnostics.iter().map(d => d.to_json()).collect(),
  )
  Json::object(obj)
}

///|
pub fn Snapshot::scope_content_json(
  self : Snapshot,
  id : ScopeId,
) -> Result[Json, EditRefusal] {
  match self.scope(id) {
    None => Err(UnknownScope(scope=id))
    Some(scope) => {
      let obj : Map[String, Json] = Map([])
      obj["source_hash"] = Json::string(self.source_hash)
      obj["scope"] = scope_to_json(scope)
      obj["content"] = Json::string(
        self.source[scope.span_start:scope.span_end].to_owned(),
      )
      Ok(Json::object(obj))
    }
  }
}

///|
pub fn EditOutcome::to_json(
  self : EditOutcome,
  dry_run? : Bool = false,
  include_content? : Bool = false,
) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["status"] = Json::string("ok")
  if dry_run {
    obj["dry_run"] = Json::boolean(true)
  }
  obj["source_hash"] = Json::string(self.source_hash)
  if include_content {
    obj["content"] = Json::string(self.source)
  }
  match self.target_scope {
    Some(scope_id) => obj["target_scope"] = Json::string(scope_id.0)
    None => ()
  }
  obj["diagnostics"] = Json::array(
    self.diagnostics.iter().map(d => d.to_json()).collect(),
  )
  Json::object(obj)
}

///|
pub fn EditRefusal::to_json(self : EditRefusal) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["status"] = Json::string("refused")
  match self {
    StaleSource(expected_hash~, actual_hash~) => {
      obj["code"] = Json::string("stale_source")
      obj["expected_hash"] = Json::string(expected_hash)
      obj["actual_hash"] = Json::string(actual_hash)
    }
    UnknownScope(scope~) => {
      obj["code"] = Json::string("unknown_scope")
      obj["scope"] = Json::string(scope.0)
    }
    NoMatch(scope~) => {
      obj["code"] = Json::string("no_match")
      obj["scope"] = Json::string(scope.0)
    }
    MultipleMatches(scope~, lines~) => {
      obj["code"] = Json::string("multiple_matches")
      obj["scope"] = Json::string(scope.0)
      obj["lines"] = Json::array(
        lines.iter().map(l => Json::number(l.to_double())).collect(),
      )
    }
    InvalidEncoding(reason~) => {
      obj["code"] = Json::string("invalid_encoding")
      obj["reason"] = Json::string(reason)
    }
    OuterStructureChanged(reason~, line~) => {
      obj["code"] = Json::string("outer_structure_changed")
      obj["reason"] = Json::string(reason)
      obj["line"] = Json::number(line.to_double())
    }
    NewDiagnostics(diagnostics~) => {
      obj["code"] = Json::string("new_diagnostics")
      obj["diagnostics"] = Json::array(
        diagnostics.iter().map(d => d.to_json()).collect(),
      )
    }
  }
  Json::object(obj)
}

///|
pub fn parse_edit_request_json(
  raw : String,
  intent_override? : String? = None,
) -> Result[EditRequest, String] {
  let parsed = @json.parse(raw[:]) catch {
    err => return Err("invalid JSON spec: \{err}")
  }
  guard parsed is Object(obj) else {
    return Err("edit spec must be a JSON object")
  }
  let expected_hash = match obj.get("expected_hash") {
    Some(String(s)) if !s.is_empty() => s
    _ => return Err("edit spec requires non-empty string field \"expected_hash\"")
  }
  let scope = match obj.get("scope") {
    Some(String(s)) if !s.is_empty() => ScopeId(s)
    _ => return Err("edit spec requires non-empty string field \"scope\"")
  }
  let spec_intent = match obj.get("intent") {
    Some(String(s)) => Some(s)
    Some(Null) | None => None
    Some(_) => return Err("edit spec field \"intent\" must be a string")
  }
  let intent = match intent_override {
    Some(s) => Some(s)
    None => spec_intent
  }
  let has_content = obj.contains("content")
  let has_old = obj.contains("old")
  let has_new = obj.contains("new")
  if has_content && (has_old || has_new) {
    return Err(
      "edit spec cannot combine \"content\" with \"old\"/\"new\"",
    )
  }
  let op = if has_content {
    match obj.get("content") {
      Some(String(content)) => Replace(scope~, content~)
      _ => return Err("edit spec field \"content\" must be a string")
    }
  } else if has_old || has_new {
    let old = match obj.get("old") {
      Some(String(s)) => s
      _ => return Err("edit spec requires string field \"old\"")
    }
    if old.is_empty() {
      return Err("edit spec field \"old\" must be non-empty")
    }
    let new_ = match obj.get("new") {
      Some(String(s)) => s
      _ => return Err("edit spec requires string field \"new\"")
    }
    ReplaceExact(scope~, old~, new=new_)
  } else {
    return Err(
      "edit spec requires either \"content\" or both \"old\" and \"new\"",
    )
  }
  Ok({ expected_hash, op, intent })
}
