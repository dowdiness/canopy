module OpeningEdges {
  import OpeningCore.* from "OpeningCore"
  import OpeningScenarios.* from "OpeningScenarios"
  import Paths.* from "Paths"

  type Row = (Event, Editor, bool, int, bool, Effect)
  var suite: Set[List[Row]]

  pure def row(src: State, e: Event, dst: State): Row =
    (e, dst.active, dst.stored, rowCount(dst), canRetry(dst), effectOf(src, e, dst))

  run edgesTest = {
    val roots = Map(initial -> [row(initial, Start, initial)])
    val result = cover(roots, x => available(x), (x,e) => allowed(x, e),
      (x,e) => applyEvent(x, e), (x,e,y) => row(x, e, y))
    all {
      assert(result.exact),
      assert(result.complete and result.states.size() > 0 and result.traces.size() > 0),
      suite' = result.traces,
    }
  }
}
