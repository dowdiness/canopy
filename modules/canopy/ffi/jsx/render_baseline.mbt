///|
/// The origin of a successful render and the kind currently being planned.
#derive(Debug, Eq)
#warnings("-unused_value")
priv enum RenderKind {
  Source
  Projected
}

///|
/// Application cap below the signed 32-bit edge. Planning rejects the next
/// render at this revision before any preview, dry-run, or DOM work can begin.
const MAX_SESSION_REVISION : Int32 = 2147483646

///|
/// The logical state committed only after a successful DOM application.
#valtype
priv struct SessionBaseline {
  mounted_origin : RenderKind
  dirty : Bool
  revision : Int32
}

///|
fn SessionBaseline::SessionBaseline(
  mounted_origin~ : RenderKind,
  dirty~ : Bool,
  revision~ : Int32,
) -> SessionBaseline {
  { mounted_origin, dirty, revision, }
}

///|
fn SessionBaseline::initial() -> SessionBaseline {
  SessionBaseline(mounted_origin=Source, dirty=false, revision=0)
}

///|
/// Evidence that the baseline admitted one render before imperative work.
#valtype
priv struct RenderPermit {
  baseline : SessionBaseline
}

///|
/// A render decision derived before dry-run or DOM effects occur.
#valtype
priv struct RenderPlan {
  baseline : SessionBaseline
  kind : RenderKind
  must_remount : Bool
}

///|
#derive(Debug)
#warnings("-unused_value")
priv enum RenderOutcome {
  Success
  DryRunFail
  DomFail
}

///|
fn begin_render(baseline : SessionBaseline) -> RenderPermit? {
  guard baseline.revision < MAX_SESSION_REVISION else { return None }
  Some({ baseline, })
}

///|
fn plan_render(
  permit : RenderPermit,
  kind : RenderKind,
  structural_transition : Bool,
) -> RenderPlan {
  let baseline = permit.baseline
  {
    baseline,
    kind,
    must_remount: kind == Projected ||
    baseline.mounted_origin == Projected ||
    baseline.dirty ||
    structural_transition,
  }
}

///|
fn finish_render(plan : RenderPlan, outcome : RenderOutcome) -> SessionBaseline {
  let baseline = plan.baseline
  match outcome {
    Success =>
      SessionBaseline(
        mounted_origin=plan.kind,
        dirty=false,
        revision=baseline.revision + 1,
      )
    DryRunFail | DomFail =>
      SessionBaseline(
        mounted_origin=baseline.mounted_origin,
        dirty=true,
        revision=baseline.revision,
      )
  }
}
