module Startup {
  type Event = Ready | Match | Mismatch | Found | Missing | Unavailable | Back
  type View = Resolving | Discovering | Offline | Loading | Editor | Index
  type Command = Stay | Replace
  type Fault = Correct | GuessAccount | WaitForCatalog | SkipDiscovery | LoseFound
             | AssumeMissing | TrustMismatch | KeepMissing | IgnoreBack
  type State = { view: View, command: Command }

  pure val initial = { view: Resolving, command: Stay }
  pure def advance(f: Fault, saved: bool, s: State, e: Event): State = {
    val home = { view: Index, command: Replace }
    if (s.view == Index or s.view == Editor) { ...s, command: Stay }
    else match e {
      | Ready => if (f == GuessAccount and saved) { ...s, view: Editor } else s
      | Match => if (saved and f != WaitForCatalog) { ...s, view: Editor }
                 else if (f == SkipDiscovery) home else { ...s, view: Discovering }
      | Mismatch => if (f == TrustMismatch and saved) { ...s, view: Editor }
                    else { ...s, view: Discovering }
      | Found => if (f == LoseFound) s else { ...s, view: Loading }
      | Missing => if (f == KeepMissing) s else home
      | Unavailable => if (f == AssumeMissing) home else { ...s, view: Offline }
      | Back => if (f == IgnoreBack) s else { ...s, view: Index }
    }
  }

  // Insert browser Back before any response. Subsequent callbacks still arrive.
  pure def safe(f: Fault, saved: bool, account: Event, result: Event, cancel: int): bool = {
    val ready = advance(f, saved, initial, Ready)
    val lookup = if (cancel == 1) advance(f, saved, ready, Back) else ready
    val identified = advance(f, saved, lookup, account)
    val discovery = if (cancel == 2) advance(f, saved, identified, Back) else identified
    val done = advance(f, saved, discovery, result)
    val stay = { view: Index, command: Stay }
    val home = { view: Index, command: Replace }
    // The device shows a saved copy only to the account that it belongs to.
    val opens = saved and account == Match
    and {
      ready == initial,
      advance(f, saved, lookup, Unavailable) == (if (cancel == 1) stay else { view: Offline, command: Stay }),
      identified == (if (cancel == 1) stay else { view: if (opens) Editor else Discovering, command: Stay }),
      done == (if (cancel != 0) stay
        else if (opens) { view: Editor, command: Stay }
        else if (result == Missing) home
        else { view: if (result == Found) Loading else Offline, command: Stay }),
    }
  }

  pure def passes(f: Fault): bool = Set(false, true).forall(saved =>
    Set(Match, Mismatch).forall(account => Set(Found, Missing, Unavailable).forall(result =>
      0.to(2).forall(cancel => (cancel != 2 or not(saved and account == Match))
        implies safe(f, saved, account, result, cancel)))))

  run startupTest = assert(passes(Correct))
  run mutationsTest = assert(Set(GuessAccount, WaitForCatalog, SkipDiscovery, LoseFound,
    AssumeMissing, TrustMismatch, KeepMissing, IgnoreBack).forall(f => not(passes(f))))
}
