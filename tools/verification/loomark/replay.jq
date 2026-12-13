# Keep every named case, then only samples that exercise a new transition.
def edges:
  .states as $s | range(1; $s | length) as $i |
  [$s[$i-1].s.phase.tag, $s[$i].event.tag, $s[$i].s.phase.tag, $s[$i].s.wanted] | join(":");

foreach inputs as $trace ({seen: {}};
  .name = (input_filename | split("/") | last | split(".")[0]) |
  .keep = ((.name | endswith("Test")) or (.seen as $seen | any($trace | edges; $seen[.] == null))) |
  reduce ($trace | edges) as $edge (.; .seen[$edge] = true);
  select(.keep) |
  "///|\ntest \"opening: \(.name)\" { replay_opening([",
  ($trace.states[] | "(\(.event.tag), \(.s.active.tag), \(.s.baseline."#bigint"), \(.s.retained."#bigint"), \(.rows."#bigint"), \(.retry), \(.effect.tag)),"),
  "]) }"
)
