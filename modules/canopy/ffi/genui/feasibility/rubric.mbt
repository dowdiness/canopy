///|
pub(all) struct FeasibilityEvidence {
  schema_version : Int32
  case_id : String
  source_format : String
  binding : String
  filter_field : String
  filter_operator : @genui.GenerativeUiFilterOperator
  filter_value : FeasibilityScalar
  projected_fields : Array[String]
  matched_stable_keys : Array[String]
  summary : FeasibilitySummary
  safe_output_sha256 : String
}

///|
fn filter_operator_name(operator : @genui.GenerativeUiFilterOperator) -> String {
  match operator {
    Equal => "equals"
    NotEqual => "not_equals"
    Contains => "contains"
    GreaterThan => "greater_than"
    LessThan => "less_than"
  }
}

///|
pub impl ToJson for FeasibilityEvidence with fn to_json(self) {
  Json::object({
    "schemaVersion": Json(self.schema_version),
    "caseId": Json::string(self.case_id),
    "sourceFormat": Json::string(self.source_format),
    "binding": Json::string(self.binding),
    "filter": Json::object({
      "field": Json::string(self.filter_field),
      "operator": Json::string(filter_operator_name(self.filter_operator)),
      "value": ToJson::to_json(self.filter_value),
    }),
    "projectedFields": Json(self.projected_fields),
    "matchedStableKeys": Json(self.matched_stable_keys),
    "summary": ToJson::to_json(self.summary),
    "safeOutputSha256": Json::string(self.safe_output_sha256),
  })
}

///|
priv struct FeasibilityRubricExpectation {
  filter_field : String
  filter_operator : @genui.GenerativeUiFilterOperator
  required_projected_fields : Array[String]
  matched_stable_keys : Array[String]
  summary_field : String
  summary_aggregation : @genui.GenerativeUiAggregation
  summary_value : Double
}

///|
#derive(ToJson)
pub(all) struct FeasibilityRubricResult {
  passed : Bool
  reasons : Array[String]
}

///|
fn feasibility_rubric_expectation(
  case_id : String,
) -> FeasibilityRubricExpectation? {
  match case_id {
    "orders-pending-attention" =>
      Some({
        filter_field: "status",
        filter_operator: Equal,
        required_projected_fields: ["id", "name", "amount"],
        matched_stable_keys: ["ord-1002", "ord-1006"],
        summary_field: "amount",
        summary_aggregation: Sum,
        summary_value: 2180.0,
      })
    "inventory-low-stock" =>
      Some({
        filter_field: "on_hand",
        filter_operator: LessThan,
        required_projected_fields: ["sku", "product", "on_hand"],
        matched_stable_keys: ["sku-001", "sku-002"],
        summary_field: "on_hand",
        summary_aggregation: Sum,
        summary_value: 11.0,
      })
    "incidents-critical-resolution" =>
      Some({
        filter_field: "severity",
        filter_operator: Equal,
        required_projected_fields: [
          "incident_id", "service", "resolution_minutes",
        ],
        matched_stable_keys: ["inc-001", "inc-003"],
        summary_field: "resolution_minutes",
        summary_aggregation: Average,
        summary_value: 120.0,
      })
    _ => None
  }
}

///|
pub fn score_evidence(
  evidence : FeasibilityEvidence,
) -> FeasibilityRubricResult {
  let reasons : Array[String] = []
  let expected = match feasibility_rubric_expectation(evidence.case_id) {
    Some(expected) => expected
    None => {
      reasons.push("fixture has no frozen rubric")
      return { passed: false, reasons, }
    }
  }
  if evidence.filter_field != expected.filter_field ||
    evidence.filter_operator != expected.filter_operator {
    reasons.push("filter differs from the frozen rubric")
  }
  if !expected.required_projected_fields.all(field => {
      evidence.projected_fields.contains(field)
    }) {
    reasons.push("required projected fields are missing")
  }
  if evidence.matched_stable_keys != expected.matched_stable_keys {
    reasons.push("matched stable keys differ from the frozen rubric")
  }
  if evidence.summary.field != expected.summary_field ||
    evidence.summary.aggregation != expected.summary_aggregation {
    reasons.push("summary identity differs from the frozen rubric")
  }
  match evidence.summary.value {
    Numeric(value) if value == expected.summary_value => ()
    _ => reasons.push("summary value differs from the frozen rubric")
  }
  { passed: reasons.is_empty(), reasons, }
}
