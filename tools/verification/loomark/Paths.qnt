module Paths {
  // One shortest witness per state. Only expand the previous frontier so
  // that discoveries in this round cannot lengthen another state's witness.
  pure def cover(roots, choicesFor, allowed, move, observe) = {
    val result = 1.to(16).fold({ paths: roots, frontier: roots.keys() }, (acc, _) => {
      val paths = acc.frontier.fold(acc.paths, (known, src) =>
        choicesFor(src).fold(known, (seen, e) => {
          val dst = move(src, e)
          if (seen.keys().contains(dst)) seen
          else seen.put(dst, acc.paths.get(src).append(observe(src, e, dst)))
        }))
      { paths: paths, frontier: paths.keys().exclude(acc.paths.keys()) }
    })
    // Include edges back to known states, including self-loops. The bound
    // limits work, not coverage: a nonempty frontier is a test failure.
    val states = result.paths.keys()
    // Include root events even when no transition offers them.
    val starts = roots.keys().map(s => roots.get(s).head()._1)
    val alphabet = states.map(s => choicesFor(s)).flatten().union(starts)
    val exact = states.forall(s => choicesFor(s) == alphabet.filter(e => allowed(s, e)))
    val traces = states.map(src => choicesFor(src).map(e =>
      result.paths.get(src).append(observe(src, e, move(src, e))))).flatten()
    { complete: result.frontier.size() == 0, exact: exact, states: states, traces: traces }
  }
}
