///|
let next_jsx_source_identity : Ref[Int32] = { val: 0, }

///|
fn allocate_jsx_source_id() -> @diagnostic.SourceId {
  let identity = next_jsx_source_identity.val
  next_jsx_source_identity.val = identity + 1
  @diagnostic.SourceId("canopy-jsx-ffi:" + identity.to_string())
}
