module Navigation {
  type Event = Start | DirectB | CardA | SidebarA | CardB | SidebarB | New
             | Fail | Retry | Complete | Delete | Missing | Back | Forward | Notes
             | OnlyB | DeleteNoId | RetryCreation | DirectA | Recheck | OtherAccount | Tombstone
  type Command = Stay | Push | Replace | GoBack | PushIndex
  type Url = Home | A | B | Draft
  type Screen = Index | Loading | Failed | Editor | CreationFailed | RetryAtIndex
  type Fault = Correct | ExtraPush | ShowFallback | KeepIntent | AssumeSlot | ReplaceSame | ReuseDraft | DeleteOriginal
             | IgnoreRetryBack | RevealRetry | ForgetLink | ImplicitRetry | KeepUrl | CrossAccount
  type Entry = { url: Url, slot: bool }
  type Browser = { entries: List[Entry], pos: int }
  type State = { view: Screen, wanted: bool, fetching: bool, warm: bool,
                 browser: Browser, ended: bool, mountedB: bool, drafts: int, single: bool }

  pure def initial(direct: bool): State = {
    view: if (direct) Editor else Index, wanted: false, fetching: false, warm: false,
    browser: { entries: [{ url: if (direct) B else Home, slot: false }], pos: 0 },
    ended: false, mountedB: direct, drafts: 0, single: false,
  }
  pure val singleRoot = { ...initial(false), single: true, mountedB: true }
  // A cold link after matching account and discovery, before the first GET returns.
  pure val remoteRoot = { ...initial(false), view: Loading, wanted: true, fetching: true,
    browser: { entries: [{ url: A, slot: false }], pos: 0 } }
  pure def current(b: Browser): Url = b.entries[b.pos].url
  pure def slot(b: Browser): bool = b.entries[b.pos].slot
  pure def visitable(s: State, i: int): bool = {
    val b = s.browser
    if (i < 0 or i >= b.entries.length()) false
    else b.entries[i].url != Draft and not(s.warm and b.entries[i].url == A)
  }
  pure val choices = Set(CardA, SidebarA, CardB, SidebarB, New)
  pure val events = choices.union(Set(Fail, Retry, Complete, Delete, Missing, Back, Forward, Notes,
                                      Recheck, OtherAccount, Tombstone))
  pure def allowed(s: State, e: Event): bool = {
    val b = s.browser
    if (s.ended) e == Complete and s.fetching
    else if (s.single) match s.view {
      | Index => e == CardB
      | Editor => e == DeleteNoId
      | CreationFailed => e == Back
      | RetryAtIndex => e == RetryCreation
      | _ => false
    } else match e {
      | Fail => s.view == Loading
      | Recheck => s.wanted
      | OtherAccount => s.wanted
      | Tombstone => s.view == Loading
      | Retry => s.view == Failed
      | Complete => s.fetching
      | Delete => s.view == Failed and s.drafts == 0
      | Missing => s.view == Loading
      | Back => visitable(s, b.pos - 1)
      | Forward => visitable(s, b.pos + 1)
      | Notes => s.view == Editor
      | CardA => s.view == Index and not(s.warm)
      | SidebarA => s.view == Index and not(s.warm)
      | CardB => s.view != Editor
      | SidebarB => true
      | New => s.drafts < 2
      | _ => false
    }
  }

  // A direct link also occupies a document entry, even without a Notes predecessor.
  pure def decide(f: Fault, s: State, e: Event): Command = {
    if (choices.contains(e)) {
      if (f == ExtraPush and s.view == Failed) Push
      else if (e == SidebarB and current(s.browser) == B and f != ReplaceSame) Stay
      else if (s.view == Index) Push else Replace
    } else match e {
      | Notes => if (slot(s.browser)) GoBack else PushIndex
      | Missing => Replace
      | OtherAccount => Replace
      | Tombstone => if (f == KeepUrl) Stay else Replace
      | _ => Stay
    }
  }

  // Back and Forward are external traversals. Push truncates forward history.
  pure def navigate(b: Browser, e: Event, c: Command): Browser = {
    val dest = match e {
      | CardA => A | SidebarA => A | CardB => B | SidebarB => B | New => Draft
      | _ => Home
    }
    val entry = { url: dest, slot: c == Push or (c == Replace and dest != Home and slot(b)) }
    match c {
      | Stay => { ...b, pos: b.pos + (if (e == Back) -1 else if (e == Forward) 1 else 0) }
      | GoBack => { ...b, pos: b.pos - 1 }
      | Replace => { ...b, entries: b.entries.replaceAt(b.pos, entry) }
      | _ => { entries: b.entries.slice(0, b.pos + 1).append(entry), pos: b.pos + 1 }
    }
  }

  pure def advance(f: Fault, s: State, e: Event): State = {
    val c = decide(f, s, e)
    val b = navigate(s.browser, e, c)
    val moved = { ...s, browser: b }
    match e {
      | DeleteNoId => { ...moved, view: CreationFailed, mountedB: false }
      | RetryCreation => { ...moved, view: if (s.view == RetryAtIndex and f != RevealRetry) Index else Editor,
                           drafts: s.drafts + 1, ended: true }
      | Fail => { ...moved, view: Failed, fetching: false }
      | Recheck => if (f == ForgetLink) { ...moved, wanted: false, fetching: false }
                   else if (f == ImplicitRetry) { ...moved, view: Loading, fetching: true } else moved
      | OtherAccount => { ...moved, view: if (f == CrossAccount) Editor else Index,
                          wanted: false, fetching: false, ended: true }
      | Tombstone => { ...moved, view: Index, wanted: false, fetching: false, ended: true }
      | Retry => { ...moved, view: Loading, fetching: true }
      | Complete => { ...moved, view: if (s.wanted) Editor else s.view, fetching: false,
                      warm: s.wanted, wanted: false, mountedB: s.mountedB and not(s.wanted) }
      | Delete => { ...moved, view: if (f == ShowFallback) Editor else s.view, ended: true,
                    mountedB: f == DeleteOriginal or not(s.mountedB) }
      | Missing => { ...moved, view: Index, wanted: f == KeepIntent, ended: true }
      | _ => {
        val remote = current(b) == A
        val home = current(b) == Home
        val history = if (f == AssumeSlot and e == Back and not(home))
          { ...b, entries: b.entries.replaceAt(b.pos, { url: current(b), slot: true }) } else b
        if (s.view == CreationFailed) { ...moved, view: if (f == IgnoreRetryBack) CreationFailed else RetryAtIndex }
        else { ...moved, browser: history, view: if (home) Index else if (remote) Loading else Editor,
          mountedB: if (home or remote) s.mountedB else current(b) == B,
          drafts: if (e == New and (f != ReuseDraft or s.drafts == 0)) s.drafts + 1 else s.drafts,
          wanted: remote, fetching: remote or s.fetching }
      }
    }
  }

  pure def safe(s: State, e: Event, c: Command, t: State): bool = {
    val b = t.browser
    val fromIndex = if (s.browser.pos > 0) s.browser.entries[s.browser.pos - 1].url == Home else false
    and {
      b.entries.length() <= 3 and b.pos >= 0 and b.pos < b.entries.length(),
      choices.contains(e) implies c == (if (current(s.browser) == Home) Push
        else if (e == SidebarB and s.view == Editor and s.mountedB) Stay else Replace),
      e == New implies t.drafts == s.drafts + 1,
      e == DeleteNoId implies c == Stay and b == s.browser and t.view == CreationFailed and not(t.mountedB),
      e == RetryCreation implies c == Stay and b == s.browser and t.view == Index and t.drafts == 1,
      Set(CardA, SidebarA).contains(e) implies t.view == Loading and current(b) == A,
      Set(CardB, SidebarB, New).contains(e) implies t.view == Editor and current(b) == (if (e == New) Draft else B),
      e == Retry implies c == Stay and b == s.browser and t.view == Loading and t.fetching,
      Set(Fail, Delete, Complete).contains(e) implies c == Stay and b == s.browser,
      e == Fail implies t.view == Failed and t.wanted,
      e == Recheck implies c == Stay and t == s,
      Set(OtherAccount, Tombstone).contains(e) implies c == Replace and current(b) == Home
        and t.view == Index and not(t.wanted or t.fetching),
      e == Delete implies t.view != Editor and t.mountedB != s.mountedB,
      Set(Missing, Notes).contains(e) implies t.view == Index and current(b) == Home and not(t.wanted),
      Set(Back, Forward).contains(e) implies c == Stay and b.entries == s.browser.entries
        and b.pos == s.browser.pos + (if (e == Back) -1 else 1)
        and (if (s.view == CreationFailed) t.view == RetryAtIndex and current(b) == Home
             else t.view == (if (current(b) == Home) Index else if (current(b) == A) Loading else Editor)),
      t.view == Index implies not(t.wanted),
      e == Missing implies c == Replace and t.fetching,
      e == Notes implies c == (if (fromIndex) GoBack else PushIndex),
      e == Complete implies t.view == (if (s.view == Loading) Editor else s.view),
      t.view == Loading implies t.wanted and t.fetching and current(b) == A,
      t.view == Editor implies current(b) != Home,
    }
  }

  // Closure, not a depth assumption: every enabled edge must land in the set.
  pure def available(s: State): Set[Event] = {
    val candidates = if (s.single) Set(CardB, DeleteNoId, Back, RetryCreation) else events
    candidates.filter(e => allowed(s, e))
  }
  run closureTest = {
    val roots = Set(initial(false), initial(true), singleRoot, remoteRoot)
    val reachable = 1.to(16).fold({ seen: roots, frontier: roots }, (acc, _) => {
      val fresh = acc.frontier.map(s => available(s).map(e => advance(Correct, s, e))).flatten().exclude(acc.seen)
      { seen: acc.seen.union(fresh), frontier: fresh }
    }).seen
    assert(reachable.forall(s => available(s).forall(e => {
      val t = advance(Correct, s, e)
      reachable.contains(t) and safe(s, e, decide(Correct, s, e), t)
    })))
  }

  run mutationsTest = {
    val loading = advance(Correct, initial(false), CardA)
    val failed = advance(Correct, loading, Fail)
    def caught(f: Fault, s: State, e: Event): bool =
      allowed(s, e) and not(safe(s, e, decide(f, s, e), advance(f, s, e)))
    val stale = advance(KeepIntent, loading, Missing)
    val directIndex = advance(Correct, initial(true), Notes)
    val draftIndex = advance(Correct, advance(Correct, initial(false), New), Back)
    val behindB = advance(Correct, advance(Correct, directIndex, CardA), Fail)
    val failedCreation = advance(Correct, advance(Correct, singleRoot, CardB), DeleteNoId)
    assert(and {
      caught(ForgetLink, remoteRoot, Recheck), caught(ImplicitRetry, failed, Recheck),
      caught(KeepUrl, remoteRoot, Tombstone), caught(CrossAccount, remoteRoot, OtherAccount),
      caught(IgnoreRetryBack, failedCreation, Back),
      caught(RevealRetry, advance(Correct, failedCreation, Back), RetryCreation),
      Set(CardB, SidebarB, New).forall(e => caught(ExtraPush, failed, e)),
      caught(ShowFallback, failed, Delete),
      caught(KeepIntent, loading, Missing), caught(KeepIntent, stale, Complete),
      caught(AssumeSlot, directIndex, Back), caught(ReplaceSame, initial(true), SidebarB),
      caught(ReuseDraft, draftIndex, New), caught(DeleteOriginal, behindB, Delete),
    })
  }

  var s: State
  var event: Event
  var command: Command
  var screen: Screen
  var url: Url
  var cursor: int
  action record(t: State, e: Event, c: Command): bool = all {
    s' = t, event' = e, command' = c, screen' = t.view,
    url' = current(t.browser), cursor' = t.browser.pos,
  }
  action init = record(initial(false), Start, Stay)
  action direct = record(initial(true), DirectB, Stay)
  action sample = any { init, direct }
  action send(e: Event): bool = {
    val t = advance(Correct, s, e)
    val c = decide(Correct, s, e)
    all { allowed(s, e), safe(s, e, c, t), record(t, e, c) }
  }
  action step = {
    nondet e = available(s).oneOf()
    send(e)
  }
  action failedA = init.then(send(CardA)).then(send(Fail))
  action cold = record(remoteRoot, DirectA, Stay)
  run directReplaceTest = cold.then(send(Fail)).then(send(CardB)).then(send(Notes))
  run resumeTest = cold.then(send(Recheck)).then(send(Complete)).then(send(Notes))
  run explicitRetryTest = failedA.then(send(Recheck)).then(send(Retry)).then(send(Complete))
  run mismatchTest = cold.then(send(OtherAccount))
  run tombstoneTest = cold.then(send(Tombstone))
  run retryBackTest = record(singleRoot, OnlyB, Stay).then(send(CardB))
    .then(send(DeleteNoId)).then(send(Back)).then(send(RetryCreation))
  run cardTest = failedA.then(send(CardB)).then(send(Back)).then(send(Forward))
  run sidebarTest = failedA.then(send(SidebarB)).then(send(Notes))
  run newTest = failedA.then(send(New)).then(send(Back))
  run deleteTest = failedA.then(send(Delete))
  run missingTest = init.then(send(CardA)).then(send(Missing)).then(send(Complete))
  run retryTest = failedA.then(send(Retry)).then(send(Fail)).then(send(Retry))
    .then(send(Complete)).then(send(Notes))
  run cancelTest = init.then(send(SidebarA)).then(send(Back)).then(send(Complete))
  run forwardTest = init.then(send(CardA)).then(send(Back)).then(send(Forward)).then(send(Complete))
  run firstNewTest = init.then(send(New)).then(send(Notes))
  run firstSidebarTest = init.then(send(SidebarB)).then(send(Notes))
  run directTest = direct.then(send(Notes)).then(send(Back)).then(send(Notes))
  run sameTest = direct.then(send(SidebarB))
  run editorNewTest = direct.then(send(New))
  run repeatNewTest = init.then(send(New)).then(send(Back)).then(send(New))
  run mountedTest = init.then(send(CardB)).then(send(Back)).then(send(CardA)).then(send(Fail)).then(send(Delete))
}
