///| Headless session baseline & render-plan state machine (promoted from ffi/jsx).

///|
/// The origin of a successful render and the kind currently being planned.
#derive(Eq)
priv enum RenderKind {
  Source
  Projected
}

///|
/// Application cap below the signed 32-bit edge. Planning rejects the next
/// render at this revision before any preview, dry-run, or sink work can begin.
const MAX_SESSION_REVISION : Int32 = 2147483646

///|
/// The logical state committed only after a successful sink application.
#valtype
priv struct SessionBaseline {
  mounted_origin : RenderKind
  dirty : Bool
  revision : Int32
}

///|
fn SessionBaseline::initial() -> SessionBaseline {
  { mounted_origin: Source, dirty: false, revision: 0, }
}

///|
/// Evidence that the baseline admitted one render before imperative work.
#valtype
priv struct RenderPermit {
  baseline : SessionBaseline
}

///|
/// A render decision derived before dry-run or sink effects occur.
#valtype
priv struct RenderPlan {
  baseline : SessionBaseline
  kind : RenderKind
  must_remount : Bool
}

///|
fn SessionBaseline::begin_render(self : SessionBaseline) -> RenderPermit? {
  guard self.revision < MAX_SESSION_REVISION else { return None }
  Some({ baseline: self, })
}

///|
fn RenderPermit::plan(
  self : RenderPermit,
  kind : RenderKind,
  structural_transition~ : Bool = false,
) -> RenderPlan {
  let baseline = self.baseline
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
fn RenderPlan::commit(self : RenderPlan) -> SessionBaseline {
  {
    mounted_origin: self.kind,
    dirty: false,
    revision: self.baseline.revision + 1,
  }
}

///|
fn RenderPlan::fail(self : RenderPlan) -> SessionBaseline {
  { ..self.baseline, dirty: true, }
}
