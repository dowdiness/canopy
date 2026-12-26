///|
extern "js" fn ffi_random_uuid() -> String =
  #| () => globalThis.crypto.randomUUID()

///|
extern "js" fn ffi_now_ms() -> Double =
  #| () => Date.now()

///|
pub fn browser_ids() -> @core.IdGen {
  {
    document_id: () => {
      @protocol.DocumentId::parse(ffi_random_uuid()) catch {
        _ => abort("crypto.randomUUID returned invalid UUID")
      }
    },
    operation_id: () => {
      @protocol.OperationId::parse(ffi_random_uuid()) catch {
        _ => abort("crypto.randomUUID returned invalid UUID")
      }
    },
  }
}

///|
pub fn now_change_time() -> @protocol.ChangeTime {
  @protocol.ChangeTime::parse(ffi_now_ms()) catch {
    _ => abort("Date.now() returned invalid ChangeTime")
  }
}
