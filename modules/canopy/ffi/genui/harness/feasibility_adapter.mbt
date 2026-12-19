///|
#valtype
priv struct FeasibilityPreparationError {
  code : String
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
      return Err({
        code: "CandidateDecodeError",
        classification: "candidate_decode_error",
        message,
      })
    CapabilityDecode(message) =>
      return Err({
        code: "CapabilityDecodeError",
        classification: "capability_decode_error",
        message,
      })
    CandidateValidation(_) =>
      return Err({
        code: "CandidateValidationError",
        classification: "candidate_validation_error",
        message: "candidate rejected",
      })
  }
  let dataset = @feasibility.decode_dataset(dataset) catch {
    DatasetDecode(message) | Materialization(message) =>
      return Err({
        code: "DatasetDecodeError",
        classification: "dataset_decode_error",
        message,
      })
  }
  guard feasibility_capabilities_match_dataset(capabilities, dataset) else {
    return Err({
      code: "CapabilityDecodeError",
      classification: "capability_decode_error",
      message: "capabilities differ from the normalized dataset",
    })
  }
  let materialized = @feasibility.materialize(candidate, dataset) catch {
    DatasetDecode(message) | Materialization(message) =>
      return Err({
        code: "MaterializationError",
        classification: "materialization_error",
        message,
      })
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
  let result = @js.object()
  result.set("success", @js.any(false))
  result.set("classification", @js.any(error.classification))
  result.set(
    "error",
    @genui_internal.error_object_js(error.code, error.message),
  )
  result.set("evidence", @js.null_())
  result.set("rubric", @js.null_())
  result.set("safeOutput", @js.null_())
  result.set("safeOutputSha256", @js.null_())
  result.set("session", @js.null_())
  result
}

///|
fn feasibility_rubric_error_message(
  rubric : @feasibility.FeasibilityRubricResult,
) -> String {
  if rubric.reasons.is_empty() {
    "rubric check failed"
  } else {
    rubric.reasons.join("; ")
  }
}

///|
fn feasibility_prepared_js(
  prepared : PreparedFeasibilityCandidate,
  classification : String,
  session : @js.Any,
  error : (String, String)?,
) -> @js.Any {
  let result = @js.object()
  result.set("success", @js.any(error is None))
  result.set("classification", @js.any(classification))
  match error {
    Some((code, message)) =>
      result.set("error", @genui_internal.error_object_js(code, message))
    None => ()
  }
  result.set(
    "evidence",
    @genui_internal.json_to_js(ToJson::to_json(prepared.evidence)),
  )
  result.set(
    "rubric",
    @genui_internal.json_to_js(ToJson::to_json(prepared.rubric)),
  )
  result.set(
    "safeOutput",
    @genui_internal.json_to_js(ToJson::to_json(prepared.safe_node)),
  )
  result.set("safeOutputSha256", @js.any(prepared.safe_output_sha256))
  result.set("session", session)
  result
}

///|
fn feasibility_session_classification(
  outcome : @genui_internal.CommitOutcome,
) -> (String, (String, String)?) {
  match outcome {
    Committed(..) => ("success", None)
    Rejected(code="BaseRevisionMismatch", message~, ..) =>
      ("replay_mismatch", Some(("BaseRevisionMismatch", message)))
    Rejected(code~, message~, ..) => ("commit_failure", Some((code, message)))
  }
}

///|
fn feasibility_commit_session(
  session : @genui_internal.SessionHandle,
  base_revision : Int32,
  prepared : PreparedFeasibilityCandidate,
) -> @genui_internal.CommitOutcome {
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
        code: "InvalidOptions",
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
  let parsed : (@genui_internal.SessionHandle, Int32, String, Json, Json) = try {
    let obj = @genui_internal.js_require_object(
      options, "commitFeasibility options",
    )
    (
      @genui_internal.extract_session_handle(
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
        code: "InvalidOptions",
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
    Ok(prepared) =>
      if prepared.rubric.passed {
        feasibility_prepared_js(prepared, "success", @js.null_(), None)
      } else {
        feasibility_prepared_js(
          prepared,
          "rubric_failure",
          @js.null_(),
          Some(
            ("RubricFailure", feasibility_rubric_error_message(prepared.rubric)),
          ),
        )
      }
    Err(error) => feasibility_error_js(error)
  }
}

///|
fn commit_feasibility_candidate(
  session : @genui_internal.SessionHandle,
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
        return feasibility_prepared_js(
          prepared,
          "rubric_failure",
          @js.null_(),
          Some(
            ("RubricFailure", feasibility_rubric_error_message(prepared.rubric)),
          ),
        )
      }
      let outcome = feasibility_commit_session(session, base_revision, prepared)
      let (classification, error) = feasibility_session_classification(outcome)
      feasibility_prepared_js(prepared, classification, outcome.raw(), error)
    }
  }
}
