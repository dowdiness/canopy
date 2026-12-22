///|
fn baseline_after_success(
  baseline : SessionBaseline,
  kind : RenderKind,
  structural_transition : Bool,
) -> SessionBaseline {
  let plan = plan_or_abort(baseline, kind, structural_transition)
  finish_render(plan, Success)
}

///|
fn permit_or_abort(baseline : SessionBaseline) -> RenderPermit {
  match begin_render(baseline) {
    Some(permit) => permit
    None => abort("test unexpectedly exhausted its revision")
  }
}

///|
fn plan_or_abort(
  baseline : SessionBaseline,
  kind : RenderKind,
  structural_transition : Bool,
) -> RenderPlan {
  plan_render(permit_or_abort(baseline), kind, structural_transition)
}

///|
test "render baseline: initial source success preserves clean source origin" {
  let initial = SessionBaseline::initial()
  let plan = plan_or_abort(initial, Source, false)
  assert_false(plan.must_remount)
  let next = finish_render(plan, Success)
  assert_true(next.mounted_origin == Source)
  assert_false(next.dirty)
  assert_eq(next.revision, 1)
}

///|
test "render baseline: candidate success always remounts" {
  let initial = SessionBaseline::initial()
  let plan = plan_or_abort(initial, Projected, false)
  assert_true(plan.must_remount)
  let next = finish_render(plan, Success)
  assert_true(next.mounted_origin == Projected)
  assert_false(next.dirty)
  assert_eq(next.revision, 1)
}

///|
test "render baseline: source success following candidate remounts" {
  let candidate = baseline_after_success(
    SessionBaseline::initial(),
    Projected,
    false,
  )
  let plan = plan_or_abort(candidate, Source, false)
  assert_true(plan.must_remount)
  let next = finish_render(plan, Success)
  assert_true(next.mounted_origin == Source)
  assert_false(next.dirty)
  assert_eq(next.revision, 2)
}

///|
test "render baseline: dry-run failure retains origin and marks dirty" {
  let initial = SessionBaseline::initial()
  let plan = plan_or_abort(initial, Source, false)
  let next = finish_render(plan, DryRunFail)
  assert_true(next.mounted_origin == Source)
  assert_true(next.dirty)
  assert_eq(next.revision, 0)
}

///|
test "render baseline: DOM failure retains origin and marks dirty" {
  let initial = SessionBaseline::initial()
  let plan = plan_or_abort(initial, Source, false)
  let next = finish_render(plan, DomFail)
  assert_true(next.mounted_origin == Source)
  assert_true(next.dirty)
  assert_eq(next.revision, 0)
}

///|
test "render baseline: final permitted success reaches cap then rejects" {
  let before_cap = SessionBaseline(
    mounted_origin=Source,
    dirty=false,
    revision=MAX_SESSION_REVISION - 1,
  )
  let plan = plan_or_abort(before_cap, Source, false)
  let exhausted = finish_render(plan, Success)
  assert_true(exhausted.mounted_origin == Source)
  assert_false(exhausted.dirty)
  assert_eq(exhausted.revision, MAX_SESSION_REVISION)
  assert_true(begin_render(exhausted) is None)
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
  let (_, valid) = scenario.events.fold(
    init=(SessionBaseline::initial(), true),
    (state, event) => {
      let (baseline, valid) = state
      let plan = plan_or_abort(
        baseline,
        event.kind,
        event.structural_transition,
      )
      let next = finish_render(plan, event.outcome)
      let candidate_attempt_remounts = event.kind != Projected ||
        plan.must_remount
      let dirty_baseline_remounts = !baseline.dirty || plan.must_remount
      let source_after_candidate_remounts = baseline.mounted_origin != Projected ||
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
      (
        next,
        valid &&
        candidate_attempt_remounts &&
        dirty_baseline_remounts &&
        source_after_candidate_remounts &&
        outcome_is_consistent,
      )
    },
  )
  valid
}

///|
test "property: render baseline preserves reachable lifecycle invariants" {
  @qc.quick_check_fn(prop_baseline_preserves_reachable_lifecycle_invariants)
}
