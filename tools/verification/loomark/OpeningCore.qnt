// A is a live catalog entry until sign-out. B and the initial editor are local.
// The new revision has different text: retaining it and adopting it are
// separate durability boundaries. Neither boundary grants permission to focus.
module OpeningCore {
  type Event = Start | ChooseA | ChooseB | Body1 | Discover2 | Commit1
             | Unavailable | TooOld | Retry | LateFailure | Body2 | Retain2 | Commit2
             | SignOut | StaleRetry
  type Phase = Idle | Fetch | Save | Refresh | Retrying | Failed | Retain | Adopt | SignedOut
  type Editor = Local | A | B
  type State = { phase: Phase, active: Editor, wanted: bool, required: int, retained: int, baseline: int }

  pure val initial: State = { phase: Idle, active: Local, wanted: false, required: 1, retained: 0, baseline: 0 }

  pure def refreshing(s: State): bool = s.phase == Refresh or s.phase == Retrying

  pure def allowed(s: State, e: Event): bool = match e {
    | Start => false
    | ChooseA => s.active != A and not(s.wanted) and (s.phase == Idle or refreshing(s) or s.phase == Failed)
    | ChooseB => s.wanted
    | Body1 => s.phase == Fetch
    | Discover2 => s.phase == Save and s.required == 1
    | Commit1 => s.phase == Save
    | Unavailable => s.phase == Fetch or refreshing(s)
    | TooOld => refreshing(s)
    | Retry => s.phase == Failed and s.wanted
    | LateFailure => s.phase == Retrying
    | Body2 => refreshing(s)
    | Retain2 => s.phase == Retain
    | Commit2 => s.phase == Adopt
    | SignOut => s.phase == Failed
    | StaleRetry => (s.phase == Failed and not(s.wanted)) or s.phase == SignedOut
  }

  pure def finish(s: State): State = {
    ...s, phase: Idle, active: if (s.wanted) A else s.active, wanted: false,
  }

  pure def applyEvent(s: State, e: Event): State = match e {
    | Start => s
    | ChooseA => if (s.baseline == s.required) finish({ ...s, wanted: true })
                 else if (s.retained == s.required) { ...s, wanted: true, phase: Adopt }
                 else if (refreshing(s)) { ...s, wanted: true }
                 else { ...s, wanted: true, phase: if (s.baseline == 0) Fetch else Refresh }
    | ChooseB => { ...s, active: B, wanted: false }
    | Body1 => { ...s, phase: if (s.wanted) Save else Idle }
    | Discover2 => { ...s, required: 2 }
    | Commit1 => if (s.required == 1) finish({ ...s, retained: 1, baseline: 1 })
                 else { ...s, retained: 1, baseline: 1, phase: Refresh }
    // Only a failure observed while selected offers a retry capability.
    | Unavailable => { ...s, phase: if (s.wanted) Failed else Idle }
    | TooOld => { ...s, phase: if (s.wanted) Failed else Idle }
    | Retry => { ...s, phase: if (s.baseline == 0) Fetch else Retrying }
    | LateFailure => s
    | Body2 => { ...s, phase: Retain }
    | Retain2 => { ...s, retained: 2, phase: if (s.wanted) Adopt else Idle }
    | Commit2 => finish({ ...s, baseline: 2 })
    | SignOut => { ...s, wanted: false, phase: SignedOut }
    | StaleRetry => s
  }

  pure def canRetry(s: State): bool = s.wanted and s.phase == Failed
}
