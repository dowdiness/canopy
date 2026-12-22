///|
struct RemoteAdmissionBenchmarkFixture {
  source : @text.Editor
  target : SyncEditor[@probe.TestExpr]
  incoming : @text.SyncMessage
}

///|
fn benchmark_edit(
  editor : @text.Editor,
  start : Int32,
  end : Int32,
  text : String,
) -> Unit raise Failure {
  guard editor.edit(editor.version(), { start, end, text, }, undo=NoHistory)
    is Applied(_) else {
    fail("benchmark command failed")
  }
}

///|
fn remote_admission_benchmark_fixture(
  history_operations : Int32,
  visible_utf16_units : Int32,
  fixture_id : String,
) -> RemoteAdmissionBenchmarkFixture raise Failure {
  guard history_operations >= visible_utf16_units else {
    fail("visible length exceeds resident history")
  }
  let hidden_operations = history_operations - visible_utf16_units
  guard hidden_operations % 2 == 0 else {
    fail("hidden benchmark history must be insert/delete pairs")
  }
  let source = try! @text.Editor(fixture_id + "-source")
  let target = try! @probe.new_test_editor(fixture_id + "-target")
  if visible_utf16_units > 0 {
    benchmark_edit(source, 0, 0, "x".repeat(visible_utf16_units))
  }
  for _ in 0..<(hidden_operations / 2) {
    benchmark_edit(source, visible_utf16_units, visible_utf16_units, "z")
    benchmark_edit(source, visible_utf16_units, visible_utf16_units + 1, "")
  }
  let setup_limits = try! @sync.Limits::Limits(
    max_encoded_bytes=256 * 1024 * 1024,
    max_decoded_operations=history_operations,
  )
  let initial = try! target.admit_with_limits(
    try! source.export_all(),
    setup_limits,
  )
  guard initial.applied_operations() == history_operations else {
    fail("benchmark fixture produced the wrong resident history size")
  }
  let target_version = target.get_version()
  benchmark_edit(source, visible_utf16_units, visible_utf16_units, "q")
  { source, target, incoming: try! source.export_since(target_version), }
}

///|
fn measure_segmented_remote_admission(
  history_operations : Int32,
  visible_utf16_units : Int32,
  fixture_id : String,
) -> (Double, Double, Double) raise Failure {
  let segmented = remote_admission_benchmark_fixture(
    history_operations, visible_utf16_units, fixture_id,
  )
  segmented.target.ensure_parser_healthy()
  segmented.target.reject_projection_observer_reentry()
  let transition_start = @bench.monotonic_clock_start()
  let transition = segmented.target.authority.session.apply_transition(
    segmented.incoming,
  ) catch {
    _ => fail("benchmark transition production failed")
  }
  let transition_us = @bench.monotonic_clock_end(transition_start)
  let authority_advanced = transition.version_after() !=
    transition.version_before()
  guard authority_advanced else {
    fail("benchmark transition did not advance authority")
  }
  let preparation_start = @bench.monotonic_clock_start()
  let parser_source = segmented.target.projection.parser.current_snapshot().source
  segmented.target.observe_authority_acceptance()
  // EGW publishes UTF-16 change sets, so preparation is the parser
  // source read plus extraction of the exact publication.
  let changes = match transition.publication() {
    @text.TextPublication::Exact(changes) => changes
    @text.TextPublication::SnapshotRequired =>
      fail("warm one-operation benchmark required a snapshot")
    @text.TextPublication::Unavailable(_) =>
      fail("warm one-operation benchmark transition was unavailable")
  }
  let preparation_us = @bench.monotonic_clock_end(preparation_start)
  let reconciliation_start = @bench.monotonic_clock_start()
  segmented.target.settle_exact(
    Remote,
    changes,
    Preserve,
    Taint,
    before=transition.version_before(),
    after=transition.version_after(),
    base=parser_source,
  )
  let report = transition.report() catch {
    _ => fail("segmented benchmark transition finish failed")
  }
  let reconciliation_us = @bench.monotonic_clock_end(reconciliation_start)
  guard report.applied_operations() == 1 &&
    segmented.target.get_text() == (try! segmented.source.snapshot().text) else {
    fail("segmented benchmark reconciliation did not converge")
  }
  (transition_us, preparation_us, reconciliation_us)
}

///|
fn measure_whole_remote_admission(
  history_operations : Int32,
  visible_utf16_units : Int32,
  fixture_id : String,
) -> Double raise Failure {
  let whole = remote_admission_benchmark_fixture(
    history_operations, visible_utf16_units, fixture_id,
  )
  let whole_call_start = @bench.monotonic_clock_start()
  let whole_report = whole.target.admit(whole.incoming) catch {
    _ => fail("whole-call benchmark admission failed")
  }
  let whole_call_us = @bench.monotonic_clock_end(whole_call_start)
  guard whole_report.applied_operations() == 1 &&
    whole.target.get_text() == (try! whole.source.snapshot().text) else {
    fail("whole-call benchmark reconciliation did not converge")
  }
  whole_call_us
}

///|
fn benchmark_remote_admission_phase_case(
  b : @bench.T,
  history_operations : Int32,
  visible_utf16_units : Int32,
) -> Unit {
  let label = history_operations.to_string() +
    "-" +
    visible_utf16_units.to_string()
  let (transition_us, preparation_us, reconciliation_us) = try! measure_segmented_remote_admission(
    history_operations,
    visible_utf16_units,
    "remote-admission-segmented-" + label,
  )
  b.keep((transition_us, preparation_us, reconciliation_us))
  println(
    "{\"mode\":\"phases\",\"H\":" +
    history_operations.to_string() +
    ",\"L\":" +
    visible_utf16_units.to_string() +
    ",\"transition_us\":" +
    transition_us.to_string() +
    ",\"preparation_us\":" +
    preparation_us.to_string() +
    ",\"reconciliation_us\":" +
    reconciliation_us.to_string() +
    "}",
  )
}

///|
fn benchmark_remote_admission_whole_case(
  b : @bench.T,
  history_operations : Int32,
  visible_utf16_units : Int32,
) -> Unit {
  let label = history_operations.to_string() +
    "-" +
    visible_utf16_units.to_string()
  let whole_call_us = try! measure_whole_remote_admission(
    history_operations,
    visible_utf16_units,
    "remote-admission-whole-" + label,
  )
  b.keep(whole_call_us)
  println(
    "{\"mode\":\"whole\",\"H\":" +
    history_operations.to_string() +
    ",\"L\":" +
    visible_utf16_units.to_string() +
    ",\"whole_call_us\":" +
    whole_call_us.to_string() +
    "}",
  )
}

///|
test "perf: remote admission whole H=0 L=0" (b : @bench.T) {
  benchmark_remote_admission_whole_case(b, 0, 0)
}

///|
test "perf: remote admission whole H=1000 L=0" (b : @bench.T) {
  benchmark_remote_admission_whole_case(b, 1000, 0)
}

///|
test "perf: remote admission whole H=10000 L=0" (b : @bench.T) {
  benchmark_remote_admission_whole_case(b, 10000, 0)
}

///|
test "perf: remote admission whole H=100000 L=0" (b : @bench.T) {
  benchmark_remote_admission_whole_case(b, 100000, 0)
}

///|
test "perf: remote admission whole H=100000 L=2000" (b : @bench.T) {
  benchmark_remote_admission_whole_case(b, 100000, 2000)
}

///|
test "perf: remote admission whole H=100000 L=10000" (b : @bench.T) {
  benchmark_remote_admission_whole_case(b, 100000, 10000)
}

///|
test "perf: remote admission whole H=100000 L=50000" (b : @bench.T) {
  benchmark_remote_admission_whole_case(b, 100000, 50000)
}

///|
test "perf: remote admission phases H=0 L=0" (b : @bench.T) {
  benchmark_remote_admission_phase_case(b, 0, 0)
}

///|
test "perf: remote admission phases H=1000 L=0" (b : @bench.T) {
  benchmark_remote_admission_phase_case(b, 1000, 0)
}

///|
test "perf: remote admission phases H=10000 L=0" (b : @bench.T) {
  benchmark_remote_admission_phase_case(b, 10000, 0)
}

///|
test "perf: remote admission phases H=100000 L=0" (b : @bench.T) {
  benchmark_remote_admission_phase_case(b, 100000, 0)
}

///|
test "perf: remote admission phases H=100000 L=2000" (b : @bench.T) {
  benchmark_remote_admission_phase_case(b, 100000, 2000)
}

///|
test "perf: remote admission phases H=100000 L=10000" (b : @bench.T) {
  benchmark_remote_admission_phase_case(b, 100000, 10000)
}

///|
test "perf: remote admission phases H=100000 L=50000" (b : @bench.T) {
  benchmark_remote_admission_phase_case(b, 100000, 50000)
}
