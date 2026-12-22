///|
fn baseline_after_success(
  baseline : SessionBaseline,
  kind : RenderKind,
  structural_transition~ : Bool = false,
) -> SessionBaseline {
  plan_or_abort(baseline, kind, structural_transition~).finish(Success)
}

///|
fn permit_or_abort(baseline : SessionBaseline) -> RenderPermit {
  match baseline.begin_render() {
    Some(permit) => permit
    None => abort("test unexpectedly exhausted its revision")
  }
}

///|
fn plan_or_abort(
  baseline : SessionBaseline,
  kind : RenderKind,
  structural_transition~ : Bool = false,
) -> RenderPlan {
  permit_or_abort(baseline).plan(kind, structural_transition~)
}

///|
test "render baseline: initial source success preserves clean source origin" {
  let initial = SessionBaseline::initial()
  let plan = plan_or_abort(initial, Source)
  assert_false(plan.must_remount)
  let next = plan.finish(Success)
  assert_true(next.mounted_origin == Source)
  assert_false(next.dirty)
  assert_eq(next.revision, 1)
}

///|
test "render baseline: candidate success always remounts" {
  let initial = SessionBaseline::initial()
  let plan = plan_or_abort(initial, Projected)
  assert_true(plan.must_remount)
  let next = plan.finish(Success)
  assert_true(next.mounted_origin == Projected)
  assert_false(next.dirty)
  assert_eq(next.revision, 1)
}

///|
test "render baseline: source success following candidate remounts" {
  let candidate = baseline_after_success(SessionBaseline::initial(), Projected)
  let plan = plan_or_abort(candidate, Source)
  assert_true(plan.must_remount)
  let next = plan.finish(Success)
  assert_true(next.mounted_origin == Source)
  assert_false(next.dirty)
  assert_eq(next.revision, 2)
}

///|
test "render baseline: dry-run failure retains origin and marks dirty" {
  let initial = SessionBaseline::initial()
  let plan = plan_or_abort(initial, Source)
  let next = plan.finish(DryRunFail)
  assert_true(next.mounted_origin == Source)
  assert_true(next.dirty)
  assert_eq(next.revision, 0)
}

///|
test "render baseline: DOM failure retains origin and marks dirty" {
  let initial = SessionBaseline::initial()
  let plan = plan_or_abort(initial, Source)
  let next = plan.finish(DomFail)
  assert_true(next.mounted_origin == Source)
  assert_true(next.dirty)
  assert_eq(next.revision, 0)
}

///|
test "render baseline: final permitted success reaches cap then rejects" {
  let before_cap : SessionBaseline = {
    mounted_origin: Source,
    dirty: false,
    revision: MAX_SESSION_REVISION - 1,
  }
  let plan = plan_or_abort(before_cap, Source)
  let exhausted = plan.finish(Success)
  assert_true(exhausted.mounted_origin == Source)
  assert_false(exhausted.dirty)
  assert_eq(exhausted.revision, MAX_SESSION_REVISION)
  assert_true(exhausted.begin_render() is None)
}

///|
#derive(Debug)
struct BaselineEvent {
  kind : RenderKind
  structural_transition : Bool
  outcome : RenderOutcome
}

///|
fn generate_baseline_event(rs : @splitmix.RandomState) -> BaselineEvent {
  let bits = rs.next_positive_int()
  let kind = if bits % 2 == 0 { Source } else { Projected }
  let structural_transition = bits / 2 % 2 == 0
  let outcome = match bits / 4 % 3 {
    0 => Success
    1 => DryRunFail
    _ => DomFail
  }
  { kind, structural_transition, outcome, }
}

///|
#derive(Debug)
struct BaselineScenario {
  events : Array[BaselineEvent]
}

///|
impl @quickcheck.Arbitrary for BaselineScenario with fn arbitrary(size, rs) {
  let length = if size > 12 { 12 } else { size }
  { events: [ for _ in 0..<length => generate_baseline_event(rs.split()) ], }
}

///|
impl @shrink.Shrink for BaselineScenario

///|
fn prop_baseline_preserves_reachable_lifecycle_invariants(
  scenario : BaselineScenario,
) -> Bool {
  for events = scenario.events[:], baseline = SessionBaseline::initial() {
    match events {
      [] => break true
      [event, .. rest] => {
        let plan = plan_or_abort(
          baseline,
          event.kind,
          structural_transition=event.structural_transition,
        )
        let next = plan.finish(event.outcome)
        let candidate_attempt_remounts = event.kind != Projected ||
          plan.must_remount
        let dirty_baseline_remounts = !baseline.dirty || plan.must_remount
        let source_after_candidate_remounts = baseline.mounted_origin !=
          Projected ||
          event.kind != Source ||
          plan.must_remount
        let outcome_is_consistent = match event.outcome {
          Success =>
            next.revision == baseline.revision + 1 &&
            next.mounted_origin == event.kind &&
            !next.dirty
          DryRunFail | DomFail =>
            next.revision == baseline.revision &&
            next.mounted_origin == baseline.mounted_origin &&
            next.dirty
        }
        if !(candidate_attempt_remounts &&
          dirty_baseline_remounts &&
          source_after_candidate_remounts &&
          outcome_is_consistent) {
          break false
        }
        continue rest, next
      }
    }
  }
}

///|
test "property: render baseline preserves reachable lifecycle invariants" {
  @qc.quick_check_fn(prop_baseline_preserves_reachable_lifecycle_invariants)
}
