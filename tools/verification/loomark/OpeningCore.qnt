// A is a live catalog entry until sign-out. B and the initial editor are local.
// Opening A fetches its body once, persists it locally, and activates A only if
// the user still wants A when the body arrives.
module OpeningCore {
  type Event = Start | ChooseA | ChooseB | Body1 | Unavailable | Retry | SignOut | StaleRetry
  type Phase = Idle | Fetch | Failed | SignedOut
  type Editor = Local | A | B
  type State = { phase: Phase, active: Editor, wanted: bool, stored: bool }

  pure val initial: State = { phase: Idle, active: Local, wanted: false, stored: false }

  pure def allowed(s: State, e: Event): bool = match e {
    | Start => false
    | ChooseA => s.active != A and not(s.wanted) and (s.phase == Idle or s.phase == Failed)
    | ChooseB => s.wanted
    | Body1 => s.phase == Fetch
    | Unavailable => s.phase == Fetch
    | Retry => s.phase == Failed and s.wanted
    | SignOut => s.phase == Failed
    | StaleRetry => s.phase == SignedOut or (s.phase == Idle and s.active == B and not(s.stored))
  }

  pure def applyEvent(s: State, e: Event): State = match e {
    | Start => s
    | ChooseA => if (s.stored) { ...s, phase: Idle, active: A, wanted: false }
                 else { ...s, phase: Fetch, wanted: true }
    | ChooseB => { ...s, active: B, wanted: false, phase: if (s.phase == Failed) Idle else s.phase }
    | Body1 => if (s.wanted) { ...s, phase: Idle, active: A, wanted: false, stored: true }
               else { ...s, phase: Idle }
    // Only a failure observed while selected offers a retry capability.
    | Unavailable => { ...s, phase: if (s.wanted) Failed else Idle }
    | Retry => { ...s, phase: Fetch }
    | SignOut => { ...s, wanted: false, phase: SignedOut }
    | StaleRetry => s
  }

  pure def canRetry(s: State): bool = s.wanted and s.phase == Failed
}
