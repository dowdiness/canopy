///|
extern "js" fn ffi_try_random_uuid() -> String =
  #| () => {
  #|   try {
  #|     return typeof globalThis.crypto?.randomUUID === "function"
  #|       ? globalThis.crypto.randomUUID()
  #|       : "";
  #|   } catch {
  #|     return "";
  #|   }
  #| }

///|
extern "js" fn ffi_now_ms() -> Double =
  #| () => Date.now()

///|
pub fn browser_ids() -> @core.IdGen {
  {
    document_id: () => {
      @protocol.DocumentId::parse(ffi_try_random_uuid()) catch {
        _ => abort("crypto.randomUUID returned invalid UUID")
      }
    },
    operation_id: () => {
      @protocol.OperationId::parse(ffi_try_random_uuid()) catch {
        _ => abort("crypto.randomUUID returned invalid UUID")
      }
    },
  }
}

///|
pub fn fresh_document_id() -> @protocol.DocumentId? {
  let raw = ffi_try_random_uuid()
  guard !raw.is_empty() else { return None }
  Some(@protocol.DocumentId::parse(raw)) catch {
    _ => None
  }
}

///|
pub fn now_change_time() -> @protocol.ChangeTime {
  @protocol.ChangeTime::parse(ffi_now_ms()) catch {
    _ => abort("Date.now() returned invalid ChangeTime")
  }
}
