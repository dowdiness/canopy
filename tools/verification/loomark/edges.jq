def token:
  if type == "boolean" then tostring
  elif .tag then .tag | if test("^[A-Z][A-Za-z0-9_]*$") then . else error("invalid tag") end
  else ."#bigint" | tonumber | tostring end;

.states[0].suite."#set" | map(map(."#tup" | map(token))) | sort | .[] |
"test \"\($model) \(map(.[0]) | join(" "))\" { replay_\($model)([\(map("(" + join(",") + ")") | join(","))], report=true) }"
