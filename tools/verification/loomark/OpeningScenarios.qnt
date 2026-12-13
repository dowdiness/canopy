module OpeningScenarios {
  import OpeningCore.* from "OpeningCore"

  var s: State
  var event: Event
  var retry: bool
  var rows: int
  type Effect = Quiet | Get | Store
  var effect: Effect
  var switchedWithoutIntent: bool

  // Only activation creates a working record. A durable baseline alone
  // must not suppress the catalog preview.
  pure def rowCount(state: State): int = {
    val working = state.active == A
    val preview = state.phase != SignedOut and not(working)
    (if (working) 1 else 0) + (if (preview) 1 else 0)
  }

  pure def effectOf(before: State, e: Event, after: State): Effect =
    if (e == Retry) Get
    else if (before.phase == after.phase) Quiet
    else if (after.phase == Fetch or refreshing(after)) Get
    else if (Set(Save, Retain, Adopt).contains(after.phase)) Store
    else Quiet

  action init = all {
    s' = initial, event' = Start, retry' = false, rows' = rowCount(initial),
    switchedWithoutIntent' = false, effect' = Quiet,
  }
  action send(e: Event): bool = {
    val after = applyEvent(s, e)
    all {
      allowed(s, e), s' = after, event' = e,
      retry' = canRetry(after),
      rows' = rowCount(after),
      effect' = effectOf(s, e, after),
      switchedWithoutIntent' = (after.active != s.active and not(s.wanted) and e != ChooseA),
    }
  }

  pure def available(state: State): Set[Event] =
    Set(ChooseA, ChooseB, Body1, Discover2, Commit1, Unavailable, TooOld, Retry,
        LateFailure, Body2, Retain2, Commit2, SignOut, StaleRetry).filter(e => allowed(state, e))

  action step = {
    nondet e = available(s).oneOf()
    send(e)
  }

  // The seeded corpus samples guarded branches, not a draw from the enabled
  // set. Keep its distribution and histories independent of BFS tie-breaking.
  action sampleStep = any {
    send(ChooseA), send(ChooseB), send(Body1), send(Discover2), send(Commit1),
    send(Unavailable), send(TooOld), send(Retry), send(LateFailure),
    send(Body2), send(Retain2), send(Commit2), send(SignOut), send(StaleRetry),
  }

  val safety = and {
    not(switchedWithoutIntent),
    s.phase != SignedOut implies rows == 1,
    s.phase == SignedOut implies rows == 0 and not(retry) and not(s.wanted),
    s.active == A implies s.baseline >= s.required,
    event == ChooseB implies s.active == B and not(s.wanted),
    s.active == B and not(s.wanted) implies not(retry),
    (s.wanted and s.phase == Failed) implies retry,
    retry implies allowed(s, Retry),
    event == Retry implies s.phase == Fetch or s.phase == Retrying,
    s.baseline <= s.retained and s.retained <= s.required,
    refreshing(s) implies s.retained < s.required,
    s.phase == Adopt implies s.retained == s.required and s.baseline < s.required,
  }

  run normalTest = init.then(send(ChooseA)).then(send(Body1)).then(send(Commit1))
  run earlyCancelTest = init.then(send(ChooseA)).then(send(ChooseB)).then(send(Body1))
  run reopenTest = init.then(send(ChooseA)).then(send(Body1)).then(send(ChooseB))
    .then(send(Commit1)).then(send(ChooseA))
  run openRetryTest = init.then(send(ChooseA)).then(send(Unavailable)).then(send(Retry))
    .then(send(Body1)).then(send(Commit1))
  run refreshRetryTest = init.then(send(ChooseA)).then(send(Body1)).then(send(Discover2))
    .then(send(Commit1)).then(send(Unavailable)).then(send(Retry)).then(send(LateFailure))
    .then(send(Body2)).then(send(Retain2)).then(send(Commit2))
  run insufficientTest = init.then(send(ChooseA)).then(send(Body1)).then(send(Discover2))
    .then(send(Commit1)).then(send(TooOld)).then(send(Retry))
    .then(send(Body2)).then(send(Retain2)).then(send(Commit2))
  run supersedeTest = init.then(send(ChooseA)).then(send(Body1)).then(send(Discover2))
    .then(send(Commit1)).then(send(Unavailable)).then(send(ChooseB)).then(send(StaleRetry))
  run signOutTest = init.then(send(ChooseA)).then(send(Body1)).then(send(Discover2))
    .then(send(Commit1)).then(send(TooOld)).then(send(SignOut)).then(send(StaleRetry))
  run reselectTest = init.then(send(ChooseA)).then(send(Body1)).then(send(ChooseB))
    .then(send(Discover2)).then(send(Commit1)).then(send(ChooseA))
    .then(send(Body2)).then(send(Retain2)).then(send(Commit2))
  run lateCommitTest = init.then(send(ChooseA)).then(send(Body1)).then(send(Discover2))
    .then(send(Commit1)).then(send(Body2)).then(send(Retain2)).then(send(ChooseB)).then(send(Commit2))
  run retainedTest = init.then(send(ChooseA)).then(send(Body1)).then(send(Discover2))
    .then(send(Commit1)).then(send(ChooseB)).then(send(Body2)).then(send(Retain2))
    .then(send(ChooseA)).then(send(Commit2))
}
