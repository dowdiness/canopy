// Model-driven fault contract for Loomark's authenticated sync lifecycle.
//
// Models the HTTP operations and decoupled commit/acknowledgement boundary
// between the Loomark browser client and the Cloudflare Worker + D1 sync API:
//   - account  : GET /api/account      (startup account resolution)
//   - discover : GET /api/documents    (initial remote catalog discovery)
//   - put      : PUT /api/documents/*  (durable save, commit, receipt replay, ack)
//
// Scope: 1 account, 1 document, 1 logical save operation, bounded retries.
// Server commit (`serverCommit` / `replayReceipt`) is separated from response
// delivery (`responseLost` / `acceptReceipt`) and client IndexedDB persistence
// (`persistAcknowledgement`), matching `sync_transition.mbt`, `replication.mbt`,
// and `server/internal/document_store/store.mbt`.
//
// `action step` + `val safety` are checked by `quint run --invariant safety`
// before each deterministic witness `run` is exported to ITF and compiled into
// a committed chaosbringer FaultPlan (`plans/*.plan.json`).
module sync_faults {
  var accountState: str       // unstarted | fulfilled | unavailable
  var discoverState: str      // unstarted | fulfilled | unavailable
  var editStarted: bool
  var clientPhase: str        // none | sending | awaiting-persist | ready
  var clientOpId: int         // 0 when none, 1 for the logical save operation
  var sentOpIds: Set[int]     // distinct operationIds transmitted on PUTs
  var inFlight: str           // none | put-sent | response-ready
  var responseOpId: int       // operationId carried by an in-flight 200 response
  var responseRevision: int   // revision carried by an in-flight 200 response
  var serverRevision: int     // 0 before commit, 1 after commit
  var receipts: int -> int    // operationId -> committed revision
  var pendingAckRevision: int // accepted revision awaiting IndexedDB persistence
  var clientAckRevision: int  // durable baseline revision in IndexedDB
  var putAttempts: int
  var localEditPreserved: bool
  var ui: str                 // idle | syncing | retrying | synced | local-only
  var log: List[{ kind: str, op: str }]

  pure val MAX_PUT_ATTEMPTS = 3

  // --- Derived observables (avoid redundant state variables) ------------
  val serverSaved = serverRevision > 0
  val receiptCount = receipts.keys().size()
  val clientAcknowledged = clientAckRevision > 0
  val pendingOperation = clientPhase == "sending" or clientPhase == "awaiting-persist"
  val distinctOperationIds = sentOpIds.size()

  action init = all {
    accountState' = "unstarted",
    discoverState' = "unstarted",
    editStarted' = false,
    clientPhase' = "none",
    clientOpId' = 0,
    sentOpIds' = Set(),
    inFlight' = "none",
    responseOpId' = 0,
    responseRevision' = 0,
    serverRevision' = 0,
    receipts' = Map(),
    pendingAckRevision' = 0,
    clientAckRevision' = 0,
    putAttempts' = 0,
    localEditPreserved' = false,
    ui' = "idle",
    log' = List(),
  }

  action accountFulfil = all {
    accountState == "unstarted",
    accountState' = "fulfilled",
    discoverState' = discoverState,
    editStarted' = editStarted,
    clientPhase' = clientPhase,
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds,
    inFlight' = inFlight,
    responseOpId' = responseOpId,
    responseRevision' = responseRevision,
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = pendingAckRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = putAttempts,
    localEditPreserved' = true,
    ui' = ui,
    log' = log.append({ kind: "fulfil", op: "account" }),
  }

  action accountUnavailable = all {
    accountState == "unstarted",
    accountState' = "unavailable",
    discoverState' = discoverState,
    editStarted' = editStarted,
    clientPhase' = clientPhase,
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds,
    inFlight' = inFlight,
    responseOpId' = responseOpId,
    responseRevision' = responseRevision,
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = pendingAckRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = putAttempts,
    localEditPreserved' = true,
    ui' = "local-only",
    log' = log.append({ kind: "status", op: "account" }),
  }

  action discoverFulfil = all {
    accountState == "fulfilled",
    discoverState == "unstarted",
    accountState' = accountState,
    discoverState' = "fulfilled",
    editStarted' = editStarted,
    clientPhase' = clientPhase,
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds,
    inFlight' = inFlight,
    responseOpId' = responseOpId,
    responseRevision' = responseRevision,
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = pendingAckRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = putAttempts,
    localEditPreserved' = true,
    ui' = ui,
    log' = log.append({ kind: "fulfil", op: "discover" }),
  }

  action discoverUnavailable = all {
    accountState == "fulfilled",
    discoverState == "unstarted",
    accountState' = accountState,
    discoverState' = "unavailable",
    editStarted' = editStarted,
    clientPhase' = clientPhase,
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds,
    inFlight' = inFlight,
    responseOpId' = responseOpId,
    responseRevision' = responseRevision,
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = pendingAckRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = putAttempts,
    localEditPreserved' = true,
    ui' = ui,
    log' = log.append({ kind: "status", op: "discover" }),
  }

  action userTypes = all {
    accountState != "unstarted",
    not(editStarted),
    accountState' = accountState,
    discoverState' = discoverState,
    editStarted' = true,
    clientPhase' = clientPhase,
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds,
    inFlight' = inFlight,
    responseOpId' = responseOpId,
    responseRevision' = responseRevision,
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = pendingAckRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = putAttempts,
    localEditPreserved' = true,
    ui' = if (accountState == "fulfilled") "idle" else "local-only",
    log' = log.append({ kind: "start", op: "-" }),
  }

  // Client persists PendingOperation (`LivePhase::Sending`) and dispatches PUT #1.
  action beginPut = all {
    accountState == "fulfilled",
    editStarted,
    clientPhase == "none",
    inFlight == "none",
    putAttempts == 0,
    accountState' = accountState,
    discoverState' = discoverState,
    editStarted' = editStarted,
    clientPhase' = "sending",
    clientOpId' = 1,
    sentOpIds' = sentOpIds.union(Set(1)),
    inFlight' = "put-sent",
    responseOpId' = 0,
    responseRevision' = 0,
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = pendingAckRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = 1,
    localEditPreserved' = true,
    ui' = "syncing",
    log' = log,
  }

  // Request fails before reaching D1 commit (HTTP 503, network reject, or abort).
  action putFailsBeforeCommit(kind: str): bool = all {
    inFlight == "put-sent",
    clientPhase == "sending",
    accountState' = accountState,
    discoverState' = discoverState,
    editStarted' = editStarted,
    clientPhase' = clientPhase,
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds,
    inFlight' = "none",
    responseOpId' = 0,
    responseRevision' = 0,
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = pendingAckRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = putAttempts,
    localEditPreserved' = true,
    ui' = "retrying",
    log' = log.append({ kind: kind, op: "put" }),
  }

  // Server atomically commits the new operationId, advancing revision and storing a receipt.
  // The client has not received the response yet and remains unacknowledged.
  action serverCommit = all {
    inFlight == "put-sent",
    clientPhase == "sending",
    not(clientOpId.in(receipts.keys())),
    accountState' = accountState,
    discoverState' = discoverState,
    editStarted' = editStarted,
    clientPhase' = clientPhase,
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds,
    inFlight' = "response-ready",
    responseOpId' = clientOpId,
    responseRevision' = serverRevision + 1,
    serverRevision' = serverRevision + 1,
    receipts' = receipts.put(clientOpId, serverRevision + 1),
    pendingAckRevision' = pendingAckRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = putAttempts,
    localEditPreserved' = true,
    ui' = ui,
    log' = log,
  }

  // Server recognizes the already-committed operationId in `loomark_receipt` and
  // replays its saved revision without advancing `serverRevision` or writing again.
  action replayReceipt = all {
    inFlight == "put-sent",
    clientPhase == "sending",
    clientOpId.in(receipts.keys()),
    accountState' = accountState,
    discoverState' = discoverState,
    editStarted' = editStarted,
    clientPhase' = clientPhase,
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds,
    inFlight' = "response-ready",
    responseOpId' = clientOpId,
    responseRevision' = receipts.get(clientOpId),
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = pendingAckRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = putAttempts,
    localEditPreserved' = true,
    ui' = ui,
    log' = log,
  }

  // Committed (or replayed) HTTP 200 response is lost before reaching the client.
  // Server state remains intact; client stays in `sending` and enters `retrying`.
  action responseLost = all {
    inFlight == "response-ready",
    clientPhase == "sending",
    accountState' = accountState,
    discoverState' = discoverState,
    editStarted' = editStarted,
    clientPhase' = clientPhase,
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds,
    inFlight' = "none",
    responseOpId' = 0,
    responseRevision' = 0,
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = pendingAckRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = putAttempts,
    localEditPreserved' = true,
    ui' = "retrying",
    log' = log.append({ kind: "loseResponse", op: "put" }),
  }

  // Client retries the pending save reusing the exact persisted `clientOpId`.
  action retryPut = all {
    accountState == "fulfilled",
    clientPhase == "sending",
    inFlight == "none",
    ui == "retrying",
    putAttempts < MAX_PUT_ATTEMPTS,
    accountState' = accountState,
    discoverState' = discoverState,
    editStarted' = editStarted,
    clientPhase' = clientPhase,
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds.union(Set(clientOpId)),
    inFlight' = "put-sent",
    responseOpId' = 0,
    responseRevision' = 0,
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = pendingAckRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = putAttempts + 1,
    localEditPreserved' = true,
    ui' = "syncing",
    log' = log,
  }

  // Client validates operationId and expected next revision (`sync_transition.mbt:acknowledge`)
  // and submits the receipt write to IndexedDB (`replication.mbt:finish_delivery`).
  // Durable baseline and UI are not yet converged until persistence completes.
  action acceptReceipt = all {
    inFlight == "response-ready",
    clientPhase == "sending",
    responseOpId == clientOpId,
    responseRevision == clientAckRevision + 1,
    accountState' = accountState,
    discoverState' = discoverState,
    editStarted' = editStarted,
    clientPhase' = "awaiting-persist",
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds,
    inFlight' = "none",
    responseOpId' = 0,
    responseRevision' = 0,
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = responseRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = putAttempts,
    localEditPreserved' = true,
    ui' = ui,
    log' = log.append({ kind: "fulfil", op: "put" }),
  }

  // IndexedDB persistence completes (`replication.mbt:complete`), advancing durable
  // baseline revision, clearing PendingOperation (`LivePhase::Ready`), and settling UI.
  action persistAcknowledgement = all {
    clientPhase == "awaiting-persist",
    inFlight == "none",
    accountState' = accountState,
    discoverState' = discoverState,
    editStarted' = editStarted,
    clientPhase' = "ready",
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds,
    inFlight' = "none",
    responseOpId' = 0,
    responseRevision' = 0,
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = 0,
    clientAckRevision' = pendingAckRevision,
    putAttempts' = putAttempts,
    localEditPreserved' = true,
    ui' = "synced",
    log' = log,
  }

  action stutter = all {
    ui == "synced"
      or (accountState == "unavailable" and editStarted)
      or (clientPhase == "sending" and inFlight == "none" and putAttempts >= MAX_PUT_ATTEMPTS),
    accountState' = accountState,
    discoverState' = discoverState,
    editStarted' = editStarted,
    clientPhase' = clientPhase,
    clientOpId' = clientOpId,
    sentOpIds' = sentOpIds,
    inFlight' = inFlight,
    responseOpId' = responseOpId,
    responseRevision' = responseRevision,
    serverRevision' = serverRevision,
    receipts' = receipts,
    pendingAckRevision' = pendingAckRevision,
    clientAckRevision' = clientAckRevision,
    putAttempts' = putAttempts,
    localEditPreserved' = localEditPreserved,
    ui' = ui,
    log' = log,
  }

  action step = any {
    accountFulfil,
    accountUnavailable,
    discoverFulfil,
    discoverUnavailable,
    userTypes,
    beginPut,
    putFailsBeforeCommit("status"),
    putFailsBeforeCommit("reject"),
    putFailsBeforeCommit("abort"),
    serverCommit,
    replayReceipt,
    responseLost,
    retryPut,
    acceptReceipt,
    persistAcknowledgement,
    stutter,
  }

  // --- Safety invariants ------------------------------------------------
  // 1) At-most-once commit: a single logical save produces at most revision 1
  //    and at most 1 receipt, enforced by real receipt lookup (no clamping).
  val atMostOnceCommit =
    serverRevision <= 1 and
    receiptCount <= 1

  // 2) Receipt consistency: serverSaved iff receipt exists, and every stored
  //    receipt matches the committed server revision.
  val receiptConsistency =
    (receiptCount == 0 implies serverRevision == 0) and
    (receiptCount > 0 implies
      serverRevision >= 1 and
      receipts.keys().forall(opId => receipts.get(opId) == serverRevision))

  // 3) No phantom acknowledgement: client never acknowledges beyond server state.
  val noPhantomAck =
    clientAckRevision <= serverRevision and
    pendingAckRevision <= serverRevision and
    (clientAcknowledged implies serverSaved)

  // 4) Stable retry identity: every PUT for this logical save reuses operationId 1.
  val stableRetryIdentity =
    putAttempts == 0 or (clientOpId == 1 and sentOpIds == Set(1))

  // 5) No premature sync completion: UI is "synced" iff durable ack completed
  //    and no PendingOperation remains.
  val noPrematureSync =
    (ui == "synced") == (clientPhase == "ready" and clientAcknowledged and not(pendingOperation))

  // 6) No lost local edit.
  val noLostLocalEdit =
    accountState == "unstarted" or localEditPreserved

  // 7) No PUT without an authenticated account.
  val noPutWithoutAccount =
    accountState != "unavailable" or putAttempts == 0

  // 8) Bounded recovery readiness (distinct from unconditional liveness):
  //    while retries remain after a lost or failed PUT, the client stays retryable
  //    rather than deadlocking or claiming sync; if all MAX_PUT_ATTEMPTS fail or
  //    lose responses, the client remains in `retrying` with preserved local state.
  val boundedRecoveryReady =
    (clientPhase == "sending" and inFlight == "none" and putAttempts > 0) implies ui == "retrying"

  val safety =
    atMostOnceCommit and
    receiptConsistency and
    noPhantomAck and
    stableRetryIdentity and
    noPrematureSync and
    noLostLocalEdit and
    noPutWithoutAccount and
    boundedRecoveryReady

  // --- Existing 8 deterministic witness runs ----------------------------
  run putCleanPassTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(serverCommit)
      .then(acceptReceipt)
      .then(persistAcknowledgement)
      .expect(
        safety and ui == "synced" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and clientAcknowledged and not(pendingOperation) and
        distinctOperationIds == 1 and putAttempts == 1
      )

  run putStatus503RetryTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(putFailsBeforeCommit("status"))
      .then(retryPut)
      .then(serverCommit)
      .then(acceptReceipt)
      .then(persistAcknowledgement)
      .expect(
        safety and ui == "synced" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and clientAcknowledged and not(pendingOperation) and
        distinctOperationIds == 1 and putAttempts == 2
      )

  run putDouble503RetryTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(putFailsBeforeCommit("status"))
      .then(retryPut)
      .then(putFailsBeforeCommit("status"))
      .then(retryPut)
      .then(serverCommit)
      .then(acceptReceipt)
      .then(persistAcknowledgement)
      .expect(
        safety and ui == "synced" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and clientAcknowledged and not(pendingOperation) and
        distinctOperationIds == 1 and putAttempts == 3
      )

  run putExhaustedRetryingTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(putFailsBeforeCommit("status"))
      .then(retryPut)
      .then(putFailsBeforeCommit("status"))
      .then(retryPut)
      .then(putFailsBeforeCommit("status"))
      .expect(
        safety and ui == "retrying" and not(serverSaved) and serverRevision == 0 and
        receiptCount == 0 and not(clientAcknowledged) and pendingOperation and
        distinctOperationIds == 1 and putAttempts == 3
      )

  run putRejectRetryTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(putFailsBeforeCommit("reject"))
      .then(retryPut)
      .then(serverCommit)
      .then(acceptReceipt)
      .then(persistAcknowledgement)
      .expect(
        safety and ui == "synced" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and clientAcknowledged and not(pendingOperation) and
        distinctOperationIds == 1 and putAttempts == 2
      )

  run putAbortRetryTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(putFailsBeforeCommit("abort"))
      .then(retryPut)
      .then(serverCommit)
      .then(acceptReceipt)
      .then(persistAcknowledgement)
      .expect(
        safety and ui == "synced" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and clientAcknowledged and not(pendingOperation) and
        distinctOperationIds == 1 and putAttempts == 2
      )

  run discover503ThenPutOkTest =
    init
      .then(accountFulfil)
      .then(discoverUnavailable)
      .then(userTypes)
      .then(beginPut)
      .then(serverCommit)
      .then(acceptReceipt)
      .then(persistAcknowledgement)
      .expect(
        safety and ui == "synced" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and clientAcknowledged and not(pendingOperation) and
        distinctOperationIds == 1 and putAttempts == 1
      )

  run account503LocalOnlyTest =
    init
      .then(accountUnavailable)
      .then(userTypes)
      .expect(
        safety and ui == "local-only" and not(serverSaved) and serverRevision == 0 and
        receiptCount == 0 and not(clientAcknowledged) and not(pendingOperation) and
        distinctOperationIds == 0 and putAttempts == 0
      )

  // --- New commit / response-loss / idempotent-replay witness runs ------

  // 1) Server commits rev=1 + receipt=1, response is lost; client stays unacknowledged.
  run putCommitResponseLostTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(serverCommit)
      .then(responseLost)
      .expect(
        safety and ui == "retrying" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and not(clientAcknowledged) and pendingOperation and
        distinctOperationIds == 1 and putAttempts == 1
      )

  // 2) Server commits, response lost, retry with same operationId replays receipt -> synced.
  run putCommitResponseLostRetryTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(serverCommit)
      .then(responseLost)
      .then(retryPut)
      .then(replayReceipt)
      .then(acceptReceipt)
      .then(persistAcknowledgement)
      .expect(
        safety and ui == "synced" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and clientAcknowledged and not(pendingOperation) and
        distinctOperationIds == 1 and putAttempts == 2
      )

  // 3) Server commits, response lost twice across retries, third PUT replays receipt -> synced.
  run putCommitResponseLostRepeatedTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(serverCommit)
      .then(responseLost)
      .then(retryPut)
      .then(replayReceipt)
      .then(responseLost)
      .then(retryPut)
      .then(replayReceipt)
      .then(acceptReceipt)
      .then(persistAcknowledgement)
      .expect(
        safety and ui == "synced" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and clientAcknowledged and not(pendingOperation) and
        distinctOperationIds == 1 and putAttempts == 3
      )

  // 4) PUT #1 fails pre-commit (503), PUT #2 commits + loses response, PUT #3 replays -> synced.
  run putPrecommitFailureThenResponseLostTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(putFailsBeforeCommit("status"))
      .then(retryPut)
      .then(serverCommit)
      .then(responseLost)
      .then(retryPut)
      .then(replayReceipt)
      .then(acceptReceipt)
      .then(persistAcknowledgement)
      .expect(
        safety and ui == "synced" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and clientAcknowledged and not(pendingOperation) and
        distinctOperationIds == 1 and putAttempts == 3
      )

  // 5) Server commits, every retry loses response until attempts are exhausted -> stays retrying.
  run putCommitResponseLostExhaustedTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(serverCommit)
      .then(responseLost)
      .then(retryPut)
      .then(replayReceipt)
      .then(responseLost)
      .then(retryPut)
      .then(replayReceipt)
      .then(responseLost)
      .expect(
        safety and ui == "retrying" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and not(clientAcknowledged) and pendingOperation and
        distinctOperationIds == 1 and putAttempts == 3
      )
}
