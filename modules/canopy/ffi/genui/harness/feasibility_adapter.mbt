///|
#valtype
priv struct FeasibilityPreparationError {
  classification : String
  message : String
}

///|
priv struct PreparedFeasibilityCandidate {
  candidate : @cognition_genui.GenerativeUiCandidate
  safe_node : @feasibility.FeasibilitySafeNode
  safe_output_sha256 : String
  evidence : @feasibility.FeasibilityEvidence
  rubric : @feasibility.FeasibilityRubricResult
}

///|
fn feasibility_capabilities_match_dataset(
  capabilities : Json,
  dataset : @feasibility.FeasibilityDataset,
) -> Bool {
  guard capabilities is { "bindings": Array(bindings), .. } &&
    bindings.length() == 1 else {
    return false
  }
  guard bindings[0]
    is {
      "name": String(name),
      "fields": Array(raw_fields),
      "selectionKeys": Array(raw_keys),
      ..
    } else {
    return false
  }
  name == dataset.binding &&
  raw_fields == dataset.fields.map(Json::string) &&
  raw_keys == [Json::string(dataset.selection_key)]
}

///|
fn prepare_feasibility_candidate(
  candidate_json~ : String,
  capabilities~ : Json,
  dataset~ : Json,
) -> Result[PreparedFeasibilityCandidate, FeasibilityPreparationError] {
  let candidate = @genui_internal.decode_validated_candidate(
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
  let dataset = @feasibility.decode_dataset(dataset) catch {
    DatasetDecode(message) | Materialization(message) =>
      return Err({ classification: "dataset_decode_error", message, })
  }
  guard feasibility_capabilities_match_dataset(capabilities, dataset) else {
    return Err({
      classification: "capability_decode_error",
      message: "capabilities differ from the normalized dataset",
    })
  }
  let materialized = @feasibility.materialize(candidate, dataset) catch {
    DatasetDecode(message) | Materialization(message) =>
      return Err({ classification: "materialization_error", message, })
  }
  let evidence : @feasibility.FeasibilityEvidence = {
    schema_version: dataset.schema_version,
    case_id: dataset.case_id,
    source_format: dataset.source_format,
    binding: dataset.binding,
    filter_field: materialized.filter_field,
    filter_operator: materialized.filter_operator,
    filter_value: dataset.task_value,
    projected_fields: materialized.projected_fields.copy(),
    matched_stable_keys: materialized.matched_stable_keys.copy(),
    summary: materialized.summary,
    safe_output_sha256: materialized.safe_output_sha256,
  }
  let rubric = @feasibility.score_evidence(evidence)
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
  @genui_internal.json_to_js(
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
  session : @genui_internal.SessionResult?,
) -> @js.Any {
  let session_json = match session {
    Some(result) => ToJson::to_json(result)
    None => Json::null()
  }
  @genui_internal.json_to_js(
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
fn feasibility_session_classification(
  session : @genui_internal.SessionResult,
) -> String {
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
  session : @genui_internal.SessionBridge,
  base_revision : Int32,
  prepared : PreparedFeasibilityCandidate,
) -> @genui_internal.SessionResult {
  let revision = @cognition_genui.GenerativeUiRevision::GenerativeUiRevision(
    base_revision,
  )
  session.commit_candidate(revision, prepared.candidate)
}

///|
/// Validate, materialize, and score a feasibility candidate without committing
/// it to a DOM session.
#export_name("evaluateFeasibility")
pub fn evaluate_feasibility(options : @js.Any) -> @js.Any {
  let parsed : (String, Json, Json) = try {
    let obj = @genui_internal.js_require_object(
      options, "evaluateFeasibility options",
    )
    (
      @genui_internal.js_require_string(obj, "rawCandidate"),
      @genui_internal.js_to_json(
        @genui_internal.js_require_prop(obj, "capabilities"),
      ),
      @genui_internal.js_to_json(
        @genui_internal.js_require_prop(obj, "dataset"),
      ),
    )
  } catch {
    @genui_internal.OptionsError(message) =>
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
  let parsed : (@genui_internal.SessionBridge, Int32, String, Json, Json) = try {
    let obj = @genui_internal.js_require_object(
      options, "commitFeasibility options",
    )
    (
      @genui_internal.extract_session_bridge(
        @genui_internal.js_require_prop(obj, "session"),
      ),
      @genui_internal.js_require_int(obj, "baseRevision"),
      @genui_internal.js_require_string(obj, "rawCandidate"),
      @genui_internal.js_to_json(
        @genui_internal.js_require_prop(obj, "capabilities"),
      ),
      @genui_internal.js_to_json(
        @genui_internal.js_require_prop(obj, "dataset"),
      ),
    )
  } catch {
    @genui_internal.OptionsError(message) =>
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
  session : @genui_internal.SessionBridge,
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
