///|
#valtype
priv struct FeasibilityPreparationError {
  classification : String
  message : String
}

///|
priv struct PreparedFeasibilityCandidate {
  candidate : @genui.GenerativeUiCandidate
  safe_node : FeasibilitySafeNode
  safe_output_sha256 : String
  evidence : FeasibilityEvidence
  rubric : FeasibilityRubricResult
}

///|
fn feasibility_filter_operator_name(
  operator : @genui.GenerativeUiFilterOperator,
) -> String {
  match operator {
    Equal => "equals"
    NotEqual => "not_equals"
    Contains => "contains"
    GreaterThan => "greater_than"
    LessThan => "less_than"
  }
}

///|
fn feasibility_bindings_match_dataset(
  bindings : Array[DecodedBinding],
  dataset : FeasibilityDataset,
) -> Bool {
  guard bindings.length() == 1 else { return false }
  let binding = bindings[0]
  binding.name == dataset.binding &&
  binding.fields == dataset.fields &&
  binding.selection_keys == [dataset.selection_key]
}

///|
fn feasibility_candidate_filter(
  candidate : @genui.GenerativeUiCandidate,
) -> (String, @genui.GenerativeUiFilterOperator)? {
  guard candidate.root() is Stack(children~) else { return None }
  guard children.length() == 2 else { return None }
  guard children[1] is Table(children=table_children, ..) else { return None }
  guard table_children.length() >= 2 else { return None }
  match table_children[table_children.length() - 2] {
    Filter(field~, operator~) => Some((field.to_string(), operator))
    _ => None
  }
}

///|
fn prepare_feasibility_candidate(
  candidate_json~ : String,
  capabilities~ : Json,
  dataset~ : Json,
) -> Result[PreparedFeasibilityCandidate, FeasibilityPreparationError] {
  let (candidate, bindings) = decode_validated_candidate(
    candidate_json, capabilities,
  ) catch {
    CandidateDecode(message) =>
      return Err({ classification: "candidate_decode_error", message, })
    CapabilityDecode(message) =>
      return Err({ classification: "capability_decode_error", message, })
    CandidateValidation(_) =>
      return Err({
        classification: "candidate_validation_error",
        message: "candidate rejected",
      })
  }
  let dataset = decode_feasibility_dataset(dataset) catch {
    DatasetDecode(message) | Materialization(message) =>
      return Err({ classification: "dataset_decode_error", message, })
  }
  guard feasibility_bindings_match_dataset(bindings, dataset) else {
    return Err({
      classification: "capability_decode_error",
      message: "capabilities differ from the normalized dataset",
    })
  }
  let materialized = materialize_feasibility_candidate(candidate, dataset) catch {
    DatasetDecode(message) | Materialization(message) =>
      return Err({ classification: "materialization_error", message, })
  }
  guard feasibility_candidate_filter(candidate)
    is Some((filter_field, filter_operator)) else {
    return Err({
      classification: "materialization_error",
      message: "candidate filter topology is invalid",
    })
  }
  let evidence : FeasibilityEvidence = {
    schema_version: dataset.schema_version,
    case_id: dataset.case_id,
    source_format: dataset.source_format,
    binding: dataset.binding,
    filter_field,
    filter_operator,
    filter_value: dataset.task_value,
    projected_fields: materialized.projected_fields.copy(),
    matched_stable_keys: materialized.matched_stable_keys.copy(),
    summary: materialized.summary,
    safe_output_sha256: materialized.safe_output_sha256,
  }
  let rubric = score_feasibility_evidence(evidence)
  Ok({
    candidate: materialized.candidate,
    safe_node: materialized.safe_node,
    safe_output_sha256: materialized.safe_output_sha256,
    evidence,
    rubric,
  })
}

///|
fn feasibility_error_js(error : FeasibilityPreparationError) -> @js.Any {
  json_to_js(
    Json::object({
      "success": Json::boolean(false),
      "classification": Json::string(error.classification),
      "message": Json::string(error.message),
      "evidence": Json::null(),
      "rubric": Json::null(),
      "safeOutput": Json::null(),
      "safeOutputSha256": Json::null(),
      "session": Json::null(),
    }),
  )
}

///|
fn feasibility_prepared_js(
  prepared : PreparedFeasibilityCandidate,
  classification : String,
  session : JsxSessionResult?,
) -> @js.Any {
  let session_json = match session {
    Some(result) => ToJson::to_json(result)
    None => Json::null()
  }
  json_to_js(
    Json::object({
      "success": Json::boolean(classification == "success"),
      "classification": Json::string(classification),
      "evidence": ToJson::to_json(prepared.evidence),
      "rubric": ToJson::to_json(prepared.rubric),
      "safeOutput": ToJson::to_json(prepared.safe_node),
      "safeOutputSha256": Json::string(prepared.safe_output_sha256),
      "session": session_json,
    }),
  )
}

///|
fn feasibility_session_classification(session : JsxSessionResult) -> String {
  if session.success {
    "success"
  } else {
    match session.error {
      Some({ code: "BaseRevisionMismatch", .. }) => "replay_mismatch"
      _ => "commit_failure"
    }
  }
}

///|
fn feasibility_commit_session(
  session : JsxSession,
  base_revision : Int32,
  prepared : PreparedFeasibilityCandidate,
) -> JsxSessionResult {
  let live = match session.state {
    Live(live) => live
    Disposed => return disposed_session_result()
  }
  let revision = @genui.GenerativeUiRevision::GenerativeUiRevision(
    base_revision,
  )
  let lifecycle = @genui.GenerativeUiLifecycle::GenerativeUiLifecycle()
  let generation_id = match
    lifecycle.dispatch(@genui.GenerativeUiEvent::Start(base_revision=revision)) {
    @genui.GenerativeUiTransition::Started(generation_id~) => generation_id
    _ =>
      return JsxSessionResult::err(
        base_revision,
        live.mounted_ids,
        [],
        "ReplayError",
        "failed to start generation",
      )
  }
  let finalized = lifecycle.dispatch(
    @genui.GenerativeUiEvent::Input(
      @genui.GenerativeUiInput::finalize(
        generation_id~,
        base_revision=revision,
        sequence=0,
      ),
    ),
  )
  guard finalized is @genui.GenerativeUiTransition::Finalized else {
    return JsxSessionResult::err(
      base_revision,
      live.mounted_ids,
      [],
      "ReplayError",
      "failed to finalize generation",
    )
  }
  commit_validated_candidate_transaction(
    session,
    revision,
    lifecycle,
    generation_id,
    prepared.candidate,
  )
}

///|
/// Validate, materialize, and score a feasibility candidate without committing
/// it to a DOM session.
#export_name("evaluateFeasibility")
pub fn evaluate_feasibility(options : @js.Any) -> @js.Any {
  let parsed : (String, Json, Json) = try {
    let obj = js_require_object(options, "evaluateFeasibility options")
    (
      js_require_string(obj, "rawCandidate"),
      js_to_json(js_require_prop(obj, "capabilities")),
      js_to_json(js_require_prop(obj, "dataset")),
    )
  } catch {
    OptionsError(message) =>
      return feasibility_error_js({
        classification: "invalid_options",
        message,
      })
  }
  evaluate_feasibility_candidate(parsed.0, parsed.1, parsed.2)
}

///|
/// Validate, materialize, score, and commit a feasibility candidate to a live
/// JSX session handle.
#export_name("commitFeasibility")
pub fn commit_feasibility(options : @js.Any) -> @js.Any {
  let parsed : (JsxSession, Int32, String, Json, Json) = try {
    let obj = js_require_object(options, "commitFeasibility options")
    (
      extract_session_internal(js_require_prop(obj, "session")),
      js_require_int(obj, "baseRevision"),
      js_require_string(obj, "rawCandidate"),
      js_to_json(js_require_prop(obj, "capabilities")),
      js_to_json(js_require_prop(obj, "dataset")),
    )
  } catch {
    OptionsError(message) =>
      return feasibility_error_js({
        classification: "invalid_options",
        message,
      })
  }
  commit_feasibility_candidate(parsed.0, parsed.1, parsed.2, parsed.3, parsed.4)
}

///|
fn evaluate_feasibility_candidate(
  candidate_json : String,
  capabilities : Json,
  dataset : Json,
) -> @js.Any {
  match
    prepare_feasibility_candidate(candidate_json~, capabilities~, dataset~) {
    Ok(prepared) => {
      let classification = if prepared.rubric.passed {
        "success"
      } else {
        "rubric_failure"
      }
      feasibility_prepared_js(prepared, classification, None)
    }
    Err(error) => feasibility_error_js(error)
  }
}

///|
fn commit_feasibility_candidate(
  session : JsxSession,
  base_revision : Int32,
  candidate_json : String,
  capabilities : Json,
  dataset : Json,
) -> @js.Any {
  match
    prepare_feasibility_candidate(candidate_json~, capabilities~, dataset~) {
    Err(error) => feasibility_error_js(error)
    Ok(prepared) => {
      guard prepared.rubric.passed else {
        return feasibility_prepared_js(prepared, "rubric_failure", None)
      }
      let session_result = feasibility_commit_session(
        session, base_revision, prepared,
      )
      feasibility_prepared_js(
        prepared,
        feasibility_session_classification(session_result),
        Some(session_result),
      )
    }
  }
}
