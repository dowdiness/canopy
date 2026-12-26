///|
fn test_ids() -> IdGen {
  let doc_seq = Ref(1)
  let op_seq = Ref(1)
  fn pad12(n : Int32) -> String {
    let raw = n.to_string()
    let buf = StringBuilder()
    for _ in 0..<(12 - raw.length()) {
      buf.write_char('0')
    }
    buf.write_string(raw)
    buf.to_string()
  }
  {
    document_id: () => {
      let n = doc_seq.val
      doc_seq.val = n + 1
      DocumentId::parse("10000000-0000-4000-8000-" + pad12(n)) catch {
        _ => abort("invalid test doc uuid")
      }
    },
    operation_id: () => {
      let n = op_seq.val
      op_seq.val = n + 1
      OperationId::parse("20000000-0000-4000-8000-" + pad12(n)) catch {
        _ => abort("invalid test op uuid")
      }
    },
  }
}

///|
fn test_id(suffix : String) -> DocumentId {
  DocumentId::parse("11111111-1111-4111-8111-11111111111" + suffix) catch {
    _ => abort("invalid test uuid")
  }
}

///|
fn test_account(name : String) -> AccountId {
  AccountId::parse(name) catch {
    _ => abort("invalid account")
  }
}

///|
fn test_time(ms : Double) -> ChangeTime {
  ChangeTime::parse(ms) catch {
    _ => abort("invalid time")
  }
}

///|
fn test_rev(n : Double) -> SavedRevision {
  SavedRevision::parse(n) catch {
    _ => abort("invalid rev")
  }
}
