///|
/// A frozen dataset scalar. String spelling is preserved for display and hash
/// stability; numbers remain numeric for filters and aggregations.
#derive(Eq)
priv enum FeasibilityScalar {
  Text(String)
  Number(Double)
  Boolean(Bool)
  Null
}

///|
impl ToJson for FeasibilityScalar with fn to_json(self) {
  match self {
    Text(value) => Json::string(value)
    Number(value) => Json::number(value)
    Boolean(value) => Json::boolean(value)
    Null => Json::null()
  }
}

///|
priv suberror FeasibilityError {
  DatasetDecode(String)
  Materialization(String)
}

///|
priv struct FeasibilityDatasetRow {
  stable_key : String
  values : Array[(String, FeasibilityScalar)]
}

///|
priv struct FeasibilityDataset {
  schema_version : Int32
  case_id : String
  source_format : String
  binding : String
  selection_key : String
  fields : Array[String]
  rows : Array[FeasibilityDatasetRow]
  task_value : FeasibilityScalar
}

///|
const GENUI_MAX_FEASIBILITY_DATASET_LENGTH : Int32 = 1024 * 1024

///|
const GENUI_MAX_FEASIBILITY_ROWS : Int32 = 4096

///|
fn feasibility_exact_object(
  json : Json,
  keys : Array[String],
  label : String,
) -> Map[String, Json] raise FeasibilityError {
  guard json is Json::Object(fields) else {
    raise DatasetDecode(label + " must be an object")
  }
  guard fields.length() == keys.length() &&
    keys.all(key => fields.contains(key)) else {
    raise DatasetDecode(label + " has an invalid property set")
  }
  fields
}

///|
fn feasibility_json_string_field(
  fields : Map[String, Json],
  key : String,
) -> String raise FeasibilityError {
  match fields.get(key) {
    Some(Json::String(value)) if !value.is_empty() => value
    _ => raise DatasetDecode(key + " must be a non-empty string")
  }
}

///|
fn feasibility_json_string_array(
  json : Json,
  label : String,
) -> Array[String] raise FeasibilityError {
  guard json is Json::Array(values) else {
    raise DatasetDecode(label + " must be an array")
  }
  guard !values.is_empty() && values.length() <= GENUI_MAX_CAPABILITY_FIELDS else {
    raise DatasetDecode(label + " has an invalid count")
  }
  let result : Array[String] = []
  let seen : Set[String] = Set([])
  for value in values {
    guard value is Json::String(text) && !text.is_empty() else {
      raise DatasetDecode(label + " must contain non-empty strings")
    }
    guard seen.insert_and_check(text) else {
      raise DatasetDecode(label + " contains a duplicate")
    }
    result.push(text)
  }
  result
}

///|
fn feasibility_decode_scalar(
  json : Json,
) -> FeasibilityScalar raise FeasibilityError {
  match json {
    Json::String(value) => Text(value)
    Json::Number(value, ..) => {
      guard !value.is_nan() && !value.is_inf() else {
        raise DatasetDecode("number must be finite")
      }
      Number(value)
    }
    Json::True => Boolean(true)
    Json::False => Boolean(false)
    Json::Null => Null
    _ =>
      raise DatasetDecode(
        "dataset scalars must be string, number, boolean, or null",
      )
  }
}

///|
fn feasibility_decode_row(
  json : Json,
  fields : Array[String],
  selection_key : String,
) -> FeasibilityDatasetRow raise FeasibilityError {
  let object = feasibility_exact_object(
    json,
    ["stable_key", "values"],
    "dataset row",
  )
  let stable_key = feasibility_json_string_field(object, "stable_key")
  guard object.get("values") is Some(Json::Array(pairs)) else {
    raise DatasetDecode("row values must be an array")
  }
  guard pairs.length() == fields.length() else {
    raise DatasetDecode("row values must cover every declared field")
  }
  let values : Array[(String, FeasibilityScalar)] = []
  let seen : Set[String] = Set([])
  for index, pair in pairs {
    guard pair is Json::Array(items) && items.length() == 2 else {
      raise DatasetDecode("row value must be a two-element field/scalar pair")
    }
    guard items[0] is Json::String(name) && !name.is_empty() else {
      raise DatasetDecode("row field name must be a non-empty string")
    }
    guard seen.insert_and_check(name) else {
      raise DatasetDecode("row contains a duplicate field")
    }
    guard name == fields[index] else {
      raise DatasetDecode(
        "row field order differs from the dataset declaration",
      )
    }
    let scalar = feasibility_decode_scalar(items[1])
    values.push((name, scalar))
  }
  let selection = values.iter().find_first(pair => pair.0 == selection_key)
  guard selection is Some((_, Text(value))) && value == stable_key else {
    raise DatasetDecode("row selection value must equal its stable key")
  }
  { stable_key, values, }
}

///|
fn decode_feasibility_dataset(
  source : String,
) -> FeasibilityDataset raise FeasibilityError {
  guard source.length() <= GENUI_MAX_FEASIBILITY_DATASET_LENGTH else {
    raise DatasetDecode("dataset JSON exceeds the feasibility limit")
  }
  let json = @json.parse(source) catch {
    _ => raise DatasetDecode("dataset JSON is invalid")
  }
  let object = feasibility_exact_object(
    json,
    [
      "schema_version", "case_id", "source_format", "binding", "selection_key", "fields",
      "rows", "task_value",
    ],
    "dataset",
  )
  let schema_version = match object.get("schema_version") {
    Some(Json::Number(value, ..)) if value == 1.0 => 1
    _ => raise DatasetDecode("dataset schema_version must be 1")
  }
  let case_id = feasibility_json_string_field(object, "case_id")
  let source_format = match
    feasibility_json_string_field(object, "source_format") {
    "json-array" | "json-nested-items" | "restricted-csv" as value => value
    _ => raise DatasetDecode("dataset source_format is unsupported")
  }
  let binding = feasibility_json_string_field(object, "binding")
  let selection_key = feasibility_json_string_field(object, "selection_key")
  guard object.get("fields") is Some(raw_fields) else {
    raise DatasetDecode("dataset fields are missing")
  }
  let fields = feasibility_json_string_array(raw_fields, "dataset fields")
  guard fields.contains(selection_key) else {
    raise DatasetDecode("dataset fields must contain the selection key")
  }
  guard object.get("rows") is Some(Json::Array(row_values)) else {
    raise DatasetDecode("dataset rows must be an array")
  }
  guard row_values.length() <= GENUI_MAX_FEASIBILITY_ROWS else {
    raise DatasetDecode("dataset row count exceeds the feasibility limit")
  }
  let rows : Array[FeasibilityDatasetRow] = []
  let stable_keys : Set[String] = Set([])
  for row_json in row_values {
    let row = feasibility_decode_row(row_json, fields, selection_key)
    guard stable_keys.insert_and_check(row.stable_key) else {
      raise DatasetDecode("dataset contains a duplicate stable key")
    }
    rows.push(row)
  }
  guard object.get("task_value") is Some(raw_task_value) else {
    raise DatasetDecode("dataset task_value is missing")
  }
  let task_value = feasibility_decode_scalar(raw_task_value)
  {
    schema_version,
    case_id,
    source_format,
    binding,
    selection_key,
    fields,
    rows,
    task_value,
  }
}

///|
priv enum FeasibilitySummaryValue {
  Numeric(Double)
  Empty
}

///|
impl ToJson for FeasibilitySummaryValue with fn to_json(self) {
  match self {
    Numeric(value) => Json::number(value)
    Empty => Json::null()
  }
}

///|
priv struct FeasibilitySummary {
  field : String
  aggregation : @genui.GenerativeUiAggregation
  value : FeasibilitySummaryValue
}

///|
impl ToJson for FeasibilitySummary with fn to_json(self) {
  Json::object({
    "field": Json::string(self.field),
    "aggregation": Json::string(feasibility_aggregation_name(self.aggregation)),
    "value": ToJson::to_json(self.value),
  })
}

///|
#derive(Debug)
priv enum FeasibilitySafeNode {
  Stack(Array[FeasibilitySafeNode])
  Panel(Array[FeasibilitySafeNode])
  Text(String)
}

///|
impl ToJson for FeasibilitySafeNode with fn to_json(self) {
  match self {
    Stack(children) =>
      Json::object({
        "type": Json::string("stack"),
        "children": Json::array(children.map(ToJson::to_json)),
      })
    Panel(children) =>
      Json::object({
        "type": Json::string("panel"),
        "children": Json::array(children.map(ToJson::to_json)),
      })
    Text(value) =>
      Json::object({
        "type": Json::string("text"),
        "value": Json::string(value),
      })
  }
}

///|
priv struct MaterializedFeasibilityCandidate {
  candidate : @genui.GenerativeUiCandidate
  safe_node : FeasibilitySafeNode
  safe_output_sha256 : String
  matched_stable_keys : Array[String]
  projected_fields : Array[String]
  summary : FeasibilitySummary
}

///|
fn feasibility_scalar_text(value : FeasibilityScalar) -> String {
  match value {
    Text(value) => value
    Number(value) => value.to_string()
    Boolean(value) => if value { "true" } else { "false" }
    Null => "null"
  }
}

///|
fn feasibility_row_value(
  row : FeasibilityDatasetRow,
  field : String,
) -> FeasibilityScalar? {
  for pair in row.values {
    let (name, value) = pair
    if name == field {
      return Some(value)
    }
  }
  None
}

///|
fn feasibility_filter_matches(
  row : FeasibilityDatasetRow,
  field : String,
  operator : @genui.GenerativeUiFilterOperator,
  task_value : FeasibilityScalar,
) -> Bool {
  match feasibility_row_value(row, field) {
    None => false
    Some(value) =>
      match operator {
        Equal => value == task_value
        NotEqual => value != task_value
        Contains =>
          match (value, task_value) {
            (Text(value), Text(fragment)) =>
              value.to_lower().contains(fragment.to_lower())
            _ => false
          }
        GreaterThan =>
          match (value, task_value) {
            (Number(value), Number(limit)) => value > limit
            _ => false
          }
        LessThan =>
          match (value, task_value) {
            (Number(value), Number(limit)) => value < limit
            _ => false
          }
      }
  }
}

///|
fn feasibility_summary_value(
  rows : Array[FeasibilityDatasetRow],
  field : String,
  aggregation : @genui.GenerativeUiAggregation,
) -> FeasibilitySummaryValue raise FeasibilityError {
  guard aggregation != Count else { return Numeric(rows.length().to_double()) }
  let values : Array[Double] = []
  for row in rows {
    match feasibility_row_value(row, field) {
      Some(Number(value)) => values.push(value)
      _ =>
        raise Materialization(
          "summary field is missing or non-numeric: " + field,
        )
    }
  }
  if values.is_empty() {
    return Empty
  }
  let value = match aggregation {
    Count => values.length().to_double()
    Sum => values.fold(init=0.0, (total, value) => total + value)
    Average =>
      values.fold(init=0.0, (total, value) => total + value) /
      values.length().to_double()
    Minimum =>
      values.fold(init=values[0], (left, right) => Double::min(left, right))
    Maximum =>
      values.fold(init=values[0], (left, right) => Double::max(left, right))
  }
  guard !value.is_nan() && !value.is_inf() else {
    raise Materialization("summary result is not finite")
  }
  Numeric(value)
}

///|
fn feasibility_aggregation_name(
  aggregation : @genui.GenerativeUiAggregation,
) -> String {
  match aggregation {
    Count => "count"
    Sum => "sum"
    Average => "average"
    Minimum => "minimum"
    Maximum => "maximum"
  }
}

///|
fn feasibility_summary_text(summary : FeasibilitySummary) -> String {
  let value = match summary.value {
    Numeric(value) => value.to_string()
    Empty => "null"
  }
  feasibility_aggregation_name(summary.aggregation) +
  " " +
  summary.field +
  ": " +
  value
}

///|
fn feasibility_materialize_table(
  binding : @genui.GenerativeUiDataBinding,
  selection_key : @genui.GenerativeUiSelectionKey?,
  children : Array[@genui.GenerativeUiCandidateNode],
  dataset : FeasibilityDataset,
) -> (
  Array[FeasibilitySafeNode],
  Array[String],
  Array[String],
  FeasibilitySummary,
) raise FeasibilityError {
  guard binding.to_string() == dataset.binding else {
    raise Materialization("candidate binding does not match the frozen dataset")
  }
  guard selection_key is Some(selection_key) else {
    raise Materialization("candidate table requires a selection key")
  }
  guard selection_key.to_string() == dataset.selection_key else {
    raise Materialization(
      "candidate selection key does not match the frozen dataset",
    )
  }
  guard children.length() >= 4 && children.length() <= 6 else {
    raise Materialization(
      "candidate table must contain two to four columns, one filter, and one summary",
    )
  }
  let column_count = children.length() - 2
  let column_fields : Set[String] = Set([])
  for index in 0..<column_count {
    guard children[index]
      is @genui.GenerativeUiCandidateNode::Column(field~, ..) else {
      raise Materialization(
        "candidate table columns must precede the filter and summary",
      )
    }
    guard column_fields.insert_and_check(field.to_string()) else {
      raise Materialization("candidate table contains a duplicate column field")
    }
  }
  guard children[column_count] is @genui.GenerativeUiCandidateNode::Filter(_) else {
    raise Materialization("candidate table filter must follow its columns")
  }
  guard children[column_count + 1]
    is @genui.GenerativeUiCandidateNode::Summary(_) else {
    raise Materialization("candidate table summary must follow its filter")
  }
  let columns : Array[(String, String)] = [
    for child in children if child
    is @genui.GenerativeUiCandidateNode::Column(field~, label~) => {
      (
        field.to_string(),
        match label {
          Some(label) => label
          None => field.to_string()
        },
      )
    }
  ]
  let filters : Array[(String, @genui.GenerativeUiFilterOperator)] = [
    for child in children if child
    is @genui.GenerativeUiCandidateNode::Filter(field~, operator~) => {
      (field.to_string(), operator)
    }
  ]
  let summaries : Array[(String, @genui.GenerativeUiAggregation)] = [
    for child in children if child
    is @genui.GenerativeUiCandidateNode::Summary(field~, aggregation~) => {
      (field.to_string(), aggregation)
    }
  ]
  guard filters.length() == 1 else {
    raise Materialization("candidate table must contain one filter")
  }
  guard summaries.length() == 1 else {
    raise Materialization("candidate table must contain one summary")
  }
  let (filter_field, filter_operator) = filters[0]
  let matched_rows = dataset.rows.filter(row => {
    feasibility_filter_matches(
      row,
      filter_field,
      filter_operator,
      dataset.task_value,
    )
  })
  let safe_rows : Array[FeasibilitySafeNode] = matched_rows.map(row => {
    Panel(
      columns.map(column => {
        let (field, label) = column
        let value = feasibility_row_value(row, field).unwrap()
        Text(label + ": " + feasibility_scalar_text(value))
      }),
    )
  })
  let (summary_field, summary_aggregation) = summaries[0]
  let summary_value = feasibility_summary_value(
    matched_rows, summary_field, summary_aggregation,
  )
  let summary : FeasibilitySummary = {
    field: summary_field,
    aggregation: summary_aggregation,
    value: summary_value,
  }
  let materialized = safe_rows.copy()
  materialized.push(Text(feasibility_summary_text(summary)))
  (
    materialized,
    matched_rows.map(row => row.stable_key),
    columns.map(column => column.0),
    summary,
  )
}

///|
fn feasibility_materialize_node(
  node : @genui.GenerativeUiCandidateNode,
  dataset : FeasibilityDataset,
) -> (
  Array[FeasibilitySafeNode],
  Array[String],
  Array[String],
  FeasibilitySummary?,
) raise FeasibilityError {
  match node {
    Stack(children~) | Panel(children~) => {
      let materialized_children : Array[FeasibilitySafeNode] = []
      let matched_stable_keys : Array[String] = []
      let projected_fields : Array[String] = []
      let mut summary : FeasibilitySummary? = None
      for child in children {
        let (nodes, keys, fields, child_summary) = feasibility_materialize_node(
          child, dataset,
        )
        materialized_children.append(nodes)
        matched_stable_keys.append(keys)
        projected_fields.append(fields)
        match child_summary {
          Some(value) => summary = Some(value)
          None => ()
        }
      }
      let container = if node is Stack(_) {
        Stack(materialized_children)
      } else {
        Panel(materialized_children)
      }
      ([container], matched_stable_keys, projected_fields, summary)
    }
    Text(value~) => ([Text(value)], [], [], None)
    Table(binding~, selection_key~, children~) => {
      let (nodes, keys, fields, summary) = feasibility_materialize_table(
        binding, selection_key, children, dataset,
      )
      (nodes, keys, fields, Some(summary))
    }
    Column(_) | Filter(_) | Summary(_) =>
      raise Materialization("table-only component appears outside a table")
  }
}

///|
fn feasibility_safe_node_to_raw(
  node : FeasibilitySafeNode,
) -> @genui.GenerativeUiRawNode {
  match node {
    Stack(children) =>
      @genui.GenerativeUiRawNode::Component(
        name="stack",
        attributes=[],
        children=children.map(feasibility_safe_node_to_raw),
      )
    Panel(children) =>
      @genui.GenerativeUiRawNode::Component(
        name="panel",
        attributes=[],
        children=children.map(feasibility_safe_node_to_raw),
      )
    Text(value) =>
      @genui.GenerativeUiRawNode::Component(
        name="text",
        attributes=[@genui.GenerativeUiRawAttribute(name="value", value~)],
        children=[],
      )
  }
}

///|
/// Canonical JSON serialization for `FeasibilitySafeNode` used to compute
/// `safe_output_sha256`. Exact key order and compact formatting are preserved.
fn feasibility_safe_node_json(node : FeasibilitySafeNode) -> String {
  let builder = StringBuilder(capacity=128)
  match node {
    Stack(children) => {
      builder.write_string("{\"type\":\"stack\",\"children\":[")
      for index, child in children {
        if index > 0 {
          builder.write_char(',')
        }
        builder.write_string(feasibility_safe_node_json(child))
      }
      builder.write_string("]}")
    }
    Panel(children) => {
      builder.write_string("{\"type\":\"panel\",\"children\":[")
      for index, child in children {
        if index > 0 {
          builder.write_char(',')
        }
        builder.write_string(feasibility_safe_node_json(child))
      }
      builder.write_string("]}")
    }
    Text(value) =>
      builder
      ..write_string("{\"type\":\"text\",\"value\":")
      ..write_string(Json::string(value).stringify())
      .write_char('}')
  }
  builder.to_string()
}

///|
fn materialize_feasibility_candidate(
  candidate : @genui.GenerativeUiCandidate,
  dataset : FeasibilityDataset,
) -> MaterializedFeasibilityCandidate raise FeasibilityError {
  let root = candidate.root()
  guard root is @genui.GenerativeUiCandidateNode::Stack(children~) &&
    children.length() == 2 else {
    raise Materialization(
      "candidate root must be a Stack with one title and one table",
    )
  }
  guard children[0] is @genui.GenerativeUiCandidateNode::Text(_) else {
    raise Materialization("candidate Stack must begin with a title")
  }
  guard children[1] is @genui.GenerativeUiCandidateNode::Table(children=_, ..) else {
    raise Materialization("candidate Stack must end with a table")
  }
  let (nodes, matched_stable_keys, projected_fields, summary) = feasibility_materialize_node(
    root, dataset,
  )
  guard nodes.length() == 1 else {
    raise Materialization("candidate root materialized to more than one node")
  }
  guard summary is Some(summary) else {
    raise Materialization("candidate does not contain a summary")
  }
  let safe_node = nodes[0]
  let raw = feasibility_safe_node_to_raw(safe_node)
  let capabilities = @genui.GenerativeUiHostCapabilities(
    bindings=[],
    filter_operators=[],
    aggregations=[],
  )
  let safe_candidate = match
    @genui.GenerativeUiCandidate::validate(raw~, capabilities~) {
    Ok(candidate) => candidate
    Err(_) =>
      raise Materialization("materialized safe output failed validation")
  }
  let safe_output_json = feasibility_safe_node_json(safe_node)
  let safe_output_sha256 = @crypto.bytes_to_hex_string(
    @crypto.sha256(@utf8.encode(safe_output_json)),
  )
  {
    candidate: safe_candidate,
    safe_node,
    safe_output_sha256,
    matched_stable_keys,
    projected_fields,
    summary,
  }
}
