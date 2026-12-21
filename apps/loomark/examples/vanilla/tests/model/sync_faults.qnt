// Model-driven fault contract for Loomark's authenticated sync lifecycle.
//
// Models the HTTP operations and decoupled commit/acknowledgement boundary
// between the Loomark browser client and the Cloudflare Worker + D1 sync API:
//   - account  : GET /api/account      (startup account resolution)
//   - discover : GET /api/documents    (initial remote catalog discovery)
//   - put      : PUT /api/documents/*  (durable save, commit, receipt replay, ack)
//
// Scope: 1 account, 1 document, 1 logical save operation, bounded retries.
// Sum types (`ClientState`, `InFlight`) make invalid state combinations
// unrepresentable by construction, matching `modules/sync-store/core/sync.mbt`,
// `modules/sync-store/core/local.mbt`, and `server/internal/document_store/store.mbt`.
module sync_faults {
  type Account = AccUnstarted | AccFulfilled | AccUnavailable
  type Discover = DiscUnstarted | DiscFulfilled | DiscUnavailable
  type ClientState =
    | ClientIdle
    | ClientSending(int)                             // persisted PendingOperation(opId)
    | ClientAwaitingPersist({ opId: int, rev: int }) // receipt accepted, IndexedDB write pending
    | ClientPersistFailed({ opId: int, rev: int })   // IndexedDB receipt write failed, retryable
    | ClientReady(int)                               // durable baseline revision persisted
  type InFlight =
    | NoFlight
    | PutSent
    | ResponseReady({ opId: int, rev: int })

  var account: Account
  var discover: Discover
  var editStarted: bool
  var client: ClientState
  var inFlight: InFlight
  var serverRevision: int        // 0 before commit, 1 after commit
  var receipts: int -> int       // operationId -> committed revision
  var sentOpIds: Set[int]        // distinct operationIds transmitted on PUTs
  var putAttempts: int
  var ui: str                    // idle | syncing | retrying | unsaved | synced | local-only
  var log: List[{ kind: str, op: str }]

  pure val MAX_PUT_ATTEMPTS = 3

  // --- Derived observables ----------------------------------------------
  val serverSaved = serverRevision > 0
  val receiptCount = receipts.keys().size()
  val clientAckRevision = match client {
    | ClientReady(rev) => rev
    | _ => 0
  }
  val clientAcknowledged = clientAckRevision > 0
  val pendingOperation = match client {
    | ClientSending(_) => true
    | ClientAwaitingPersist(_) => true
    | ClientPersistFailed(_) => true
    | _ => false
  }
  val distinctOperationIds = sentOpIds.size()

  // --- Pure sum-type projections ----------------------------------------
  pure def isSending(c: ClientState): bool = match c {
    | ClientSending(_) => true
    | _ => false
  }

  pure def sendingOpId(c: ClientState): int = match c {
    | ClientSending(opId) => opId
    | _ => 0
  }

  pure def isAwaitingPersist(c: ClientState): bool = match c {
    | ClientAwaitingPersist(_) => true
    | _ => false
  }

  pure def isPersistFailed(c: ClientState): bool = match c {
    | ClientPersistFailed(_) => true
    | _ => false
  }

  pure def pendingAckOpId(c: ClientState): int = match c {
    | ClientAwaitingPersist(ack) => ack.opId
    | ClientPersistFailed(ack) => ack.opId
    | _ => 0
  }

  pure def pendingAckRevision(c: ClientState): int = match c {
    | ClientAwaitingPersist(ack) => ack.rev
    | ClientPersistFailed(ack) => ack.rev
    | _ => 0
  }

  pure def isResponseReady(f: InFlight): bool = match f {
    | ResponseReady(_) => true
    | _ => false
  }

  pure def readyOpId(f: InFlight): int = match f {
    | ResponseReady(resp) => resp.opId
    | _ => 0
  }

  pure def readyRevision(f: InFlight): int = match f {
    | ResponseReady(resp) => resp.rev
    | _ => 0
  }

  action init = all {
    account' = AccUnstarted,
    discover' = DiscUnstarted,
    editStarted' = false,
    client' = ClientIdle,
    inFlight' = NoFlight,
    serverRevision' = 0,
    receipts' = Map(),
    sentOpIds' = Set(),
    putAttempts' = 0,
    ui' = "idle",
    log' = List(),
  }

  action accountFulfil = all {
    account == AccUnstarted,
    account' = AccFulfilled,
    discover' = discover,
    editStarted' = editStarted,
    client' = client,
    inFlight' = inFlight,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
    ui' = ui,
    log' = log.append({ kind: "fulfil", op: "account" }),
  }

  action accountUnavailable = all {
    account == AccUnstarted,
    account' = AccUnavailable,
    discover' = discover,
    editStarted' = editStarted,
    client' = client,
    inFlight' = inFlight,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
    ui' = "local-only",
    log' = log.append({ kind: "status", op: "account" }),
  }

  action discoverFulfil = all {
    account == AccFulfilled,
    discover == DiscUnstarted,
    account' = account,
    discover' = DiscFulfilled,
    editStarted' = editStarted,
    client' = client,
    inFlight' = inFlight,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
    ui' = ui,
    log' = log.append({ kind: "fulfil", op: "discover" }),
  }

  action discoverUnavailable = all {
    account == AccFulfilled,
    discover == DiscUnstarted,
    account' = account,
    discover' = DiscUnavailable,
    editStarted' = editStarted,
    client' = client,
    inFlight' = inFlight,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
    ui' = ui,
    log' = log.append({ kind: "status", op: "discover" }),
  }

  action userTypes = all {
    account != AccUnstarted,
    not(editStarted),
    account' = account,
    discover' = discover,
    editStarted' = true,
    client' = client,
    inFlight' = inFlight,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
    ui' = if (account == AccFulfilled) "idle" else "local-only",
    log' = log.append({ kind: "start", op: "-" }),
  }

  // Client persists PendingOperation (`LivePhase::Sending`) and dispatches PUT #1.
  action beginPut = all {
    account == AccFulfilled,
    editStarted,
    client == ClientIdle,
    inFlight == NoFlight,
    putAttempts == 0,
    account' = account,
    discover' = discover,
    editStarted' = editStarted,
    client' = ClientSending(1),
    inFlight' = PutSent,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds.union(Set(1)),
    putAttempts' = 1,
    ui' = "syncing",
    log' = log,
  }

  // Request fails before reaching D1 commit (HTTP 503, network reject, or abort).
  action putFailsBeforeCommit(kind: str): bool = all {
    inFlight == PutSent,
    isSending(client),
    account' = account,
    discover' = discover,
    editStarted' = editStarted,
    client' = client,
    inFlight' = NoFlight,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
    ui' = "retrying",
    log' = log.append({ kind: kind, op: "put" }),
  }

  // Server atomically commits the new operationId, advancing revision and storing a receipt.
  // Client remains in `ClientSending` and unacknowledged until the response is received and persisted.
  action serverCommit = all {
    inFlight == PutSent,
    isSending(client),
    val opId = sendingOpId(client)
    not(opId.in(receipts.keys())),
    val nextRev = serverRevision + 1
    all {
      account' = account,
      discover' = discover,
      editStarted' = editStarted,
      client' = client,
      inFlight' = ResponseReady({ opId: sendingOpId(client), rev: nextRev }),
      serverRevision' = nextRev,
      receipts' = receipts.put(sendingOpId(client), nextRev),
      sentOpIds' = sentOpIds,
      putAttempts' = putAttempts,
      ui' = ui,
      log' = log,
    }
  }

  // Server recognizes the already-committed operationId in `loomark_receipt` and
  // replays its saved revision without advancing `serverRevision` or writing again.
  action replayReceipt = all {
    inFlight == PutSent,
    isSending(client),
    sendingOpId(client).in(receipts.keys()),
    account' = account,
    discover' = discover,
    editStarted' = editStarted,
    client' = client,
    inFlight' = ResponseReady({ opId: sendingOpId(client), rev: receipts.get(sendingOpId(client)) }),
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
    ui' = ui,
    log' = log,
  }

  // Committed (or replayed) HTTP 200 response is lost before reaching the client.
  // Server state remains intact; client stays in `ClientSending` and enters `retrying`.
  action responseLost = all {
    isResponseReady(inFlight),
    isSending(client),
    account' = account,
    discover' = discover,
    editStarted' = editStarted,
    client' = client,
    inFlight' = NoFlight,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
    ui' = "retrying",
    log' = log.append({ kind: "loseResponse", op: "put" }),
  }

  // Client retries the pending save reusing the exact persisted `opId`.
  action retryPut = all {
    account == AccFulfilled,
    isSending(client),
    inFlight == NoFlight,
    ui == "retrying",
    putAttempts < MAX_PUT_ATTEMPTS,
    account' = account,
    discover' = discover,
    editStarted' = editStarted,
    client' = client,
    inFlight' = PutSent,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds.union(Set(sendingOpId(client))),
    putAttempts' = putAttempts + 1,
    ui' = "syncing",
    log' = log,
  }

  // Client validates operationId and expected next revision (`modules/sync-store/core/sync.mbt:delivery_completed`)
  // and submits the receipt write to IndexedDB (`modules/sync-store/core/local.mbt:persist_doc`).
  // Durable baseline and UI are not yet converged until persistence completes.
  action acceptReceipt = all {
    isSending(client),
    isResponseReady(inFlight),
    readyOpId(inFlight) == sendingOpId(client),
    readyRevision(inFlight) == clientAckRevision + 1,
    account' = account,
    discover' = discover,
    editStarted' = editStarted,
    client' = ClientAwaitingPersist({ opId: sendingOpId(client), rev: readyRevision(inFlight) }),
    inFlight' = NoFlight,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
    ui' = ui,
    log' = log.append({ kind: "fulfil", op: "put" }),
  }

  // IndexedDB receipt write fails (`modules/sync-store/core/local.mbt:save_completed` with Err):
  // baseline does not advance, client does not claim `synced`, and save remains retryable.
  action persistFails = all {
    isAwaitingPersist(client),
    inFlight == NoFlight,
    account' = account,
    discover' = discover,
    editStarted' = editStarted,
    client' = ClientPersistFailed({ opId: pendingAckOpId(client), rev: pendingAckRevision(client) }),
    inFlight' = NoFlight,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
    ui' = "unsaved",
    log' = log.append({ kind: "persistFail", op: "persist" }),
  }

  // Client retries the failed IndexedDB receipt write (`RetrySave(id)` -> `modules/sync-store/core/local.mbt:retry_save`)
  // without issuing another network PUT.
  action retryPersist = all {
    isPersistFailed(client),
    inFlight == NoFlight,
    account' = account,
    discover' = discover,
    editStarted' = editStarted,
    client' = ClientAwaitingPersist({ opId: pendingAckOpId(client), rev: pendingAckRevision(client) }),
    inFlight' = NoFlight,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
    ui' = "syncing",
    log' = log,
  }

  // IndexedDB persistence completes (`modules/sync-store/core/local.mbt:save_completed` with Ok), advancing durable
  // baseline revision, clearing PendingOperation (`LivePhase::Ready`), and settling UI.
  action persistAcknowledgement = all {
    isAwaitingPersist(client),
    inFlight == NoFlight,
    account' = account,
    discover' = discover,
    editStarted' = editStarted,
    client' = ClientReady(pendingAckRevision(client)),
    inFlight' = NoFlight,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
    ui' = "synced",
    log' = log.append({ kind: "persistOk", op: "persist" }),
  }

  action stutter = all {
    ui == "synced"
      or (account == AccUnavailable and editStarted)
      or (isSending(client) and inFlight == NoFlight and putAttempts >= MAX_PUT_ATTEMPTS),
    account' = account,
    discover' = discover,
    editStarted' = editStarted,
    client' = client,
    inFlight' = inFlight,
    serverRevision' = serverRevision,
    receipts' = receipts,
    sentOpIds' = sentOpIds,
    putAttempts' = putAttempts,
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
    persistFails,
    retryPersist,
    persistAcknowledgement,
    stutter,
  }

  // --- Safety invariants ------------------------------------------------
  val atMostOnceCommit =
    serverRevision <= 1 and
    receiptCount <= 1

  val receiptConsistency =
    (receiptCount == 0 implies serverRevision == 0) and
    (receiptCount > 0 implies
      serverRevision >= 1 and
      receipts.keys().forall(opId => receipts.get(opId) == serverRevision))

  val noPhantomAck =
    clientAckRevision <= serverRevision and
    pendingAckRevision(client) <= serverRevision and
    (clientAcknowledged implies serverSaved)

  val stableRetryIdentity =
    putAttempts == 0 or (
      sentOpIds == Set(1) and
      match client {
        | ClientSending(opId) => opId == 1
        | ClientAwaitingPersist(ack) => ack.opId == 1
        | ClientPersistFailed(ack) => ack.opId == 1
        | _ => true
      }
    )

  val noPrematureSync =
    (ui == "synced") == (clientAcknowledged and not(pendingOperation))

  val noPutWithoutAccount =
    account != AccUnavailable or putAttempts == 0

  // Bounded recovery readiness (distinct from unconditional liveness):
  // when a PUT has failed or lost its response and no request is in flight,
  // the client stays retryable; when IndexedDB persistence fails, UI reports `unsaved`.
  val boundedRecoveryReady =
    ((isSending(client) and inFlight == NoFlight and putAttempts > 0) implies ui == "retrying") and
    (isPersistFailed(client) implies ui == "unsaved")

  val safety =
    atMostOnceCommit and
    receiptConsistency and
    noPhantomAck and
    stableRetryIdentity and
    noPrematureSync and
    noPutWithoutAccount and
    boundedRecoveryReady

  // --- HTTP / pre-commit fault witness runs -----------------------------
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

  // --- Commit / response-loss / idempotent-replay witness runs ----------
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

  run putRejectThenResponseLostTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(putFailsBeforeCommit("reject"))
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

  // --- IndexedDB receipt persistence failure witness runs ----------------
  run putAckPersistFailedTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(serverCommit)
      .then(acceptReceipt)
      .then(persistFails)
      .expect(
        safety and ui == "unsaved" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and not(clientAcknowledged) and pendingOperation and
        distinctOperationIds == 1 and putAttempts == 1
      )

  run putAckPersistFailedRetryTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(beginPut)
      .then(serverCommit)
      .then(acceptReceipt)
      .then(persistFails)
      .then(retryPersist)
      .then(persistAcknowledgement)
      .expect(
        safety and ui == "synced" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and clientAcknowledged and not(pendingOperation) and
        distinctOperationIds == 1 and putAttempts == 1
      )

  run putResponseLostThenPersistFailedRetryTest =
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
      .then(persistFails)
      .then(retryPersist)
      .then(persistAcknowledgement)
      .expect(
        safety and ui == "synced" and serverSaved and serverRevision == 1 and
        receiptCount == 1 and clientAcknowledged and not(pendingOperation) and
        distinctOperationIds == 1 and putAttempts == 2
      )
}
