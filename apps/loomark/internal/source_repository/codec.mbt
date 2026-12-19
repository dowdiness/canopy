///|
const DATABASE_NAME : String = "loomark"

///|
const DATABASE_VERSION : Int32 = 2

///|
const STORE_NAME : String = "documents"

///|
const SOURCE_KEY_PREFIX : String = "source/v1/"

///|
const EDITING_DOCUMENT_KEY : String = "editing-document"

///|
const REPLICA_KEY_PREFIX : String = "replica/"

///|
const REPLICA_FRAME_PREFIX : String = "loomark-replica\n"

///|
fn source_key(document_id : DocumentId) -> String {
  SOURCE_KEY_PREFIX + document_id.value()
}

///|
fn replica_key(account : AccountId, document_id : DocumentId) -> String {
  let id = account.value()
  "\{REPLICA_KEY_PREFIX}\{id.length()}/\{id}/\{document_id.value()}"
}

///|
fn encode_document(document : Document) -> String {
  Json::object({
    "document_id": Json(document.id().value()),
    "text": Json(document.text()),
    "changed_at": Json(document.changed_at().value()),
  }).stringify()
}

///|
fn decode_change_time(value : Json?) -> ChangeTime? {
  guard value is Some(Json::Number(t, ..)) else { return None }
  Some(ChangeTime::parse(t)) catch {
    _ => None
  }
}

///|
fn decode_revision(value : Json?) -> SavedRevision? {
  guard value is Some(Json::Number(r, ..)) else { return None }
  Some(SavedRevision::parse(r)) catch {
    _ => None
  }
}

///|
fn decode_document(storage_key : String, encoded : String) -> Document? {
  guard storage_key.strip_prefix(SOURCE_KEY_PREFIX) is Some(identity) &&
    !identity.is_empty() else {
    return None
  }
  let v = @json.parse(encoded) catch { _ => return None }
  guard v is Json::Object(f) &&
    f.length() == 3 &&
    f.get("document_id") is Some(Json::String(id)) &&
    f.get("text") is Some(Json::String(text)) &&
    decode_change_time(f.get("changed_at")) is Some(changed_at) &&
    identity.equal_to_string(id) else {
    return None
  }
  let id = DocumentId::parse(id) catch { _ => return None }
  Some(Document::create(id, text, changed_at))
}

///|
fn intern_text(texts : Array[String], text : String) -> Int32 {
  match texts.exact_view().search_by(x => x == text) {
    Some(i) => i
    None => {
      texts.push(text)
      texts.length() - 1
    }
  }
}

///|
fn decode_text(value : Json?, texts : Array[String]) -> String? {
  guard value is Some(Json::Number(i, ..)) &&
    i >= 0.0 &&
    i < texts.length().to_double() &&
    @double.floor(i) == i else {
    return None
  }
  Some(texts[i.to_int()])
}

///|
fn encode_remote(remote : RemoteDocument, texts : Array[String]) -> Json {
  match remote {
    Missing => Json::object({ "kind": "missing" })
    Present(rev, c) =>
      Json::object({
        "kind": "present",
        "revision": rev.value(),
        "text": intern_text(texts, c.text()),
        "changed_at": c.changed_at().value(),
      })
    Deleted(rev) => Json::object({ "kind": "deleted", "revision": rev.value() })
  }
}

///|
fn decode_remote(value : Json?, texts : Array[String]) -> RemoteDocument? {
  guard value is Some(Json::Object(f)) else { return None }
  match (f.get("kind"), f.length()) {
    (Some(Json::String("missing")), 1) => Some(RemoteDocument::Missing)
    (Some(Json::String("present")), 4) => {
      guard decode_revision(f.get("revision")) is Some(rev) &&
        decode_text(f.get("text"), texts) is Some(text) &&
        decode_change_time(f.get("changed_at")) is Some(at) else {
        return None
      }
      Some(RemoteDocument::Present(rev, Content(text, at)))
    }
    (Some(Json::String("deleted")), 2) =>
      decode_revision(f.get("revision")).map(r => RemoteDocument::Deleted(r))
    _ => None
  }
}

///|
fn encode_operation(op : PendingOperation, texts : Array[String]) -> Json {
  let f : Map[String, Json] = {
    "operation_id": op.operation_id.value(),
    "base_revision": op.base_revision,
  }
  match op.content {
    Save(c) => {
      f["kind"] = "save"
      f["text"] = Json(intern_text(texts, c.text()))
      f["changed_at"] = Json(c.changed_at().value())
    }
    Delete => f["kind"] = "delete"
  }
  Json::object(f)
}

///|
fn decode_operation(value : Json?, texts : Array[String]) -> PendingOperation? {
  guard value is Some(Json::Object(f)) &&
    f.get("operation_id") is Some(Json::String(op_id)) &&
    f.get("base_revision") is Some(Json::Number(base_revision, ..)) &&
    base_revision >= 0.0 &&
    base_revision <= 9007199254740990.0 &&
    @double.floor(base_revision) == base_revision else {
    return None
  }
  let operation_id = OperationId::parse(op_id) catch { _ => return None }
  match (f.get("kind"), f.length()) {
    (Some(Json::String("save")), 5) =>
      match
        (
          decode_text(f.get("text"), texts),
          decode_change_time(f.get("changed_at")),
        ) {
        (Some(text), Some(at)) =>
          Some({
            operation_id,
            base_revision,
            content: Save(Content(text, at)),
          })
        _ => None
      }
    (Some(Json::String("delete")), 3) =>
      Some({ operation_id, base_revision, content: Delete, })
    _ => None
  }
}

///|
fn encode_state(state : ReplicaState, texts : Array[String]) -> Json {
  match state {
    Live(v) =>
      Json::object({
        "kind": "live",
        "current": intern_text(texts, v.document.text()),
        "changed_at": v.document.changed_at().value(),
        "baseline": encode_remote(v.baseline.remote(), texts),
        "phase": match v.phase {
          Ready => Json::object({ "kind": "ready" })
          Sending(op) =>
            Json::object({
              "kind": "sending",
              "operation": encode_operation(op, texts),
            })
          Available(r) =>
            Json::object({
              "kind": "available",
              "remote": encode_remote(r, texts),
            })
          Diverged(r) =>
            Json::object({
              "kind": "diverged",
              "remote": encode_remote(r, texts),
            })
        },
      })
    Deleting(v) =>
      Json::object({
        "kind": "deleting",
        "current": intern_text(texts, v.document.text()),
        "changed_at": v.document.changed_at().value(),
        "baseline": encode_remote(v.baseline.remote(), texts),
        "phase": match v.phase {
          DeletionPhase::Ready => Json::object({ "kind": "ready" })
          ResolvingSave(op) =>
            Json::object({
              "kind": "resolving_save",
              "operation": encode_operation(op, texts),
            })
          Sending(op) =>
            Json::object({
              "kind": "sending",
              "operation": encode_operation(op, texts),
            })
        },
      })
    Tombstone(rev) =>
      Json::object({ "kind": "tombstone", "revision": rev.value() })
  }
}

///|
fn encode_replica(replica : DocumentReplica) -> String {
  let texts : Array[String] = []
  let state = encode_state(replica.state, texts)
  let header = Json::object({
    "account_id": replica.account.value(),
    "document_id": replica.document_id.value(),
    "generation": replica.generation,
    "state": state,
    "recovery_document_id": replica.recovery.map_or(Json::null(), r => {
      Json(r.id().value())
    }),
    "text_lengths": Json::array(texts.map(t => Json(t.length()))),
  }).stringify()
  let out = StringBuilder()
  out
  ..write_string(REPLICA_FRAME_PREFIX)
  ..write_string(header.length().to_string())
  ..write_char('\n')
  .write_string(header)
  for t in texts {
    out.write_string(t)
  }
  out.to_string()
}

///|
fn decode_header_length(encoded : String) -> (Int32, Int32)? {
  guard encoded.has_prefix(REPLICA_FRAME_PREFIX) else { return None }
  let start = REPLICA_FRAME_PREFIX.length()
  let mut cursor = start
  let mut length = 0
  while cursor < encoded.length() && encoded[cursor] != '\n' {
    guard encoded[cursor] is ('0'..<='9') else { return None }
    let d = encoded[cursor].to_int() - '0'.to_int()
    guard length <= (encoded.length() - d) / 10 else { return None }
    length = length * 10 + d
    cursor += 1
  }
  guard cursor > start &&
    cursor < encoded.length() &&
    encoded[cursor] == '\n' &&
    (cursor == start + 1 || encoded[start] != '0') else {
    return None
  }
  Some((length, cursor + 1))
}

///|
fn decode_texts(
  value : Json?,
  encoded : String,
  start : Int32,
) -> Array[String]? {
  guard value is Some(Json::Array(lens)) && lens.length() <= 4 else {
    return None
  }
  let texts : Array[String] = []
  let mut cursor = start
  for v in lens {
    guard v is Json::Number(n, ..) &&
      n >= 0.0 &&
      n <= (encoded.length() - cursor).to_double() &&
      @double.floor(n) == n else {
      return None
    }
    let end = cursor + n.to_int()
    let text = encoded[cursor:end].to_owned()
    guard texts.iter().all(x => x != text) else { return None }
    texts.push(text)
    cursor = end
  }
  if cursor == encoded.length() {
    Some(texts)
  } else {
    None
  }
}

///|
fn decode_baseline(value : Json?, texts : Array[String]) -> LiveBaseline? {
  match decode_remote(value, texts) {
    Some(RemoteDocument::Missing) => Some(Unpublished)
    Some(RemoteDocument::Present(rev, c)) => Some(Saved(rev, c))
    _ => None
  }
}

///|
fn decode_state(
  value : Json?,
  texts : Array[String],
  doc_id : DocumentId,
) -> ReplicaState? {
  guard value is Some(Json::Object(f)) else { return None }
  match (f.get("kind"), f.length()) {
    (Some(Json::String("tombstone")), 2) =>
      decode_revision(f.get("revision")).map(r => ReplicaState::Tombstone(r))
    (Some(Json::String("live" | "deleting" as kind)), 5) => {
      guard decode_text(f.get("current"), texts) is Some(text) &&
        decode_change_time(f.get("changed_at")) is Some(at) &&
        decode_baseline(f.get("baseline"), texts) is Some(baseline) &&
        f.get("phase") is Some(Json::Object(pf)) else {
        return None
      }
      let document = Document::create(doc_id, text, at)
      if kind == "live" {
        let phase : LivePhase? = match (pf.get("kind"), pf.length()) {
          (Some(Json::String("ready")), 1) => Some(Ready)
          (Some(Json::String("sending")), 2) =>
            match decode_operation(pf.get("operation"), texts) {
              Some(op) if op.base_revision == baseline.revision() &&
                op.content is PendingContent::Save(_) => Some(Sending(op))
              _ => None
            }
          (Some(Json::String("available")), 2) =>
            match decode_remote(pf.get("remote"), texts) {
              Some(r) if r.revision() > baseline.revision() &&
                baseline.same_text(text) => Some(Available(r))
              _ => None
            }
          (Some(Json::String("diverged")), 2) =>
            match decode_remote(pf.get("remote"), texts) {
              Some(r) if r.revision() > baseline.revision() &&
                !baseline.same_text(text) &&
                !r.same_present_text(text) => Some(Diverged(r))
              _ => None
            }
          _ => None
        }
        phase.map(p => ReplicaState::Live({ document, baseline, phase: p, }))
      } else {
        let phase : DeletionPhase? = match (pf.get("kind"), pf.length()) {
          (Some(Json::String("ready")), 1) if baseline is Saved(_, _) =>
            Some(DeletionPhase::Ready)
          (Some(Json::String("resolving_save")), 2) =>
            match decode_operation(pf.get("operation"), texts) {
              Some(op) if op.base_revision == baseline.revision() &&
                op.content is PendingContent::Save(_) => Some(ResolvingSave(op))
              _ => None
            }
          (Some(Json::String("sending")), 2) if baseline is Saved(_, _) =>
            match decode_operation(pf.get("operation"), texts) {
              Some(op) if op.base_revision == baseline.revision() &&
                op.content is PendingContent::Delete => Some(Sending(op))
              _ => None
            }
          _ => None
        }
        phase.map(p => ReplicaState::Deleting({ document, baseline, phase: p, }))
      }
    }
    _ => None
  }
}

///|
fn decode_replica(storage_key : String, encoded : String) -> DocumentReplica? {
  guard storage_key.strip_prefix(REPLICA_KEY_PREFIX) is Some(_) &&
    decode_header_length(encoded) is Some((len, start)) &&
    len <= encoded.length() - start else {
    return None
  }
  let payload_start = start + len
  let header = @json.parse(encoded[start:payload_start].to_owned()) catch {
    _ => return None
  }
  guard header is Json::Object(f) &&
    f.length() == 6 &&
    decode_texts(f.get("text_lengths"), encoded, payload_start) is Some(texts) &&
    f.get("account_id") is Some(Json::String(acc_raw)) &&
    f.get("document_id") is Some(Json::String(doc_raw)) &&
    f.get("generation") is Some(Json::Number(gen, ..)) else {
    return None
  }
  let doc_id = DocumentId::parse(doc_raw) catch { _ => return None }
  guard decode_state(f.get("state"), texts, doc_id) is Some(state) else {
    return None
  }
  let recovery = match f.get("recovery_document_id") {
    Some(Json::Null) => None
    Some(Json::String(v)) => {
      let rid = DocumentId::parse(v) catch { _ => return None }
      Some(recovery_identity(doc_id, rid) catch { _ => return None })
    }
    _ => return None
  }
  let acc = AccountId::parse(acc_raw) catch { _ => return None }
  guard replica_key(acc, doc_id) == storage_key else { return None }
  Some(
    replica_from_storage(acc, doc_id, gen, state, recovery) catch {
      _ => return None
    },
  )
}

///|
extern "js" fn ffi_upgrade_storage(
  name : String,
  version : Int32,
  store_name : String,
  rewrite : (Int32, String, String, (String) -> Unit) -> Unit,
) -> @js_async.Promise[Bool] =
  #| (name, version, storeName, rewrite) => new Promise(resolve => {
  #|   let open;
  #|   try { open = indexedDB.open(name, version); } catch { resolve(false); return; }
  #|   open.onupgradeneeded = event => {
  #|     const db = open.result, tx = open.transaction;
  #|     if (!db.objectStoreNames.contains(storeName)) { db.createObjectStore(storeName); return; }
  #|     const req = tx.objectStore(storeName).openCursor();
  #|     req.onsuccess = () => {
  #|       const c = req.result;
  #|       if (!c) return;
  #|       try {
  #|         if (typeof c.key === "string" && typeof c.value === "string") {
  #|           let next = null;
  #|           rewrite(event.oldVersion, c.key, c.value, v => { next = v; });
  #|           if (next !== null) c.update(next);
  #|         }
  #|         c.continue();
  #|       } catch { tx.abort(); }
  #|     };
  #|   };
  #|   open.onsuccess = () => { open.result.close(); resolve(true); };
  #|   open.onerror = () => resolve(false);
  #| })

///|
fn upgrade_storage() -> @js_async.Promise[Bool] {
  ffi_upgrade_storage(DATABASE_NAME, DATABASE_VERSION, STORE_NAME, (
    old_version,
    key,
    value,
    replace,
  ) => {
    if upgrade_record(old_version, key, value) is Some(next) {
      replace(next)
    }
  })
}

///|
fn at_epoch(value : Json) -> Json {
  guard value is Json::Object(f) else { return value }
  let u = f.copy()
  u["changed_at"] = 0
  Json::object(u)
}

///|
fn json_kind(value : Json) -> String {
  if value is Json::Object(f) && f.get("kind") is Some(Json::String(k)) {
    k
  } else {
    ""
  }
}

///|
fn upgrade_record(old_version : Int32, key : String, value : String) -> String? {
  guard old_version < 2 else { return None }
  if key.has_prefix(SOURCE_KEY_PREFIX) {
    let json = @json.parse(value) catch { _ => return None }
    guard json is Json::Object(f) &&
      f.length() == 2 &&
      f.contains("document_id") &&
      f.contains("text") else {
      return None
    }
    Some(at_epoch(json).stringify())
  } else if key.has_prefix(REPLICA_KEY_PREFIX) {
    guard decode_header_length(value) is Some((len, start)) &&
      len <= value.length() - start else {
      return None
    }
    let header = @json.parse(value[start:start + len].to_owned()) catch {
      _ => return None
    }
    guard header is Json::Object(f) && f.get("state") is Some(state) else {
      return None
    }
    let u = f.copy()
    u["state"] = if state is Json::Object(sf) &&
      sf.get("kind") is Some(Json::String("live" | "deleting")) {
      let su = sf.copy()
      su["changed_at"] = 0
      if sf.get("baseline") is Some(b) && json_kind(b) == "present" {
        su["baseline"] = at_epoch(b)
      }
      if sf.get("phase") is Some(Json::Object(pf)) {
        let pu = pf.copy()
        if pf.get("remote") is Some(r) && json_kind(r) == "present" {
          pu["remote"] = at_epoch(r)
        }
        if pf.get("operation") is Some(op) && json_kind(op) == "save" {
          pu["operation"] = at_epoch(op)
        }
        su["phase"] = Json::object(pu)
      }
      Json::object(su)
    } else {
      state
    }
    let next = Json::object(u).stringify()
    Some(
      "\{REPLICA_FRAME_PREFIX}\{next.length()}\n\{next}\{value[start + len:].to_owned()}",
    )
  } else {
    None
  }
}
