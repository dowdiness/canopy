///|
/// Identity allocated by one generative-UI lifecycle.
#derive(Debug, Eq, Hash, Compare)
pub struct GenerativeUiGenerationId(Int32)

///|
pub fn GenerativeUiGenerationId::to_int(
  self : GenerativeUiGenerationId,
) -> Int32 {
  let GenerativeUiGenerationId(value) = self
  value
}

///|
/// Input limits are measured in String::length units, not encoded bytes.
pub const GENERATIVE_UI_MAX_CHUNKS : Int32 = 256

///|
pub const GENERATIVE_UI_MAX_CHUNK_LENGTH : Int32 = 8192

///|
pub const GENERATIVE_UI_MAX_SOURCE_LENGTH : Int32 = 1024 * 1024

///|
#derive(Debug, Eq)
pub(all) enum GenerativeUiInputLimit {
  ChunkLength
  ChunkCount
  SourceLength
}

///|
/// Revision selected by the host as the base for one candidate generation.
///
/// This is intentionally separate from provider revisions and from the JSX
/// session's implementation details. An adapter may map it to either of
/// those at a later boundary.
#derive(Debug, Eq, Hash, Compare)
pub(all) struct GenerativeUiRevision(Int32)

///|
pub fn GenerativeUiRevision::to_int(self : GenerativeUiRevision) -> Int32 {
  let GenerativeUiRevision(value) = self
  value
}

///|
fn GenerativeUiRevision::next(
  self : GenerativeUiRevision,
) -> GenerativeUiRevision {
  GenerativeUiRevision(self.to_int() + 1)
}

///|
#derive(Debug, Eq)
priv enum GenerativeUiInputBody {
  Chunk(String)
  Final
  Cancel
}

///|
/// Provider-independent input envelope. Every event carries the generation
/// identity, selected base revision, and sequence number, including cancel.
#derive(Debug, Eq)
pub struct GenerativeUiInput {
  priv generation_id : GenerativeUiGenerationId
  priv base_revision : GenerativeUiRevision
  priv sequence : Int32
  priv body : GenerativeUiInputBody
}

///|
pub fn GenerativeUiInput::chunk(
  generation_id~ : GenerativeUiGenerationId,
  base_revision~ : GenerativeUiRevision,
  sequence~ : Int32,
  payload~ : String,
) -> GenerativeUiInput {
  { generation_id, base_revision, sequence, body: Chunk(payload), }
}

///|
pub fn GenerativeUiInput::finalize(
  generation_id~ : GenerativeUiGenerationId,
  base_revision~ : GenerativeUiRevision,
  sequence~ : Int32,
) -> GenerativeUiInput {
  { generation_id, base_revision, sequence, body: Final, }
}

///|
pub fn GenerativeUiInput::cancel(
  generation_id~ : GenerativeUiGenerationId,
  base_revision~ : GenerativeUiRevision,
  sequence~ : Int32,
) -> GenerativeUiInput {
  { generation_id, base_revision, sequence, body: Cancel, }
}

///|
/// Lifecycle phase. Payload and diagnostics are available through the
/// lifecycle accessors so the phase itself remains easy to inspect.
#derive(Debug, Eq)
pub(all) enum GenerativeUiPhase {
  Idle
  Receiving
  Validating
  DryRunning
  Applying
  Committed
  Rejected
  Cancelled
  Failed
}

///|
/// Structured reasons for a candidate or input being rejected.
#derive(Debug, Eq)
pub(all) enum GenerativeUiRejection {
  InvalidSequence(sequence~ : Int32)
  SequenceGap(expected~ : Int32, received~ : Int32)
  ConflictingDuplicate(sequence~ : Int32)
  InputLimitExceeded(limit~ : GenerativeUiInputLimit)
  BaseRevisionMismatch(
    expected~ : GenerativeUiRevision,
    received~ : GenerativeUiRevision,
  )
  InvalidCandidate(message~ : String)
  DryRunFailed(message~ : String)
  ApplyFailed(message~ : String)
  ApplyRevisionMismatch(
    expected~ : GenerativeUiRevision,
    received~ : GenerativeUiRevision,
  )
}

///|
/// Why an event was ignored without changing the current lifecycle.
#derive(Debug, Eq)
pub(all) enum GenerativeUiIgnoreReason {
  StaleGeneration
  TerminalState
  EventNotAcceptedInPhase
  CancellationTooLate
}

///|
/// Observable result of one pure lifecycle transition.
#derive(Debug, Eq)
pub(all) enum GenerativeUiTransition {
  Started(generation_id~ : GenerativeUiGenerationId)
  ChunkAccepted(sequence~ : Int32)
  DuplicateChunk(sequence~ : Int32)
  Finalized
  DryRunStarted
  ApplyStarted
  Committed(revision~ : GenerativeUiRevision)
  Cancelled
  Rejected(reason~ : GenerativeUiRejection)
  Failed(reason~ : GenerativeUiRejection)
  Ignored(reason~ : GenerativeUiIgnoreReason)
}

///|
#derive(Debug, Eq)
pub(all) enum GenerativeUiEvent {
  Start(base_revision~ : GenerativeUiRevision)
  Input(GenerativeUiInput)
  CandidateValid(
    generation_id~ : GenerativeUiGenerationId,
    current_revision~ : GenerativeUiRevision,
  )
  CandidateInvalid(generation_id~ : GenerativeUiGenerationId, message~ : String)
  DryRunSucceeded(generation_id~ : GenerativeUiGenerationId)
  DryRunFailed(generation_id~ : GenerativeUiGenerationId, message~ : String)
  ApplySucceeded(
    generation_id~ : GenerativeUiGenerationId,
    revision~ : GenerativeUiRevision,
  )
  ApplyFailed(generation_id~ : GenerativeUiGenerationId, message~ : String)
}

///|
priv enum ActiveStage {
  Receiving
  Validating
  DryRunning
  Applying
}

///|
priv struct ActiveGeneration {
  generation_id : GenerativeUiGenerationId
  base_revision : GenerativeUiRevision
  chunks : Array[String]
  mut source_length : Int32
  mut stage : ActiveStage
}

///|
priv enum TerminalOutcome {
  Committed(GenerativeUiRevision)
  Rejected(GenerativeUiRejection)
  Cancelled
  Failed(GenerativeUiRejection)
}

///|
priv struct TerminalGeneration {
  generation_id : GenerativeUiGenerationId
  base_revision : GenerativeUiRevision
  chunks : Array[String]
  outcome : TerminalOutcome
}

///|
priv enum LifecycleState {
  Idle
  Active(ActiveGeneration)
  Terminal(TerminalGeneration)
}

///|
/// Pure request/generation lifecycle state. It owns ordering and terminal
/// semantics, but no transport, parser, renderer, or DOM state.
pub struct GenerativeUiLifecycle {
  priv mut next_generation_id : Int32
  priv mut state : LifecycleState
}

///|
pub fn GenerativeUiLifecycle::GenerativeUiLifecycle() -> GenerativeUiLifecycle {
  { next_generation_id: 1, state: Idle, }
}

///|
pub impl Default for GenerativeUiLifecycle with fn default() {
  GenerativeUiLifecycle::GenerativeUiLifecycle()
}

///|
pub fn GenerativeUiLifecycle::phase(
  self : GenerativeUiLifecycle,
) -> GenerativeUiPhase {
  match self.state {
    Idle => Idle
    Active(gen) =>
      match gen.stage {
        Receiving => Receiving
        Validating => Validating
        DryRunning => DryRunning
        Applying => Applying
      }
    Terminal(gen) =>
      match gen.outcome {
        Committed(_) => Committed
        Rejected(_) => Rejected
        Cancelled => Cancelled
        Failed(_) => Failed
      }
  }
}

///|
pub fn GenerativeUiLifecycle::generation_id(
  self : GenerativeUiLifecycle,
) -> GenerativeUiGenerationId? {
  match self.state {
    Idle => None
    Active(gen) => Some(gen.generation_id)
    Terminal(gen) => Some(gen.generation_id)
  }
}

///|
pub fn GenerativeUiLifecycle::base_revision(
  self : GenerativeUiLifecycle,
) -> GenerativeUiRevision? {
  match self.state {
    Idle => None
    Active(gen) => Some(gen.base_revision)
    Terminal(gen) => Some(gen.base_revision)
  }
}

///|
pub fn GenerativeUiLifecycle::next_sequence(
  self : GenerativeUiLifecycle,
) -> Int32 {
  match self.state {
    Idle => 0
    Active(gen) => gen.chunks.length()
    Terminal(gen) => gen.chunks.length()
  }
}

///|
pub fn GenerativeUiLifecycle::candidate_source(
  self : GenerativeUiLifecycle,
) -> String {
  match self.state {
    Idle => ""
    Active(gen) => gen.chunks.join("")
    Terminal(gen) => gen.chunks.join("")
  }
}

///|
pub fn GenerativeUiLifecycle::rejection(
  self : GenerativeUiLifecycle,
) -> GenerativeUiRejection? {
  match self.state {
    Terminal({ outcome: Rejected(reason) | Failed(reason), .. }) => Some(reason)
    _ => None
  }
}

///|
pub fn GenerativeUiLifecycle::committed_revision(
  self : GenerativeUiLifecycle,
) -> GenerativeUiRevision? {
  match self.state {
    Terminal({ outcome: Committed(revision), .. }) => Some(revision)
    _ => None
  }
}

///|
/// Start another generation without replacing the session-owned lifecycle.
/// The caller must provide the explicitly selected base revision. Keeping the
/// lifecycle preserves the generation counter, so late events from the prior
/// terminal generation remain distinguishable from the restart.
pub fn GenerativeUiLifecycle::restart(
  self : GenerativeUiLifecycle,
  base_revision : GenerativeUiRevision,
) -> GenerativeUiTransition {
  match self.state {
    Terminal(_) => self.begin_generation(base_revision)
    Idle | Active(_) => Ignored(reason=EventNotAcceptedInPhase)
  }
}

///|
/// Advance the lifecycle by one domain event. The method is deliberately
/// side-effect free beyond updating this in-memory state machine.
pub fn GenerativeUiLifecycle::dispatch(
  self : GenerativeUiLifecycle,
  event : GenerativeUiEvent,
) -> GenerativeUiTransition {
  match event {
    Start(base_revision~) => self.start(base_revision)
    Input(input) => self.accept_input(input)
    CandidateValid(generation_id~, current_revision~) =>
      self.accept_valid_candidate(generation_id, current_revision)
    CandidateInvalid(generation_id~, message~) =>
      self.reject_candidate(generation_id, message)
    DryRunSucceeded(generation_id~) => self.accept_dry_run(generation_id)
    DryRunFailed(generation_id~, message~) =>
      self.reject_dry_run(generation_id, message)
    ApplySucceeded(generation_id~, revision~) =>
      self.accept_apply(generation_id, revision)
    ApplyFailed(generation_id~, message~) =>
      self.fail_apply(generation_id, message)
  }
}

///|
fn GenerativeUiLifecycle::begin_generation(
  self : GenerativeUiLifecycle,
  base_revision : GenerativeUiRevision,
) -> GenerativeUiTransition {
  let generation_id = GenerativeUiGenerationId(self.next_generation_id)
  self.next_generation_id += 1
  self.state = Active({
    generation_id,
    base_revision,
    chunks: [],
    source_length: 0,
    stage: Receiving,
  })
  Started(generation_id~)
}

///|
fn GenerativeUiLifecycle::start(
  self : GenerativeUiLifecycle,
  base_revision : GenerativeUiRevision,
) -> GenerativeUiTransition {
  match self.state {
    Idle => self.begin_generation(base_revision)
    Active(_) => Ignored(reason=EventNotAcceptedInPhase)
    Terminal(_) => Ignored(reason=TerminalState)
  }
}

///|
fn GenerativeUiLifecycle::finish(
  self : GenerativeUiLifecycle,
  gen : ActiveGeneration,
  outcome : TerminalOutcome,
) -> Unit {
  self.state = Terminal({
    generation_id: gen.generation_id,
    base_revision: gen.base_revision,
    chunks: gen.chunks,
    outcome,
  })
}

///|
fn GenerativeUiLifecycle::reject(
  self : GenerativeUiLifecycle,
  gen : ActiveGeneration,
  reason : GenerativeUiRejection,
) -> GenerativeUiTransition {
  self.finish(gen, Rejected(reason))
  Rejected(reason~)
}

///|
fn GenerativeUiLifecycle::fail(
  self : GenerativeUiLifecycle,
  gen : ActiveGeneration,
  reason : GenerativeUiRejection,
) -> GenerativeUiTransition {
  self.finish(gen, Failed(reason))
  Failed(reason~)
}

///|
fn GenerativeUiLifecycle::accept_input(
  self : GenerativeUiLifecycle,
  input : GenerativeUiInput,
) -> GenerativeUiTransition {
  match self.state {
    Active({ stage: Applying, .. }) if input.body is Cancel =>
      Ignored(reason=CancellationTooLate)
    Terminal(_) => Ignored(reason=TerminalState)
    Idle => Ignored(reason=EventNotAcceptedInPhase)
    Active(gen) => {
      if input.generation_id != gen.generation_id ||
        input.base_revision != gen.base_revision {
        return Ignored(reason=StaleGeneration)
      }
      match input.body {
        Cancel => {
          self.finish(gen, Cancelled)
          Cancelled
        }
        Chunk(payload) => self.accept_chunk(gen, input.sequence, payload)
        Final => self.accept_final(gen, input.sequence)
      }
    }
  }
}

///|
fn GenerativeUiLifecycle::accept_chunk(
  self : GenerativeUiLifecycle,
  gen : ActiveGeneration,
  sequence : Int32,
  payload : String,
) -> GenerativeUiTransition {
  guard gen.stage is Receiving else {
    return Ignored(reason=EventNotAcceptedInPhase)
  }
  if sequence < 0 {
    return self.reject(gen, InvalidSequence(sequence~))
  }
  let next_sequence = gen.chunks.length()
  if sequence < next_sequence {
    match gen.chunks.get(sequence) {
      Some(previous) if previous == payload => return DuplicateChunk(sequence~)
      _ => return self.reject(gen, ConflictingDuplicate(sequence~))
    }
  }
  if sequence > next_sequence {
    return self.reject(
      gen,
      SequenceGap(expected=next_sequence, received=sequence),
    )
  }
  guard next_sequence < GENERATIVE_UI_MAX_CHUNKS else {
    return self.reject(gen, InputLimitExceeded(limit=ChunkCount))
  }
  let payload_length = payload.length()
  guard payload_length <= GENERATIVE_UI_MAX_CHUNK_LENGTH else {
    return self.reject(gen, InputLimitExceeded(limit=ChunkLength))
  }
  guard payload_length <= GENERATIVE_UI_MAX_SOURCE_LENGTH - gen.source_length else {
    return self.reject(gen, InputLimitExceeded(limit=SourceLength))
  }
  gen.chunks.push(payload)
  gen.source_length += payload_length
  ChunkAccepted(sequence~)
}

///|
fn GenerativeUiLifecycle::accept_final(
  self : GenerativeUiLifecycle,
  gen : ActiveGeneration,
  sequence : Int32,
) -> GenerativeUiTransition {
  guard gen.stage is Receiving else {
    return Ignored(reason=EventNotAcceptedInPhase)
  }
  let next_sequence = gen.chunks.length()
  if sequence != next_sequence {
    return self.reject(
      gen,
      SequenceGap(expected=next_sequence, received=sequence),
    )
  }
  gen.stage = Validating
  Finalized
}

///|
fn GenerativeUiLifecycle::accept_valid_candidate(
  self : GenerativeUiLifecycle,
  generation_id : GenerativeUiGenerationId,
  current_revision : GenerativeUiRevision,
) -> GenerativeUiTransition {
  match self.state {
    Active(gen) if gen.stage is Validating => {
      if generation_id != gen.generation_id {
        return Ignored(reason=StaleGeneration)
      }
      if current_revision != gen.base_revision {
        return self.reject(
          gen,
          BaseRevisionMismatch(
            expected=gen.base_revision,
            received=current_revision,
          ),
        )
      }
      gen.stage = DryRunning
      DryRunStarted
    }
    Terminal(_) => Ignored(reason=TerminalState)
    Idle | Active(_) => Ignored(reason=EventNotAcceptedInPhase)
  }
}

///|
fn GenerativeUiLifecycle::reject_candidate(
  self : GenerativeUiLifecycle,
  generation_id : GenerativeUiGenerationId,
  message : String,
) -> GenerativeUiTransition {
  match self.state {
    Active(gen) if gen.stage is Validating => {
      if generation_id != gen.generation_id {
        return Ignored(reason=StaleGeneration)
      }
      self.reject(gen, InvalidCandidate(message~))
    }
    Terminal(_) => Ignored(reason=TerminalState)
    Idle | Active(_) => Ignored(reason=EventNotAcceptedInPhase)
  }
}

///|
fn GenerativeUiLifecycle::accept_dry_run(
  self : GenerativeUiLifecycle,
  generation_id : GenerativeUiGenerationId,
) -> GenerativeUiTransition {
  match self.state {
    Active(gen) if gen.stage is DryRunning => {
      if generation_id != gen.generation_id {
        return Ignored(reason=StaleGeneration)
      }
      gen.stage = Applying
      ApplyStarted
    }
    Terminal(_) => Ignored(reason=TerminalState)
    Idle | Active(_) => Ignored(reason=EventNotAcceptedInPhase)
  }
}

///|
fn GenerativeUiLifecycle::reject_dry_run(
  self : GenerativeUiLifecycle,
  generation_id : GenerativeUiGenerationId,
  message : String,
) -> GenerativeUiTransition {
  match self.state {
    Active(gen) if gen.stage is DryRunning => {
      if generation_id != gen.generation_id {
        return Ignored(reason=StaleGeneration)
      }
      self.reject(gen, DryRunFailed(message~))
    }
    Terminal(_) => Ignored(reason=TerminalState)
    Idle | Active(_) => Ignored(reason=EventNotAcceptedInPhase)
  }
}

///|
fn GenerativeUiLifecycle::accept_apply(
  self : GenerativeUiLifecycle,
  generation_id : GenerativeUiGenerationId,
  committed_revision : GenerativeUiRevision,
) -> GenerativeUiTransition {
  match self.state {
    Active(gen) if gen.stage is Applying => {
      if generation_id != gen.generation_id {
        return Ignored(reason=StaleGeneration)
      }
      let expected_revision = gen.base_revision.next()
      if committed_revision != expected_revision {
        return self.fail(
          gen,
          ApplyRevisionMismatch(
            expected=expected_revision,
            received=committed_revision,
          ),
        )
      }
      self.finish(gen, Committed(committed_revision))
      Committed(revision=committed_revision)
    }
    Terminal(_) => Ignored(reason=TerminalState)
    Idle | Active(_) => Ignored(reason=EventNotAcceptedInPhase)
  }
}

///|
fn GenerativeUiLifecycle::fail_apply(
  self : GenerativeUiLifecycle,
  generation_id : GenerativeUiGenerationId,
  message : String,
) -> GenerativeUiTransition {
  match self.state {
    Active(gen) if gen.stage is Applying => {
      if generation_id != gen.generation_id {
        return Ignored(reason=StaleGeneration)
      }
      self.fail(gen, ApplyFailed(message~))
    }
    Terminal(_) => Ignored(reason=TerminalState)
    Idle | Active(_) => Ignored(reason=EventNotAcceptedInPhase)
  }
}
