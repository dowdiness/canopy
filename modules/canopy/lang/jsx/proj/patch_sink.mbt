///| PatchSink trait and zero-overhead HeadlessSink for native/headless sessions.

///|
pub(all) suberror SinkError {
  SinkApplyFailed(String)
}

///|
pub(open) trait PatchSink {
  fn apply(Self, PatchBatch, remount~ : Bool) -> Unit raise SinkError
}

///|
/// Zero-overhead no-op sink for headless sessions.
/// `SessionEngine` already maintains and validates its `DryRunModel` on every
/// commit, so headless callers inspect `engine.dry_run_model()` directly
/// without applying `DryRunModel` twice.
struct HeadlessSink {}

///|
pub fn HeadlessSink::HeadlessSink() -> HeadlessSink {
  HeadlessSink::{ }
}

///|
pub impl PatchSink for HeadlessSink with fn apply(_self, _batch, remount~) {
  ignore(remount)
}
