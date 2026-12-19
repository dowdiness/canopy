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
priv suberror CodecError {
  Invalid
}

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
  (
    {
      "document_id": Json(document.id().value()),
      "text": Json(document.text()),
      "changed_at": Json(document.changed_at().value()),
    } : Json).stringify()
}

///|
fn decode_document(storage_key : String, encoded : String) -> Document? {
  try {
    guard storage_key.strip_prefix(SOURCE_KEY_PREFIX) is Some(identity) &&
      !identity.is_empty() else {
      raise Invalid
    }
    guard @json.parse(encoded) is Object(f) &&
      f.length() == 3 &&
      f
      is {
        "document_id": String(id),
        "text": String(text),
        "changed_at": Number(t, ..),
        ..
      } &&
      identity.equal_to_string(id) else {
      raise Invalid
    }
    Some(Document::create(DocumentId::parse(id), text, ChangeTime::parse(t)))
  } catch {
    _ => None
  }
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
fn decode_text(i : Double, texts : Array[String]) -> String raise {
  guard i >= 0.0 && i < texts.length().to_double() && @double.floor(i) == i else {
    raise Invalid
  }
  texts[i.to_int()]
}

///|
fn encode_remote(remote : RemoteDocument, texts : Array[String]) -> Json {
  match remote {
    Missing => { "kind": "missing" }
    Present(rev, c) =>
      {
        "kind": "present",
        "revision": Json(rev.value()),
        "text": Json(intern_text(texts, c.text())),
        "changed_at": Json(c.changed_at().value()),
      }
    Deleted(rev) => { "kind": "deleted", "revision": Json(rev.value()) }
  }
}

///|
fn decode_remote(value : Json, texts : Array[String]) -> RemoteDocument raise {
  guard value is Object(f) else { raise Invalid }
  match f {
    { "kind": "missing", .. } if f.length() == 1 => Missing
    {
      "kind": "present",
      "revision": Number(r, ..),
      "text": Number(t, ..),
      "changed_at": Number(at, ..),
      ..
    } if f.length() == 4 =>
      Present(
        SavedRevision::parse(r),
        Content(decode_text(t, texts), ChangeTime::parse(at)),
      )
    { "kind": "deleted", "revision": Number(r, ..), .. } if f.length() == 2 =>
      Deleted(SavedRevision::parse(r))
    _ => raise Invalid
  }
}

///|
fn encode_operation(op : PendingOperation, texts : Array[String]) -> Json {
  match op.content {
    Save(c) =>
      {
        "operation_id": Json(op.operation_id.value()),
        "base_revision": Json(op.base_revision),
        "kind": "save",
        "text": Json(intern_text(texts, c.text())),
        "changed_at": Json(c.changed_at().value()),
      }
    Delete =>
      {
        "operation_id": Json(op.operation_id.value()),
        "base_revision": Json(op.base_revision),
        "kind": "delete",
      }
  }
}

///|
fn decode_operation(
  value : Json,
  texts : Array[String],
) -> PendingOperation raise {
  guard value is Object(f) else { raise Invalid }
  match f {
    {
      "operation_id": String(op_id),
      "base_revision": Number(base_revision, ..),
      "kind": "save",
      "text": Number(t, ..),
      "changed_at": Number(at, ..),
      ..
    } if f.length() == 5 &&
      base_revision >= 0.0 &&
      base_revision <= 9007199254740990.0 &&
      @double.floor(base_revision) == base_revision =>
      {
        operation_id: OperationId::parse(op_id),
        base_revision,
        content: Save(Content(decode_text(t, texts), ChangeTime::parse(at))),
      }
    {
      "operation_id": String(op_id),
      "base_revision": Number(base_revision, ..),
      "kind": "delete",
      ..
    } if f.length() == 3 &&
      base_revision >= 0.0 &&
      base_revision <= 9007199254740990.0 &&
      @double.floor(base_revision) == base_revision =>
      {
        operation_id: OperationId::parse(op_id),
        base_revision,
        content: Delete,
      }
    _ => raise Invalid
  }
}

///|
fn encode_state(state : ReplicaState, texts : Array[String]) -> Json {
  match state {
    Live(v) =>
      {
        "kind": "live",
        "current": Json(intern_text(texts, v.document.text())),
        "changed_at": Json(v.document.changed_at().value()),
        "baseline": encode_remote(v.baseline.remote(), texts),
        "phase": match v.phase {
          Ready => { "kind": "ready" }
          Sending(op) =>
            { "kind": "sending", "operation": encode_operation(op, texts) }
          Available(r) =>
            { "kind": "available", "remote": encode_remote(r, texts) }
          Diverged(r) =>
            { "kind": "diverged", "remote": encode_remote(r, texts) }
        },
      }
    Deleting(v) =>
      {
        "kind": "deleting",
        "current": Json(intern_text(texts, v.document.text())),
        "changed_at": Json(v.document.changed_at().value()),
        "baseline": encode_remote(v.baseline.remote(), texts),
        "phase": match v.phase {
          DeletionPhase::Ready => { "kind": "ready" }
          ResolvingSave(op) =>
            {
              "kind": "resolving_save",
              "operation": encode_operation(op, texts),
            }
          DeletionPhase::Sending(op) =>
            { "kind": "sending", "operation": encode_operation(op, texts) }
        },
      }
    Tombstone(rev) => { "kind": "tombstone", "revision": Json(rev.value()) }
  }
}

///|
fn encode_replica(replica : DocumentReplica) -> String {
  let texts : Array[String] = []
  let state = encode_state(replica.state, texts)
  let header = (
    {
      "account_id": Json(replica.account.value()),
      "document_id": Json(replica.document_id.value()),
      "generation": Json(replica.generation),
      "state": state,
      "recovery_document_id": replica.recovery.map_or(Json::null(), r => {
        Json(r.id().value())
      }),
      "text_lengths": Json::array(texts.map(t => Json(t.length()))),
    } : Json).stringify()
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
  value : Json,
  encoded : String,
  start : Int32,
) -> Array[String] raise {
  guard value is Array(lens) && lens.length() <= 4 else { raise Invalid }
  let texts : Array[String] = []
  let mut cursor = start
  for v in lens {
    guard v is Number(n, ..) &&
      n >= 0.0 &&
      n <= (encoded.length() - cursor).to_double() &&
      @double.floor(n) == n else {
      raise Invalid
    }
    let end = cursor + n.to_int()
    let text = encoded[cursor:end].to_owned()
    guard texts.iter().all(x => x != text) else { raise Invalid }
    texts.push(text)
    cursor = end
  }
  guard cursor == encoded.length() else { raise Invalid }
  texts
}

///|
fn decode_state(
  value : Json,
  texts : Array[String],
  doc_id : DocumentId,
) -> ReplicaState raise {
  guard value is Object(f) else { raise Invalid }
  match f {
    { "kind": "tombstone", "revision": Number(r, ..), .. } if f.length() == 2 =>
      Tombstone(SavedRevision::parse(r))
    {
      "kind": String("live" | "deleting" as kind),
      "current": Number(cur, ..),
      "changed_at": Number(at, ..),
      "baseline": baseline_json,
      "phase": Object(pf),
      ..
    } if f.length() == 5 => {
      let text = decode_text(cur, texts)
      let document = Document::create(doc_id, text, ChangeTime::parse(at))
      let baseline : LiveBaseline = match decode_remote(baseline_json, texts) {
        Missing => Unpublished
        Present(rev, c) => Saved(rev, c)
        Deleted(_) => raise Invalid
      }
      if kind == "live" {
        let phase : LivePhase = match pf {
          { "kind": "ready", .. } if pf.length() == 1 => Ready
          { "kind": "sending", "operation": op_json, .. } if pf.length() == 2 => {
            let op = decode_operation(op_json, texts)
            guard op.base_revision == baseline.revision() &&
              op.content is Save(_) else {
              raise Invalid
            }
            LivePhase::Sending(op)
          }
          { "kind": "available", "remote": r_json, .. } if pf.length() == 2 => {
            let r = decode_remote(r_json, texts)
            guard r.revision() > baseline.revision() && baseline.same_text(text) else {
              raise Invalid
            }
            Available(r)
          }
          { "kind": "diverged", "remote": r_json, .. } if pf.length() == 2 => {
            let r = decode_remote(r_json, texts)
            guard r.revision() > baseline.revision() &&
              !baseline.same_text(text) &&
              !r.same_present_text(text) else {
              raise Invalid
            }
            Diverged(r)
          }
          _ => raise Invalid
        }
        Live({ document, baseline, phase, })
      } else {
        let phase : DeletionPhase = match pf {
          { "kind": "ready", .. } if pf.length() == 1 && baseline is Saved(_, _) =>
            DeletionPhase::Ready
          { "kind": "resolving_save", "operation": op_json, .. } if pf.length() ==
            2 => {
            let op = decode_operation(op_json, texts)
            guard op.base_revision == baseline.revision() &&
              op.content is Save(_) else {
              raise Invalid
            }
            ResolvingSave(op)
          }
          { "kind": "sending", "operation": op_json, .. } if pf.length() == 2 &&
            baseline is Saved(_, _) => {
            let op = decode_operation(op_json, texts)
            guard op.base_revision == baseline.revision() &&
              op.content is Delete else {
              raise Invalid
            }
            DeletionPhase::Sending(op)
          }
          _ => raise Invalid
        }
        Deleting({ document, baseline, phase, })
      }
    }
    _ => raise Invalid
  }
}

///|
fn decode_replica(storage_key : String, encoded : String) -> DocumentReplica? {
  try {
    guard storage_key.has_prefix(REPLICA_KEY_PREFIX) else { raise Invalid }
    guard decode_header_length(encoded) is Some((len, start)) &&
      len <= encoded.length() - start else {
      raise Invalid
    }
    let payload_start = start + len
    guard @json.parse(encoded[start:payload_start].to_owned()) is Object(f) &&
      f.length() == 6 &&
      f
      is {
        "account_id": String(acc_raw),
        "document_id": String(doc_raw),
        "generation": Number(gen, ..),
        "state": state_json,
        "recovery_document_id": recovery_json,
        "text_lengths": lengths_json,
        ..
      } else {
      raise Invalid
    }
    let texts = decode_texts(lengths_json, encoded, payload_start)
    let doc_id = DocumentId::parse(doc_raw)
    let state = decode_state(state_json, texts, doc_id)
    let recovery = match recovery_json {
      Null => None
      String(v) => Some(recovery_identity(doc_id, DocumentId::parse(v)))
      _ => raise Invalid
    }
    let acc = AccountId::parse(acc_raw)
    guard replica_key(acc, doc_id) == storage_key else { raise Invalid }
    Some(replica_from_storage(acc, doc_id, gen, state, recovery))
  } catch {
    _ => None
  }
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
  guard value is Object(f) else { return value }
  let u = f.copy()
  u["changed_at"] = 0
  Json::object(u)
}

///|
fn upgrade_record(old_version : Int32, key : String, value : String) -> String? {
  guard old_version < 2 else { return None }
  try {
    if key.has_prefix(SOURCE_KEY_PREFIX) {
      guard @json.parse(value) is Object(f) &&
        f.length() == 2 &&
        f is { "document_id": _, "text": _, .. } else {
        raise Invalid
      }
      Some(at_epoch(Json::object(f)).stringify())
    } else if key.has_prefix(REPLICA_KEY_PREFIX) {
      guard decode_header_length(value) is Some((len, start)) &&
        len <= value.length() - start &&
        @json.parse(value[start:start + len].to_owned()) is Object(f) &&
        f is { "state": state, .. } else {
        raise Invalid
      }
      let u = f.copy()
      u["state"] = match state {
        Object(sf) if sf is { "kind": "live" | "deleting", .. } => {
          let su = sf.copy()
          su["changed_at"] = 0
          if sf.get("baseline") is Some({ "kind": "present", .. } as b) {
            su["baseline"] = at_epoch(b)
          }
          if sf.get("phase") is Some(Object(pf)) {
            let pu = pf.copy()
            if pf.get("remote") is Some({ "kind": "present", .. } as r) {
              pu["remote"] = at_epoch(r)
            }
            if pf.get("operation") is Some({ "kind": "save", .. } as op) {
              pu["operation"] = at_epoch(op)
            }
            su["phase"] = Json::object(pu)
          }
          Json::object(su)
        }
        _ => state
      }
      let next = Json::object(u).stringify()
      Some(
        "\{REPLICA_FRAME_PREFIX}\{next.length()}\n\{next}\{value[start + len:].to_owned()}",
      )
    } else {
      None
    }
  } catch {
    _ => None
  }
}
