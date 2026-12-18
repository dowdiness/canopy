///|
/// Decode and commit the concrete JSON candidate used by the GenUI replay demo.
/// The adapter owns the wire format; cognition owns validation and lifecycle
/// policy, while the JSX session owns dry-run and DOM commit effects.

///|
/// Replay a sequence of candidate JSON chunks against a live JSX session handle
/// and commit the validated candidate if the base revision matches.
#export_name("replayCandidate")
pub fn replay_candidate_js(options : @js.Any) -> @js.Any {
  try {
    let obj = @genui_internal.js_require_object(
      options, "replayCandidate options",
    )
    let session = @genui_internal.extract_session_bridge(
      @genui_internal.js_require_prop(obj, "session"),
    )
    let base_revision = @genui_internal.js_require_int(obj, "baseRevision")
    let chunks = @genui_internal.js_require_string_array(obj, "chunks")
    let capabilities = @genui_internal.js_to_json(
      @genui_internal.js_require_prop(obj, "capabilities"),
    )
    replay_candidate(session, base_revision, chunks, capabilities)
  } catch {
    @genui_internal.OptionsError(message) =>
      @genui_internal.SessionResult::err(0, [], [], "InvalidOptions", message).to_js()
  }
}

///|
/// Replay a sequence of candidate JSON chunks against a live session and commit
/// the validated candidate if the base revision matches.
fn replay_candidate(
  session : @genui_internal.SessionBridge,
  base_revision : Int32,
  chunks : Array[String],
  capabilities : Json,
) -> @js.Any {
  let revision = @cognition_genui.GenerativeUiRevision::GenerativeUiRevision(
    base_revision,
  )
  let (session_revision, mounted_ids) = match session.inspect() {
    Live(revision~, mounted_ids~) => (revision, mounted_ids)
    Disposed => return @genui_internal.disposed_session_result().to_js()
  }
  guard session_revision == base_revision else {
    return @genui_internal.SessionResult::err(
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
      return @genui_internal.SessionResult::err(
        base_revision,
        mounted_ids,
        [],
        "ReplayError",
        "failed to start generation",
      ).to_js()
  }
  guard chunks.length() <= @cognition_genui.GENERATIVE_UI_MAX_CHUNKS else {
    return @genui_internal.SessionResult::err(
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
      return @genui_internal.SessionResult::err(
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
        return @genui_internal.SessionResult::err(
          base_revision,
          mounted_ids,
          [],
          "InputRejected",
          @genui_internal.replay_transition_message(transition),
        ).to_js()
    }
  }
  guard saw_final else {
    return @genui_internal.SessionResult::err(
      base_revision,
      mounted_ids,
      [],
      "InputRejected",
      "replay did not finalize",
    ).to_js()
  }
  @genui_internal.commit_candidate_with_lifecycle(
    session,
    revision,
    current_revision=session_revision,
    mounted_ids~,
    lifecycle,
    generation_id,
    capabilities,
  ).to_js()
}
