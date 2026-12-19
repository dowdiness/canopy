///|
fn wbtest_parse_json(source : String) -> Json {
  @json.parse(source) catch {
    _ => Json::null()
  }
}

///|
fn feasibility_test_json_string(value : String) -> String {
  Json::string(value).stringify()
}

///|
fn feasibility_test_json_field(json : Json, key : String) -> Json raise {
  match json {
    Object(fields) =>
      match fields.get(key) {
        Some(value) => value
        None => fail("missing JSON field: " + key)
      }
    _ => fail("expected JSON object")
  }
}

///|
fn feasibility_test_attribute(name : String, value : String) -> String {
  "{\"name\":" +
  feasibility_test_json_string(name) +
  ",\"value\":" +
  feasibility_test_json_string(value) +
  "}"
}

///|
fn feasibility_test_component(
  name : String,
  attributes : Array[(String, String)],
  children : Array[String],
) -> String {
  let encoded_attributes = attributes.map(pair => {
    let (attribute_name, value) = pair
    feasibility_test_attribute(attribute_name, value)
  })
  "{\"type\":\"component\",\"name\":" +
  feasibility_test_json_string(name) +
  ",\"attributes\":[" +
  encoded_attributes.join(",") +
  "],\"children\":[" +
  children.join(",") +
  "]}"
}

///|
fn feasibility_test_text(value : String) -> String {
  feasibility_test_component("text", [("value", value)], [])
}

///|
fn feasibility_test_column(field : String, label : String) -> String {
  feasibility_test_component("column", [("field", field), ("label", label)], [])
}

///|
fn feasibility_test_filter(field : String, operator : String) -> String {
  feasibility_test_component(
    "filter",
    [("field", field), ("operator", operator)],
    [],
  )
}

///|
fn feasibility_test_summary(field : String, aggregation : String) -> String {
  feasibility_test_component(
    "summary",
    [("field", field), ("aggregation", aggregation)],
    [],
  )
}

///|
fn feasibility_test_table(
  binding : String,
  selection_key : String,
  children : Array[String],
) -> String {
  feasibility_test_component(
    "table",
    [("data", binding), ("selection", selection_key)],
    children,
  )
}

///|
fn feasibility_test_candidate(
  title : String,
  binding : String,
  selection_key : String,
  columns : Array[(String, String)],
  filter_field : String,
  operator : String,
  summary_field : String,
  aggregation : String,
) -> String {
  let table_children = columns.map(pair => {
    let (field, label) = pair
    feasibility_test_column(field, label)
  })
  table_children.push(feasibility_test_filter(filter_field, operator))
  table_children.push(feasibility_test_summary(summary_field, aggregation))
  feasibility_test_component("stack", [], [
    feasibility_test_text(title),
    feasibility_test_table(binding, selection_key, table_children),
  ])
}

///|
fn feasibility_test_capabilities(
  binding : String,
  fields : Array[String],
  selection_key : String,
  operators : Array[String],
  aggregations : Array[String],
) -> String {
  let encoded_fields = fields.map(feasibility_test_json_string)
  let encoded_operators = operators.map(feasibility_test_json_string)
  let encoded_aggregations = aggregations.map(feasibility_test_json_string)
  "{\"bindings\":[{\"name\":" +
  feasibility_test_json_string(binding) +
  ",\"fields\":[" +
  encoded_fields.join(",") +
  "],\"selectionKeys\":[" +
  feasibility_test_json_string(selection_key) +
  "]}],\"filterOperators\":[" +
  encoded_operators.join(",") +
  "],\"aggregations\":[" +
  encoded_aggregations.join(",") +
  "]}"
}

///|
fn feasibility_test_prepare(
  candidate_json : String,
  capabilities_json : String,
  dataset_json : String,
) -> PreparedFeasibilityCandidate raise {
  match
    prepare_feasibility_candidate(
      candidate_json~,
      capabilities=wbtest_parse_json(capabilities_json),
      dataset=wbtest_parse_json(dataset_json),
    ) {
    Ok(prepared) => prepared
    Err(error) => fail("unexpected preparation error: \{error.message}")
  }
}

///|
fn feasibility_test_assert_error(
  candidate_json : String,
  capabilities_json : String,
  dataset_json : String,
  classification : String,
) -> Unit raise {
  match
    prepare_feasibility_candidate(
      candidate_json~,
      capabilities=wbtest_parse_json(capabilities_json),
      dataset=wbtest_parse_json(dataset_json),
    ) {
    Ok(_) => fail("preparation unexpectedly succeeded")
    Err(error) => assert_eq(error.classification, classification)
  }
}

///|
const ORDERS_DATASET_JSON = "{\"schemaVersion\":1,\"caseId\":\"orders-pending-attention\",\"sourceFormat\":\"json-array\",\"binding\":\"orders\",\"selectionKey\":\"id\",\"fields\":[\"id\",\"name\",\"status\",\"amount\"],\"rows\":[{\"stableKey\":\"ord-1001\",\"values\":[[\"id\",\"ord-1001\"],[\"name\",\"Acme renewal\"],[\"status\",\"paid\"],[\"amount\",1280.5]]},{\"stableKey\":\"ord-1002\",\"values\":[[\"id\",\"ord-1002\"],[\"name\",\"Northstar onboarding\"],[\"status\",\"pending\"],[\"amount\",640]]},{\"stableKey\":\"ord-1003\",\"values\":[[\"id\",\"ord-1003\"],[\"name\",\"Cedar support plan\"],[\"status\",\"paid\"],[\"amount\",315.75]]},{\"stableKey\":\"ord-1004\",\"values\":[[\"id\",\"ord-1004\"],[\"name\",\"Lumen migration\"],[\"status\",\"review\"],[\"amount\",2180]]},{\"stableKey\":\"ord-1005\",\"values\":[[\"id\",\"ord-1005\"],[\"name\",\"Harbor analytics\"],[\"status\",\"paid\"],[\"amount\",890.25]]},{\"stableKey\":\"ord-1006\",\"values\":[[\"id\",\"ord-1006\"],[\"name\",\"Vertex renewal\"],[\"status\",\"pending\"],[\"amount\",1540]]}],\"taskValue\":\"pending\"}"

///|
const INVENTORY_DATASET_JSON = "{\"schemaVersion\":1,\"caseId\":\"inventory-low-stock\",\"sourceFormat\":\"json-nested-items\",\"binding\":\"inventory\",\"selectionKey\":\"sku\",\"fields\":[\"sku\",\"product\",\"category\",\"on_hand\"],\"rows\":[{\"stableKey\":\"sku-001\",\"values\":[[\"sku\",\"sku-001\"],[\"product\",\"Flux capacitor\"],[\"category\",\"components\"],[\"on_hand\",4]]},{\"stableKey\":\"sku-002\",\"values\":[[\"sku\",\"sku-002\"],[\"product\",\"Quantum relay\"],[\"category\",\"components\"],[\"on_hand\",7]]},{\"stableKey\":\"sku-003\",\"values\":[[\"sku\",\"sku-003\"],[\"product\",\"Sensor array\"],[\"category\",\"instruments\"],[\"on_hand\",14]]},{\"stableKey\":\"sku-004\",\"values\":[[\"sku\",\"sku-004\"],[\"product\",\"Thermal coupler\"],[\"category\",\"components\"],[\"on_hand\",22]]}],\"taskValue\":10}"

///|
const INCIDENTS_DATASET_JSON = "{\"schemaVersion\":1,\"caseId\":\"incidents-critical-resolution\",\"sourceFormat\":\"restricted-csv\",\"binding\":\"incidents\",\"selectionKey\":\"incident_id\",\"fields\":[\"incident_id\",\"service\",\"severity\",\"resolution_minutes\"],\"rows\":[{\"stableKey\":\"inc-001\",\"values\":[[\"incident_id\",\"inc-001\"],[\"service\",\"auth-api\"],[\"severity\",\"critical\"],[\"resolution_minutes\",90]]},{\"stableKey\":\"inc-002\",\"values\":[[\"incident_id\",\"inc-002\"],[\"service\",\"billing-worker\"],[\"severity\",\"high\"],[\"resolution_minutes\",45]]},{\"stableKey\":\"inc-003\",\"values\":[[\"incident_id\",\"inc-003\"],[\"service\",\"search-api\"],[\"severity\",\"critical\"],[\"resolution_minutes\",150]]},{\"stableKey\":\"inc-004\",\"values\":[[\"incident_id\",\"inc-004\"],[\"service\",\"analytics\"],[\"severity\",\"medium\"],[\"resolution_minutes\",60]]}],\"taskValue\":\"critical\"}"

///|
fn feasibility_test_orders_capabilities() -> String {
  feasibility_test_capabilities(
    "orders",
    ["id", "name", "status", "amount"],
    "id",
    ["eq", "lt"],
    ["count", "sum", "average", "min", "max"],
  )
}

///|
fn feasibility_test_inventory_capabilities() -> String {
  feasibility_test_capabilities(
    "inventory",
    ["sku", "product", "category", "on_hand"],
    "sku",
    ["eq", "lt"],
    ["count", "sum", "average", "min", "max"],
  )
}

///|
fn feasibility_test_incidents_capabilities() -> String {
  feasibility_test_capabilities(
    "incidents",
    ["incident_id", "service", "severity", "resolution_minutes"],
    "incident_id",
    ["eq", "lt"],
    ["count", "sum", "average", "min", "max"],
  )
}

///|
fn feasibility_test_orders_candidate() -> String {
  feasibility_test_candidate(
    "Pending orders requiring attention",
    "orders",
    "id",
    [("id", "Order"), ("name", "Customer"), ("amount", "Amount")],
    "status",
    "eq",
    "amount",
    "sum",
  )
}

///|
fn feasibility_test_inventory_candidate() -> String {
  feasibility_test_candidate(
    "Inventory below reorder threshold",
    "inventory",
    "sku",
    [("sku", "SKU"), ("product", "Product"), ("on_hand", "On hand")],
    "on_hand",
    "lt",
    "on_hand",
    "sum",
  )
}

///|
fn feasibility_test_incidents_candidate() -> String {
  feasibility_test_candidate(
    "Critical incident resolution",
    "incidents",
    "incident_id",
    [
      ("incident_id", "Incident"),
      ("service", "Service"),
      ("resolution_minutes", "Resolution minutes"),
    ],
    "severity",
    "eq",
    "resolution_minutes",
    "average",
  )
}

///|
test "recorded orders materializes exact generic evidence and safe output" {
  let prepared = feasibility_test_prepare(
    feasibility_test_orders_candidate(),
    feasibility_test_orders_capabilities(),
    ORDERS_DATASET_JSON,
  )
  assert_true(prepared.rubric.passed)
  assert_eq(
    ToJson::to_json(prepared.safe_node).stringify(),
    "{\"type\":\"stack\",\"children\":[{\"type\":\"text\",\"value\":\"Pending orders requiring attention\"},{\"type\":\"panel\",\"children\":[{\"type\":\"text\",\"value\":\"Order: ord-1002\"},{\"type\":\"text\",\"value\":\"Customer: Northstar onboarding\"},{\"type\":\"text\",\"value\":\"Amount: 640\"}]},{\"type\":\"panel\",\"children\":[{\"type\":\"text\",\"value\":\"Order: ord-1006\"},{\"type\":\"text\",\"value\":\"Customer: Vertex renewal\"},{\"type\":\"text\",\"value\":\"Amount: 1540\"}]},{\"type\":\"text\",\"value\":\"sum amount: 2180\"}]}",
  )
  assert_eq(
    prepared.safe_output_sha256,
    "b38921f65f7f8c3ecb366702b6dc7a4e703d99a6dbcdc16e43353a4a11be46e7",
  )
  assert_eq(
    ToJson::to_json(prepared.evidence).stringify(),
    "{\"schemaVersion\":1,\"caseId\":\"orders-pending-attention\",\"sourceFormat\":\"json-array\",\"binding\":\"orders\",\"filter\":{\"field\":\"status\",\"operator\":\"equals\",\"value\":\"pending\"},\"projectedFields\":[\"id\",\"name\",\"amount\"],\"matchedStableKeys\":[\"ord-1002\",\"ord-1006\"],\"summary\":{\"field\":\"amount\",\"aggregation\":\"sum\",\"value\":2180},\"safeOutputSha256\":\"b38921f65f7f8c3ecb366702b6dc7a4e703d99a6dbcdc16e43353a4a11be46e7\"}",
  )
}

///|
test "recorded inventory and incidents preserve source and projection order" {
  let inventory = feasibility_test_prepare(
    feasibility_test_inventory_candidate(),
    feasibility_test_inventory_capabilities(),
    INVENTORY_DATASET_JSON,
  )
  assert_true(inventory.rubric.passed)
  assert_eq(
    inventory.safe_output_sha256,
    "b65291b9a34fdf7987d7b1acb8bb7c6107c2617c4e063f56c5a52f0cdb28db3e",
  )
  assert_eq(
    ToJson::to_json(inventory.evidence).stringify(),
    "{\"schemaVersion\":1,\"caseId\":\"inventory-low-stock\",\"sourceFormat\":\"json-nested-items\",\"binding\":\"inventory\",\"filter\":{\"field\":\"on_hand\",\"operator\":\"less_than\",\"value\":10},\"projectedFields\":[\"sku\",\"product\",\"on_hand\"],\"matchedStableKeys\":[\"sku-001\",\"sku-002\"],\"summary\":{\"field\":\"on_hand\",\"aggregation\":\"sum\",\"value\":11},\"safeOutputSha256\":\"b65291b9a34fdf7987d7b1acb8bb7c6107c2617c4e063f56c5a52f0cdb28db3e\"}",
  )
  let incidents = feasibility_test_prepare(
    feasibility_test_incidents_candidate(),
    feasibility_test_incidents_capabilities(),
    INCIDENTS_DATASET_JSON,
  )
  assert_true(incidents.rubric.passed)
  assert_eq(
    incidents.safe_output_sha256,
    "2c2e3d0fbb0db55022166f79607c7bce44a1b8bd39bac811b20e9bee86e3809f",
  )
  assert_eq(
    ToJson::to_json(incidents.evidence).stringify(),
    "{\"schemaVersion\":1,\"caseId\":\"incidents-critical-resolution\",\"sourceFormat\":\"restricted-csv\",\"binding\":\"incidents\",\"filter\":{\"field\":\"severity\",\"operator\":\"equals\",\"value\":\"critical\"},\"projectedFields\":[\"incident_id\",\"service\",\"resolution_minutes\"],\"matchedStableKeys\":[\"inc-001\",\"inc-003\"],\"summary\":{\"field\":\"resolution_minutes\",\"aggregation\":\"average\",\"value\":120},\"safeOutputSha256\":\"2c2e3d0fbb0db55022166f79607c7bce44a1b8bd39bac811b20e9bee86e3809f\"}",
  )
}

///|
fn feasibility_test_operator_dataset(task_value : String) -> String {
  "{\"schemaVersion\":1,\"caseId\":\"operator-test\",\"sourceFormat\":\"json-array\",\"binding\":\"records\",\"selectionKey\":\"id\",\"fields\":[\"id\",\"text\",\"num\",\"flag\"],\"rows\":[{\"stableKey\":\"a\",\"values\":[[\"id\",\"a\"],[\"text\",\"Alpha Beta\"],[\"num\",1e0],[\"flag\",true]]},{\"stableKey\":\"b\",\"values\":[[\"id\",\"b\"],[\"text\",\"beta\"],[\"num\",2],[\"flag\",false]]},{\"stableKey\":\"c\",\"values\":[[\"id\",\"c\"],[\"text\",\"Gamma\"],[\"num\",3.00],[\"flag\",true]]}],\"taskValue\":" +
  task_value +
  "}"
}

///|
fn feasibility_test_operator_capabilities() -> String {
  feasibility_test_capabilities(
    "records",
    ["id", "text", "num", "flag"],
    "id",
    ["eq", "neq", "contains", "gt", "lt"],
    ["count", "sum", "average", "min", "max"],
  )
}

///|
fn feasibility_test_operator_candidate(
  field : String,
  operator : String,
  aggregation : String,
) -> String {
  feasibility_test_candidate(
    "Operator <proof> & evidence",
    "records",
    "id",
    [("id", "ID"), ("num", "Number")],
    field,
    operator,
    "num",
    aggregation,
  )
}

///|
test "all filter operators preserve exact scalar semantics and source order" {
  let cases : Array[(String, String, String, String)] = [
    ("flag", "eq", "true", "[\"a\",\"c\"]"),
    ("flag", "neq", "true", "[\"b\"]"),
    ("text", "contains", "\"BETA\"", "[\"a\",\"b\"]"),
    ("num", "gt", "2", "[\"c\"]"),
    ("num", "lt", "2", "[\"a\"]"),
  ]
  for item in cases {
    let (field, operator, task_value, expected_keys) = item
    let prepared = feasibility_test_prepare(
      feasibility_test_operator_candidate(field, operator, "count"),
      feasibility_test_operator_capabilities(),
      feasibility_test_operator_dataset(task_value),
    )
    let evidence = ToJson::to_json(prepared.evidence)
    assert_eq(
      feasibility_test_json_field(evidence, "matchedStableKeys").stringify(),
      expected_keys,
    )
  }
}

///|
test "count accepts a non-numeric summary field" {
  let candidate = feasibility_test_candidate(
    "Count records",
    "records",
    "id",
    [("id", "ID"), ("text", "Text")],
    "flag",
    "eq",
    "text",
    "count",
  )
  let prepared = feasibility_test_prepare(
    candidate,
    feasibility_test_operator_capabilities(),
    feasibility_test_operator_dataset("true"),
  )
  let evidence = ToJson::to_json(prepared.evidence)
  let summary = feasibility_test_json_field(evidence, "summary")
  assert_eq(feasibility_test_json_field(summary, "value").stringify(), "2")
}

///|
test "all aggregations normalize number spelling and empty numeric sets" {
  let cases : Array[(String, String)] = [
    ("count", "2"),
    ("sum", "4"),
    ("average", "2"),
    ("min", "1"),
    ("max", "3"),
  ]
  for item in cases {
    let (aggregation, expected_value) = item
    let prepared = feasibility_test_prepare(
      feasibility_test_operator_candidate("flag", "eq", aggregation),
      feasibility_test_operator_capabilities(),
      feasibility_test_operator_dataset("true"),
    )
    let evidence = ToJson::to_json(prepared.evidence)
    let summary = feasibility_test_json_field(evidence, "summary")
    assert_eq(
      feasibility_test_json_field(summary, "value").stringify(),
      expected_value,
    )
    assert_false(
      ToJson::to_json(prepared.safe_node).stringify().contains("1e0"),
    )
    assert_false(
      ToJson::to_json(prepared.safe_node).stringify().contains("3.00"),
    )
  }
  let empty = feasibility_test_prepare(
    feasibility_test_operator_candidate("text", "eq", "sum"),
    feasibility_test_operator_capabilities(),
    feasibility_test_operator_dataset("\"missing\""),
  )
  let empty_evidence = ToJson::to_json(empty.evidence)
  let empty_summary = feasibility_test_json_field(empty_evidence, "summary")
  assert_eq(
    feasibility_test_json_field(empty_summary, "value").stringify(),
    "null",
  )
}

///|
test "non-finite inputs and aggregate overflow fail before evidence" {
  let candidate = feasibility_test_operator_candidate("flag", "eq", "sum")
  let capabilities = feasibility_test_operator_capabilities()
  let non_finite = feasibility_test_operator_dataset("true").replace_all(
    old="1e0",
    new="1e309",
  )
  feasibility_test_assert_error(
    candidate, capabilities, non_finite, "dataset_decode_error",
  )
  let overflow = feasibility_test_operator_dataset("true")
    .replace_all(old="1e0", new="1e308")
    .replace_all(old="3.00", new="1e308")
  feasibility_test_assert_error(
    candidate, capabilities, overflow, "materialization_error",
  )
}

///|
test "normalized dataset rejects schema identity order and capability drift" {
  let candidate = feasibility_test_orders_candidate()
  let capabilities = feasibility_test_orders_capabilities()
  let cases = [
    ORDERS_DATASET_JSON.replace_all(
      old="\"schemaVersion\":1",
      new="\"schemaVersion\":2",
    ),
    ORDERS_DATASET_JSON.replace_all(
      old="\"taskValue\":\"pending\"",
      new="\"extra\":true,\"taskValue\":\"pending\"",
    ),
    ORDERS_DATASET_JSON.replace_all(
      old="\"stableKey\":\"ord-1001\"",
      new="\"stableKey\":\"\"",
    ),
    ORDERS_DATASET_JSON.replace_all(
      old="\"stableKey\":\"ord-1002\"",
      new="\"stableKey\":\"ord-1001\"",
    ),
    ORDERS_DATASET_JSON.replace_all(
      old="[\"id\",\"ord-1001\"]",
      new="[\"id\",\"wrong\"]",
    ),
    ORDERS_DATASET_JSON.replace_all(
      old="[\"status\",\"paid\"],[\"amount\",1280.5]",
      new="[\"amount\",1280.5],[\"status\",\"paid\"]",
    ),
    ORDERS_DATASET_JSON.replace_all(
      old="[\"amount\",1280.5]",
      new="[\"status\",\"paid\"]",
    ),
  ]
  for dataset in cases {
    feasibility_test_assert_error(
      candidate, capabilities, dataset, "dataset_decode_error",
    )
  }
  feasibility_test_assert_error(
    candidate,
    feasibility_test_capabilities(
      "orders",
      ["id", "name", "amount", "status"],
      "id",
      ["eq", "lt"],
      ["count", "sum", "average", "min", "max"],
    ),
    ORDERS_DATASET_JSON,
    "capability_decode_error",
  )
}

///|
test "candidate decode validation and direct topology fail closed" {
  let capabilities = feasibility_test_orders_capabilities()
  feasibility_test_assert_error(
    "not json",
    capabilities,
    ORDERS_DATASET_JSON,
    "candidate_decode_error",
  )
  feasibility_test_assert_error(
    feasibility_test_orders_candidate(),
    "{}",
    ORDERS_DATASET_JSON,
    "capability_decode_error",
  )
  let disallowed_field = feasibility_test_candidate(
    "Unsafe",
    "orders",
    "id",
    [("missing", "Missing"), ("name", "Name")],
    "status",
    "eq",
    "amount",
    "sum",
  )
  feasibility_test_assert_error(
    disallowed_field,
    capabilities,
    ORDERS_DATASET_JSON,
    "candidate_validation_error",
  )
  let title = feasibility_test_text("Title")
  let columns = [
    feasibility_test_column("id", "ID"),
    feasibility_test_column("name", "Name"),
  ]
  let filter = feasibility_test_filter("status", "eq")
  let summary = feasibility_test_summary("amount", "sum")
  let table = feasibility_test_table(
    "orders",
    "id",
    columns + [filter, summary],
  )
  let cases = [
    feasibility_test_component("panel", [], [title, table]),
    feasibility_test_component("stack", [], [table]),
    feasibility_test_component("stack", [], [table, title]),
    feasibility_test_component("stack", [], [
      title,
      table,
      feasibility_test_text("extra"),
    ]),
    feasibility_test_component("stack", [], [
      title,
      feasibility_test_table("orders", "id", [columns[0], filter, summary]),
    ]),
    feasibility_test_component("stack", [], [
      title,
      feasibility_test_table("orders", "id", [
        columns[0],
        columns[0],
        filter,
        summary,
      ]),
    ]),
    feasibility_test_component("stack", [], [
      title,
      feasibility_test_table(
        "orders",
        "id",
        columns + [filter, filter, summary],
      ),
    ]),
    feasibility_test_component("stack", [], [
      title,
      feasibility_test_table("orders", "id", columns + [summary, filter]),
    ]),
  ]
  for malformed in cases {
    feasibility_test_assert_error(
      malformed,
      capabilities,
      ORDERS_DATASET_JSON,
      "materialization_error",
    )
  }
}

///|
test "duplicate projected columns fail the frozen topology" {
  let duplicate = feasibility_test_candidate(
    "Pending orders",
    "orders",
    "id",
    [("id", "Order"), ("id", "Duplicate")],
    "status",
    "eq",
    "amount",
    "sum",
  )
  feasibility_test_assert_error(
    duplicate,
    feasibility_test_orders_capabilities(),
    ORDERS_DATASET_JSON,
    "materialization_error",
  )
}

///|
test "task-wrong candidates materialize generically but fail the separate rubric" {
  let candidate = feasibility_test_candidate(
    "Pending orders",
    "orders",
    "id",
    [("id", "Order"), ("name", "Customer")],
    "status",
    "contains",
    "amount",
    "sum",
  )
  let capabilities = feasibility_test_capabilities(
    "orders",
    ["id", "name", "status", "amount"],
    "id",
    ["eq", "contains"],
    ["sum"],
  )
  let prepared = feasibility_test_prepare(
    candidate,
    capabilities,
    ORDERS_DATASET_JSON,
  )
  assert_false(prepared.rubric.passed)
  assert_true(
    ToJson::to_json(prepared.evidence).stringify().contains("matchedStableKeys"),
  )
}

///|
test "evaluate-only and commit share preparation while rubric gates session effects" {
  install_session_test_document()
  let candidate = feasibility_test_orders_candidate()
  let capabilities = feasibility_test_orders_capabilities()
  let eval_opts = @js.object()
  eval_opts.set("rawCandidate", @js.any(candidate))
  eval_opts.set(
    "capabilities",
    @genui_internal.json_to_js(wbtest_parse_json(capabilities)),
  )
  eval_opts.set(
    "dataset",
    @genui_internal.json_to_js(wbtest_parse_json(ORDERS_DATASET_JSON)),
  )
  let evaluated = evaluate_feasibility(eval_opts)
  assert_eq(evaluated.get("session").type_of(), "undefined")
  assert_eq(evaluated.get("classification").to_str(), "success")
  let session_opts = @js.object()
  session_opts.set("source", @js.any("<div>initial</div>"))
  session_opts.set(
    "container",
    @js.global()
    .get("document")
    .call("getElementById", [@js.any("session-root-a")]),
  )
  let created_session = @jsx_ffi.create_session(session_opts)
  let session_handle = created_session.get("session")
  let session = @genui_internal.extract_session_handle(session_handle) catch {
    _ => fail("expected valid session bridge")
  }
  let committed = commit_feasibility_candidate(
    session,
    1,
    candidate,
    wbtest_parse_json(capabilities),
    wbtest_parse_json(ORDERS_DATASET_JSON),
  )
  assert_eq(
    committed.get("classification").to_str(),
    evaluated.get("classification").to_str(),
  )
  assert_eq(
    committed.get("evidence").stringify(),
    evaluated.get("evidence").stringify(),
  )
  assert_eq(
    committed.get("rubric").stringify(),
    evaluated.get("rubric").stringify(),
  )
  assert_eq(
    committed.get("safeOutputSha256").to_str(),
    evaluated.get("safeOutputSha256").to_str(),
  )
  assert_true(committed.get("session").get("success").cast())
  assert_eq(committed.get("session").get("revision").cast(), 2)
  let wrong = feasibility_test_candidate(
    "Wrong",
    "orders",
    "id",
    [("id", "Order"), ("name", "Customer")],
    "status",
    "eq",
    "amount",
    "sum",
  )
  let blocked = commit_feasibility_candidate(
    session,
    2,
    wrong,
    wbtest_parse_json(capabilities),
    wbtest_parse_json(ORDERS_DATASET_JSON),
  )
  assert_false(blocked.get("success").cast())
  assert_eq(blocked.get("classification").to_str(), "rubric_failure")
  assert_eq(blocked.get("error").get("code").to_str(), "RubricFailure")
  assert_eq(blocked.get("session").type_of(), "undefined")
  guard session.inspect() is Open(revision~, ..) else {
    fail("expected live session")
  }
  assert_eq(revision, 2)
  let stale = commit_feasibility_candidate(
    session,
    1,
    candidate,
    wbtest_parse_json(capabilities),
    wbtest_parse_json(ORDERS_DATASET_JSON),
  )
  assert_false(stale.get("success").cast())
  assert_eq(stale.get("classification").to_str(), "replay_mismatch")
  assert_eq(stale.get("error").get("code").to_str(), "BaseRevisionMismatch")
  assert_false(stale.get("session").get("success").cast())
  assert_eq(
    stale.get("session").get("error").get("code").to_str(),
    "BaseRevisionMismatch",
  )
  let _ = session_handle.call("close", [])
  let closed = commit_feasibility_candidate(
    session,
    2,
    candidate,
    wbtest_parse_json(capabilities),
    wbtest_parse_json(ORDERS_DATASET_JSON),
  )
  assert_false(closed.get("success").cast())
  assert_eq(closed.get("classification").to_str(), "commit_failure")
  assert_eq(closed.get("error").get("code").to_str(), "SessionClosed")
  assert_false(closed.get("session").get("success").cast())
}
