///|
/// Decode and commit the concrete JSON candidate used by the GenUI replay demo.
/// The adapter owns the wire format; cognition owns validation and lifecycle
/// policy, while the JSX session owns dry-run and DOM commit effects.

///|
const GENUI_MAX_CAPABILITY_BINDINGS : Int32 = 256

///|
const GENUI_MAX_CAPABILITY_FIELDS : Int32 = 64

///|
const GENUI_MAX_CAPABILITY_SELECTION_KEYS : Int32 = 32

///|
const GENUI_MAX_CAPABILITY_OPERATORS : Int32 = 32

///|
const GENUI_MAX_CAPABILITY_AGGREGATIONS : Int32 = 32

///|
priv suberror WireDecodeError {
  CandidateDecode(String)
  CapabilityDecode(String)
  CandidateValidation(Array[String])
}

///|
priv struct DecodedBinding {
  name : String
  fields : Array[String]
  selection_keys : Array[String]
}

///|
/// Replay a sequence of candidate JSON chunks against a live JSX session handle
/// and commit the validated candidate if the base revision matches.
#export_name("replayCandidate")
pub fn replay_candidate_js(options : @js.Any) -> @js.Any {
  try {
    let obj = js_require_object(options, "replayCandidate options")
    let session = extract_session_bridge(js_require_prop(obj, "session"))
    let base_revision = js_require_int(obj, "baseRevision")
    let chunks = js_require_string_array(obj, "chunks")
    let capabilities = js_to_json(js_require_prop(obj, "capabilities"))
    replay_candidate(session, base_revision, chunks, capabilities)
  } catch {
    OptionsError(message) =>
      SessionResult::err(0, [], [], "InvalidOptions", message).to_js()
  }
}

///|
/// Replay a sequence of candidate JSON chunks against a live session and commit
/// the validated candidate if the base revision matches.
fn replay_candidate(
  session : SessionBridge,
  base_revision : Int32,
  chunks : Array[String],
  capabilities : Json,
) -> @js.Any {
  let revision = @cognition_genui.GenerativeUiRevision::GenerativeUiRevision(
    base_revision,
  )
  let (session_revision, mounted_ids) = match session.inspect() {
    Live(revision~, mounted_ids~) => (revision, mounted_ids)
    Disposed => return disposed_session_result().to_js()
  }
  guard session_revision == base_revision else {
    return SessionResult::err(
      session_revision,
      mounted_ids,
      [],
      "BaseRevisionMismatch",
      "candidate base revision does not match the session revision",
    ).to_js()
  }
  let lifecycle = @cognition_genui.GenerativeUiLifecycle::GenerativeUiLifecycle()
  let generation_id = match
    lifecycle.dispatch(
      @cognition_genui.GenerativeUiEvent::Start(base_revision=revision),
    ) {
    @cognition_genui.GenerativeUiTransition::Started(generation_id~) =>
      generation_id
    _ =>
      return SessionResult::err(
        base_revision,
        mounted_ids,
        [],
        "ReplayError",
        "failed to start generation",
      ).to_js()
  }
  guard chunks.length() <= @cognition_genui.GENERATIVE_UI_MAX_CHUNKS else {
    return SessionResult::err(
      base_revision,
      mounted_ids,
      [],
      "InputRejected",
      "chunk count exceeds the generation limit",
    ).to_js()
  }
  let mut total_length = 0
  for chunk in chunks {
    total_length += chunk.length()
    guard total_length <= @cognition_genui.GENERATIVE_UI_MAX_SOURCE_LENGTH else {
      return SessionResult::err(
        base_revision,
        mounted_ids,
        [],
        "InputRejected",
        "replay input exceeds the generation limit",
      ).to_js()
    }
  }
  let events : Array[@cognition_genui.GenerativeUiInput] = [
    for sequence, payload in chunks => {
      @cognition_genui.GenerativeUiInput::chunk(
        generation_id~,
        base_revision=revision,
        sequence~,
        payload~,
      )
    }
  ]
  events.push(
    @cognition_genui.GenerativeUiInput::finalize(
      generation_id~,
      base_revision=revision,
      sequence=chunks.length(),
    ),
  )
  let source = @cognition_genui.GenerativeUiReplaySource::GenerativeUiReplaySource(
    events~,
  )
  let mut saw_final = false
  while source.next() is Some(input) {
    match lifecycle.dispatch(@cognition_genui.GenerativeUiEvent::Input(input)) {
      @cognition_genui.GenerativeUiTransition::ChunkAccepted(_)
      | @cognition_genui.GenerativeUiTransition::DuplicateChunk(_) => ()
      @cognition_genui.GenerativeUiTransition::Finalized => saw_final = true
      transition =>
        return SessionResult::err(
          base_revision,
          mounted_ids,
          [],
          "InputRejected",
          replay_transition_message(transition),
        ).to_js()
    }
  }
  guard saw_final else {
    return SessionResult::err(
      base_revision,
      mounted_ids,
      [],
      "InputRejected",
      "replay did not finalize",
    ).to_js()
  }
  commit_candidate_with_lifecycle(
    session, revision, lifecycle, generation_id, capabilities,
  ).to_js()
}

///|
/// Decode, capability-check, and validate the replay payload into the opaque
/// candidate consumed by the session transaction.
fn decode_validated_candidate(
  candidate_source : String,
  capabilities : Json,
) -> (@cognition_genui.GenerativeUiCandidate, Array[DecodedBinding]) raise WireDecodeError {
  let raw = decode_candidate_json(candidate_source)
  let (capabilities, bindings) = decode_capabilities(capabilities)
  match @cognition_genui.GenerativeUiCandidate::validate(raw~, capabilities~) {
    Ok(candidate) => (candidate, bindings)
    Err(diagnostics) => {
      let messages = diagnostics.map(diagnostic => {
        "\{diagnostic.path()}: \{diagnostic.detail()}"
      })
      raise CandidateValidation(messages)
    }
  }
}

///|
/// Validate and commit a candidate using the caller-owned lifecycle.
/// Transport adapters call this after their lifecycle accepted Final; the
/// session remains the only owner of dry-run, DOM apply, and revision commit.
fn commit_candidate_with_lifecycle(
  session : SessionBridge,
  revision : @cognition_genui.GenerativeUiRevision,
  lifecycle : @cognition_genui.GenerativeUiLifecycle,
  generation_id : @cognition_genui.GenerativeUiGenerationId,
  capabilities : Json,
) -> SessionResult {
  let (_, mounted_ids) = match session.inspect() {
    Live(revision~, mounted_ids~) => (revision, mounted_ids)
    Disposed => return disposed_session_result()
  }
  let (candidate, _) = decode_validated_candidate(
    lifecycle.candidate_source(),
    capabilities,
  ) catch {
    error => {
      let (error_code, error_message, diagnostics) = match error {
        CandidateDecode(message) => ("CandidateDecodeError", message, [])
        CapabilityDecode(message) => ("CapabilityDecodeError", message, [])
        CandidateValidation(messages) =>
          ("CandidateValidationError", "candidate rejected", messages)
      }
      let invalid_message = if diagnostics.is_empty() {
        error_message
      } else {
        diagnostics.join("; ")
      }
      let _ = lifecycle.dispatch(
        @cognition_genui.GenerativeUiEvent::CandidateInvalid(
          generation_id~,
          message=invalid_message,
        ),
      )
      return SessionResult::err(
        revision.to_int(),
        mounted_ids,
        diagnostics,
        error_code,
        error_message,
      )
    }
  }
  commit_validated_candidate_transaction(
    session, revision, lifecycle, generation_id, candidate,
  )
}

///|
fn commit_validated_candidate_transaction(
  session : SessionBridge,
  revision : @cognition_genui.GenerativeUiRevision,
  lifecycle : @cognition_genui.GenerativeUiLifecycle,
  generation_id : @cognition_genui.GenerativeUiGenerationId,
  candidate : @cognition_genui.GenerativeUiCandidate,
) -> SessionResult {
  let (current_revision, mounted_ids) = match session.inspect() {
    Live(revision~, mounted_ids~) => (revision, mounted_ids)
    Disposed => return disposed_session_result()
  }
  let current_revision_value = @cognition_genui.GenerativeUiRevision::GenerativeUiRevision(
    current_revision,
  )
  match
    lifecycle.dispatch(
      @cognition_genui.GenerativeUiEvent::CandidateValid(
        generation_id~,
        current_revision=current_revision_value,
      ),
    ) {
    @cognition_genui.GenerativeUiTransition::DryRunStarted => ()
    @cognition_genui.GenerativeUiTransition::Rejected(
      reason=@cognition_genui.GenerativeUiRejection::BaseRevisionMismatch(..),
    ) =>
      return SessionResult::err(
        current_revision,
        mounted_ids,
        [],
        "BaseRevisionMismatch",
        "candidate base revision is stale",
      )
    transition =>
      return SessionResult::err(
        revision.to_int(),
        mounted_ids,
        [],
        "CandidateRejected",
        replay_transition_message(transition),
      )
  }
  let session_result = session.commit_candidate(revision, candidate)
  if session_result.success {
    let _ = lifecycle.dispatch(
      @cognition_genui.GenerativeUiEvent::DryRunSucceeded(generation_id~),
    )
    let _ = lifecycle.dispatch(
      @cognition_genui.GenerativeUiEvent::ApplySucceeded(
        generation_id~,
        revision=@cognition_genui.GenerativeUiRevision::GenerativeUiRevision(
          session_result.revision,
        ),
      ),
    )
  } else {
    let (error_code, error_message) = match session_result.error {
      Some(error) => (error.code, error.message)
      None => ("SessionError", "session commit failed")
    }
    match error_code {
      "DryRunError" => {
        let _ = lifecycle.dispatch(
          @cognition_genui.GenerativeUiEvent::DryRunFailed(
            generation_id~,
            message=error_message,
          ),
        )
      }
      "DomApplyError" => {
        let _ = lifecycle.dispatch(
          @cognition_genui.GenerativeUiEvent::DryRunSucceeded(generation_id~),
        )
        let _ = lifecycle.dispatch(
          @cognition_genui.GenerativeUiEvent::ApplyFailed(
            generation_id~,
            message=error_message,
          ),
        )
      }
      "BaseRevisionMismatch"
      | "CandidateLoweringError"
      | "ProjectionUnavailable"
      | "ProjectionError" => ()
      _ => ()
    }
  }
  session_result
}

///|
fn replay_transition_message(
  transition : @cognition_genui.GenerativeUiTransition,
) -> String {
  match transition {
    @cognition_genui.GenerativeUiTransition::Rejected(
      reason=@cognition_genui.GenerativeUiRejection::InputLimitExceeded(limit~),
    ) =>
      match limit {
        @cognition_genui.GenerativeUiInputLimit::ChunkLength =>
          "chunk length exceeds the generation limit"
        @cognition_genui.GenerativeUiInputLimit::ChunkCount =>
          "chunk count exceeds the generation limit"
        @cognition_genui.GenerativeUiInputLimit::SourceLength =>
          "candidate source exceeds the generation limit"
      }
    @cognition_genui.GenerativeUiTransition::Ignored(
      reason=@cognition_genui.GenerativeUiIgnoreReason::StaleGeneration,
    ) => "stale generation input"
    _ => "generation input was not accepted"
  }
}

///|
fn decode_candidate_json(
  source : String,
) -> @cognition_genui.GenerativeUiRawNode raise WireDecodeError {
  let json = @json.parse(source) catch {
    _ => raise CandidateDecode("candidate JSON is invalid")
  }
  let (node, _) = decode_raw_node(json, 0, 0)
  node
}

///|
/// Single-pass limit check and lowering from parsed `Json` to
/// `@cognition_genui.GenerativeUiRawNode`.
fn decode_raw_node(
  json : Json,
  depth : Int32,
  nodes : Int32,
) -> (@cognition_genui.GenerativeUiRawNode, Int32) raise WireDecodeError {
  guard depth <= @cognition_genui.GENERATIVE_UI_MAX_DEPTH else {
    raise CandidateDecode("candidate nesting exceeds the validation limit")
  }
  guard nodes < @cognition_genui.GENERATIVE_UI_MAX_NODES else {
    raise CandidateDecode("candidate node count exceeds the validation limit")
  }
  let next_nodes = nodes + 1
  guard json is Json::Object(fields) else {
    raise CandidateDecode("candidate node must be an object")
  }
  guard fields.get("type") is Some(Json::String(node_type)) else {
    raise CandidateDecode("candidate node type is missing or invalid")
  }
  match node_type {
    "text" | "raw_html" | "expression" => {
      match fields.get("attributes") {
        None | Some(Json::Null) => ()
        Some(Json::Array(values)) if values.is_empty() => ()
        Some(Json::Array(_)) =>
          raise CandidateDecode("leaf node cannot have attributes")
        _ => raise CandidateDecode("leaf node attributes must be an array")
      }
      match fields.get("children") {
        None | Some(Json::Null) => ()
        Some(Json::Array(values)) if values.is_empty() => ()
        Some(Json::Array(_)) =>
          raise CandidateDecode("leaf node cannot have children")
        _ => raise CandidateDecode("leaf node children must be an array")
      }
      guard fields.get("value") is Some(Json::String(value)) else {
        raise CandidateDecode("\{node_type} node value is missing or invalid")
      }
      let node = match node_type {
        "text" => @cognition_genui.GenerativeUiRawNode::Text(value~)
        "raw_html" => @cognition_genui.GenerativeUiRawNode::RawHtml(value~)
        _ => @cognition_genui.GenerativeUiRawNode::Expression(value~)
      }
      (node, next_nodes)
    }
    "component" => {
      guard fields.get("attributes") is Some(Json::Array(raw_attrs)) else {
        raise CandidateDecode("component attributes are missing or invalid")
      }
      guard raw_attrs.length() <= @cognition_genui.GENERATIVE_UI_MAX_ATTRIBUTES else {
        raise CandidateDecode(
          "component attribute count exceeds the validation limit",
        )
      }
      guard fields.get("children") is Some(Json::Array(raw_children)) else {
        raise CandidateDecode("component children are missing or invalid")
      }
      guard fields.get("name") is Some(Json::String(name)) else {
        raise CandidateDecode("component fields are missing or invalid")
      }
      let attributes : Array[@cognition_genui.GenerativeUiRawAttribute] = []
      for attr_json in raw_attrs {
        guard attr_json
          is { "name": String(attr_name), "value": String(attr_value), .. } else {
          raise CandidateDecode("candidate JSON has an invalid shape")
        }
        attributes.push(
          @cognition_genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
            name=attr_name,
            value=attr_value,
          ),
        )
      }
      let children : Array[@cognition_genui.GenerativeUiRawNode] = []
      let mut node_count = next_nodes
      for child_json in raw_children {
        let (child, updated_count) = decode_raw_node(
          child_json,
          depth + 1,
          node_count,
        )
        children.push(child)
        node_count = updated_count
      }
      (
        @cognition_genui.GenerativeUiRawNode::Component(
          name~,
          attributes~,
          children~,
        ),
        node_count,
      )
    }
    _ => raise CandidateDecode("unknown candidate node type: " + node_type)
  }
}

///|
fn decode_capability_string_array(
  values : Array[Json],
  limit : Int32,
  label : String,
) -> Array[String] raise WireDecodeError {
  guard values.length() <= limit else {
    raise CapabilityDecode(label + " count exceeds the generation limit")
  }
  let result : Array[String] = []
  for value in values {
    guard value is Json::String(text) else {
      raise CapabilityDecode(label + " must contain strings")
    }
    guard text.length() <= @cognition_genui.GENERATIVE_UI_MAX_STRING_LENGTH else {
      raise CapabilityDecode(label + " contains an oversized string")
    }
    result.push(text)
  }
  result
}

///|
fn decode_capability_binding(
  json : Json,
) -> DecodedBinding raise WireDecodeError {
  guard json is Json::Object(fields) else {
    raise CapabilityDecode("capability binding must be an object")
  }
  guard fields.get("name") is Some(Json::String(name)) else {
    raise CapabilityDecode("capability binding name is missing or invalid")
  }
  guard name.length() <= @cognition_genui.GENERATIVE_UI_MAX_STRING_LENGTH else {
    raise CapabilityDecode("capability binding name is oversized")
  }
  guard fields.get("fields") is Some(Json::Array(raw_fields)) else {
    raise CapabilityDecode("capability binding fields are missing or invalid")
  }
  let binding_fields = decode_capability_string_array(
    raw_fields,
    GENUI_MAX_CAPABILITY_FIELDS,
    "binding fields",
  )
  guard fields.get("selectionKeys") is Some(Json::Array(raw_keys)) else {
    raise CapabilityDecode(
      "capability binding selectionKeys are missing or invalid",
    )
  }
  let selection_keys = decode_capability_string_array(
    raw_keys,
    GENUI_MAX_CAPABILITY_SELECTION_KEYS,
    "selection keys",
  )
  { name, fields: binding_fields, selection_keys, }
}

///|
fn decode_capabilities(
  json : Json,
) -> (@cognition_genui.GenerativeUiHostCapabilities, Array[DecodedBinding]) raise WireDecodeError {
  guard json is Json::Object(fields) else {
    raise CapabilityDecode("capabilities must be an object")
  }
  guard fields.get("bindings") is Some(Json::Array(raw_bindings)) else {
    raise CapabilityDecode("capability bindings are missing or invalid")
  }
  guard raw_bindings.length() <= GENUI_MAX_CAPABILITY_BINDINGS else {
    raise CapabilityDecode(
      "capability bindings count exceeds the generation limit",
    )
  }
  let decoded_bindings : Array[DecodedBinding] = []
  for raw_binding in raw_bindings {
    decoded_bindings.push(decode_capability_binding(raw_binding))
  }
  guard fields.get("filterOperators") is Some(Json::Array(raw_operators)) else {
    raise CapabilityDecode("capability filterOperators are missing or invalid")
  }
  let operator_names = decode_capability_string_array(
    raw_operators,
    GENUI_MAX_CAPABILITY_OPERATORS,
    "filter operators",
  )
  guard fields.get("aggregations") is Some(Json::Array(raw_aggregations)) else {
    raise CapabilityDecode("capability aggregations are missing or invalid")
  }
  let aggregation_names = decode_capability_string_array(
    raw_aggregations,
    GENUI_MAX_CAPABILITY_AGGREGATIONS,
    "aggregations",
  )
  let bindings = decoded_bindings.map(binding => {
    @cognition_genui.GenerativeUiBindingCapabilities::GenerativeUiBindingCapabilities(
      name=binding.name,
      fields=binding.fields,
      selection_keys=binding.selection_keys,
    )
  })
  let filter_operators = decode_filter_operators(operator_names)
  let aggregations = decode_aggregations(aggregation_names)
  (
    @cognition_genui.GenerativeUiHostCapabilities::GenerativeUiHostCapabilities(
      bindings~,
      filter_operators~,
      aggregations~,
    ),
    decoded_bindings,
  )
}

///|
fn decode_filter_operators(
  values : Array[String],
) -> Array[@cognition_genui.GenerativeUiFilterOperator] raise WireDecodeError {
  let result : Array[@cognition_genui.GenerativeUiFilterOperator] = []
  for value in values {
    match value {
      "eq" => result.push(@cognition_genui.GenerativeUiFilterOperator::Equal)
      "neq" =>
        result.push(@cognition_genui.GenerativeUiFilterOperator::NotEqual)
      "contains" =>
        result.push(@cognition_genui.GenerativeUiFilterOperator::Contains)
      "gt" =>
        result.push(@cognition_genui.GenerativeUiFilterOperator::GreaterThan)
      "lt" => result.push(@cognition_genui.GenerativeUiFilterOperator::LessThan)
      _ => raise CapabilityDecode("unknown filter operator: " + value)
    }
  }
  result
}

///|
fn decode_aggregations(
  values : Array[String],
) -> Array[@cognition_genui.GenerativeUiAggregation] raise WireDecodeError {
  let result : Array[@cognition_genui.GenerativeUiAggregation] = []
  for value in values {
    match value {
      "count" => result.push(@cognition_genui.GenerativeUiAggregation::Count)
      "sum" => result.push(@cognition_genui.GenerativeUiAggregation::Sum)
      "average" =>
        result.push(@cognition_genui.GenerativeUiAggregation::Average)
      "min" => result.push(@cognition_genui.GenerativeUiAggregation::Minimum)
      "max" => result.push(@cognition_genui.GenerativeUiAggregation::Maximum)
      _ => raise CapabilityDecode("unknown aggregation: " + value)
    }
  }
  result
}
