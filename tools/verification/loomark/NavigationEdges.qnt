module NavigationEdges {
  import Navigation.* from "Navigation"
  import Paths.* from "Paths"

  type Row = (Event, Command, Screen, Url)
  var suite: Set[List[Row]]

  pure def startRow(state: State, e: Event): List[Row] =
    [(e, Stay, state.view, current(state.browser))]

  run edgesTest = {
    val roots = Map(initial(false) -> startRow(initial(false), Start),
                    initial(true) -> startRow(initial(true), DirectB),
                    singleRoot -> startRow(singleRoot, OnlyB), remoteRoot -> startRow(remoteRoot, DirectA))
    val result = cover(roots, x => available(x), (x,e) => allowed(x, e),
      (x,e) => advance(Correct, x, e), (x,e,y) => (e, decide(Correct, x, e), y.view, current(y.browser)))
    all {
      assert(result.exact),
      assert(result.complete and result.states.size() == 309 and result.traces.size() == 1327),
      assert(result.states.forall(s => available(s).forall(e => {
        val t = advance(Correct, s, e)
        result.states.contains(t) and safe(s, e, decide(Correct, s, e), t)
      }))),
      suite' = result.traces,
    }
  }
}
