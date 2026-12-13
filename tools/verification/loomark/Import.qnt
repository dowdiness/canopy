module Import {
  type Doc = Original | First | Second | Replacement | CreationRetry | Older | Recent | Blocked
  type View = Editor | NotesPending | Index | FailedCard
  type Event = Begin(Doc) | Finish(Doc) | Save(Doc) | Back | Forward | New | RequestNotes | FailOpen
             | DeleteLast | DeleteNoId | Compose | EndComposition | FailNew
  type Fault = Correct | Revive | ForgetPending | DropRetry | FirstWins
             | InterruptIME | SkipRead | SkipSave | LateNotes | KeepCard
             | CancelOnFailure | KeepOnFallback | CancelUnrelated | FreezeFallback | PickOldest | PickBlocked
  type State = { active: Doc, view: View, composing: bool,
                 pending: Set[Doc], eligible: Set[Doc], retained: Set[Doc], saved: Set[Doc] }

  pure val initial = { active: Original, view: Editor, composing: false,
    pending: Set(), eligible: Set(), retained: Set(), saved: Set() }
  pure val imports = Set(First, Second)
  pure def available(s: State): Set[Event] = {
    val editor = s.view == Editor and not(s.composing or s.active == CreationRetry)
    val last = editor and s.active == Original and s.retained == Set()
    val unused = imports.exclude(s.pending.union(s.retained))
    s.pending.map(d => Finish(d))
      .union(s.retained.exclude(s.saved).map(d => Save(d)))
      .union(if (editor or s.view == Index or s.view == FailedCard) unused.map(d => Begin(d)) else Set())
      .union(if (editor) Set(Back, Compose, New, FailNew, RequestNotes) else Set())
      .union(if (last) Set(DeleteLast, DeleteNoId) else Set())
      .union(if (s.view == Index) Set(Forward, FailOpen) else Set())
      .union(if (s.view == NotesPending or s.view == FailedCard) Set(Back) else Set())
      .union(if (s.composing) Set(EndComposition) else Set())
  }

  pure def advance(f: Fault, s: State, e: Event): State = match e {
    | Begin(d) => { ...s, pending: s.pending.union(Set(d)), eligible: s.eligible.union(Set(d)) }
    | Finish(d) => {
      val activate = s.eligible.contains(d) or (f == InterruptIME and s.composing)
      { ...s, pending: s.pending.exclude(Set(d)),
        eligible: if (f == FirstWins) Set() else s.eligible.exclude(Set(d)),
        retained: if (f == DropRetry and s.active == CreationRetry) s.retained else s.retained.union(Set(d)),
        view: if (activate) Editor else s.view, active: if (activate) d else s.active }
    }
    | Save(d) => { ...s, saved: s.saved.union(Set(d)) }
    | Compose => { ...s, composing: true, eligible: Set() }
    | EndComposition => { ...s, composing: false }
    | RequestNotes => { ...s, view: NotesPending, eligible: if (f == LateNotes) s.eligible else Set() }
    | FailOpen => { ...s, view: FailedCard, eligible: Set() }
    | Back => { ...s, view: Index, eligible: if (f == KeepCard and s.view == FailedCard) s.eligible else Set() }
    | Forward => { ...s, view: Editor, eligible: if (f == Revive) s.pending else Set() }
    | New => { ...s, active: Replacement, eligible: Set() }
    | FailNew => if (f == CancelOnFailure) { ...s, eligible: Set() } else s
    | DeleteLast => { ...s, active: Replacement, eligible: Set(),
                      pending: if (f == ForgetPending) Set() else s.pending }
    | DeleteNoId => { ...s, active: CreationRetry, eligible: Set() }
  }

  pure def canLogin(f: Fault, s: State): bool =
    s.active != CreationRetry and (f == SkipRead or s.pending == Set())
      and (f == SkipSave or s.retained == s.saved)

  pure def safe(f: Fault, s: State, e: Event, t: State): bool = {
    val started = match e { | Begin(d) => Set(d) | _ => Set() }
    val completed = match e { | Finish(d) => Set(d) | _ => Set() }
    val committed = match e { | Save(d) => Set(d) | _ => Set() }
    val invalidates = Set(Back, Forward, New, DeleteLast, DeleteNoId, Compose, RequestNotes, FailOpen).contains(e)
    and {
      t.pending == s.pending.union(started).exclude(completed),
      t.retained == s.retained.union(completed),
      t.saved == s.saved.union(committed),
      e == FailNew implies t == s,
      t.eligible == (if (invalidates) Set() else s.eligible.union(started).exclude(completed)),
      completed != Set() implies (t.composing == s.composing and
        (if (completed.subseteq(s.eligible)) completed.contains(t.active) and t.view == Editor
         else t.active == s.active and t.view == s.view)),
      canLogin(f, t) == (t.active != CreationRetry and t.pending.union(t.retained) == t.saved),
    }
  }

  run closureTest = {
    val roots = Set(initial)
    val reachable = 1.to(12).fold({ seen: roots, frontier: roots }, (acc, _) => {
      val fresh = acc.frontier.map(s => available(s).map(e => advance(Correct, s, e))).flatten().exclude(acc.seen)
      { seen: acc.seen.union(fresh), frontier: fresh }
    }).seen
    assert(reachable.forall(s => available(s).forall(e => {
      val t = advance(Correct, s, e)
      reachable.contains(t) and safe(Correct, s, e, t)
    })))
  }

  pure def trace(es: List[Event]): State = es.foldl(initial, (s, e) => {
    val t = advance(Correct, s, e)
    if (assert(available(s).contains(e) and safe(Correct, s, e, t))) t else s
  })
  run overlapTest = {
    val both = [Begin(First), Begin(Second)]
    val a = trace(both.concat([Finish(Second), Save(Second), Finish(First)]))
    val b = trace(both.concat([Finish(First), Finish(Second), Save(First), Save(Second)]))
    assert(a.retained == imports and a.active == First and not(canLogin(Correct, a))
      and b.retained == imports and b.active == Second and canLogin(Correct, b))
  }
  run interruptionTest = {
    val late = trace([Begin(First), Back, Forward, Finish(First)])
    val failed = trace([Begin(First), FailNew, Finish(First)])
    val retry = trace([Begin(First), DeleteNoId, Finish(First)])
    val replacing = trace([Begin(First), DeleteLast])
    val ime = trace([Begin(First), Compose, Finish(First)])
    assert(and {
      late.active == Original and late.retained.contains(First),
      failed.active == First and failed.retained.contains(First),
      retry.active == CreationRetry and retry.retained.contains(First),
      replacing.pending.contains(First) and not(canLogin(Correct, replacing)),
      ime.composing and ime.active == Original and ime.retained.contains(First),
    })
  }
  run traversalTest = {
    val card = trace([Back, FailOpen, Begin(First), Back, Finish(First)])
    val pending = trace([Begin(First), RequestNotes, Finish(First)])
    assert(card.view == Index and card.retained.contains(First) and
      pending.view == NotesPending and pending.active == Original and pending.retained.contains(First))
  }
  // A separate bound avoids multiplying the closure by all recency orders.
  // A pending active deletion blocks activation but not retention. Every
  // completion is newer than the existing rows, even before its Save.
  pure def deletionSafe(f: Fault, active: bool, order: List[Doc], split: int): bool = {
    val reading = trace([Begin(First), Begin(Second)])
    val before = order.slice(0, split)
    val after = order.slice(split, 2)
    val waiting = before.foldl(reading, (s, d) => {
      val t = advance(Correct, s, Finish(d))
      if (active) { ...t, active: s.active } else t
    })
    val rows = if (f == FreezeFallback) [Older, Recent, Blocked]
               else [Older, Recent, Blocked].concat(before)
    val fallback = rows.foldl(Older, (best, d) =>
      if (f == PickOldest or (d == Blocked and f != PickBlocked)) best else d)
    val invalidate = if (active) f != KeepOnFallback else f == CancelUnrelated
    val deleted = { ...waiting, active: if (active) fallback else waiting.active,
                    eligible: if (invalidate) Set() else waiting.eligible }
    val done = after.foldl(deleted, (s, d) => advance(Correct, s, Finish(d)))
    val expected = if (split == 0) Recent else order[split - 1]
    and {
      deleted.active == (if (active) expected else waiting.active),
      deleted.eligible == (if (active) Set() else waiting.eligible),
      done.active == (if (active) expected else order[1]),
      done.retained == imports and done.pending == Set(),
    }
  }
  pure def deletionOrders(f: Fault): bool = Set(true, false).forall(active =>
    Set([First, Second], [Second, First]).forall(order =>
      0.to(2).forall(split => deletionSafe(f, active, order, split))))
  run deletionTest = assert(deletionOrders(Correct))

  run mutationsTest = {
    def caught(f: Fault, s: State, e: Event): bool =
      available(s).contains(e) and not(safe(f, s, e, advance(f, s, e)))
    val reading = trace([Begin(First)])
    assert(and {
      caught(Revive, trace([Begin(First), Back]), Forward),
      caught(KeepCard, trace([Back, FailOpen, Begin(First)]), Back),
      caught(LateNotes, reading, RequestNotes),
      caught(CancelOnFailure, reading, FailNew),
      Set(KeepOnFallback, CancelUnrelated, FreezeFallback, PickOldest, PickBlocked)
        .forall(f => not(deletionOrders(f))),
      caught(ForgetPending, reading, DeleteLast),
      caught(DropRetry, trace([Begin(First), DeleteNoId]), Finish(First)),
      caught(FirstWins, trace([Begin(First), Begin(Second)]), Finish(First)),
      caught(InterruptIME, trace([Begin(First), Compose]), Finish(First)),
      caught(SkipRead, initial, Begin(First)), caught(SkipSave, reading, Finish(First)),
    })
  }
}
