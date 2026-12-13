# Keep named cases and each sample through its last new edge.
def edge($i):
  .states[$i-1] as $before | .states[$i] |
  [$before.screen.tag, $before.url.tag, .event.tag, .command.tag, .screen.tag, .url.tag] | join(":");

foreach inputs as $trace ({seen: {}};
  .name = (input_filename | split("/") | last | split(".")[0]) |
  .end = (if .name | endswith("Test") then ($trace.states | length) else 0 end) |
  reduce range(1; $trace.states | length) as $i (.;
    ($trace | edge($i)) as $key |
    if .seen[$key] then . else .seen[$key] = true | .end = ([.end, $i+1] | max) end);
  select(.end > 0) |
  "///|\ntest \"navigation: \(.name)\" { replay_navigation([",
  ($trace.states[:.end][] | "(\(.event.tag), \(.command.tag), \(.screen.tag), \(.url.tag)),"),
  "]) }"
)
