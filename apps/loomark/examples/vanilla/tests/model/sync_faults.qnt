// Model-driven fault contract for Loomark's authenticated sync lifecycle.
//
// Models the HTTP operations between the Loomark browser client and the
// Cloudflare Worker + D1 sync API:
//   - account  : GET /api/account      (startup account resolution)
//   - discover : GET /api/documents    (initial remote catalog discovery)
//   - put      : PUT /api/documents/*  (durable document save + retry)
//
// `action step` + `val safety` are checked by `quint run --invariant safety`
// across 500 randomized traces before each witness `run` is exported to ITF
// and compiled into a committed chaosbringer FaultPlan (`plans/*.plan.json`).
module sync_faults {
  var accountState: str   // unstarted | fulfilled | unavailable
  var discoverState: str  // unstarted | fulfilled | unavailable
  var putAttempts: int
  var serverSaved: bool
  var receiptCount: int
  var localUsable: bool
  var ui: str             // idle | syncing | synced | local-only
  var unhandled: bool
  var log: List[{ kind: str, op: str }]

  pure val IDEMPOTENT = true
  pure val HANDLES_EVERY_REJECTION = true
  pure val MAX_PUT_ATTEMPTS = 3

  pure def commitReceipt(current: int): int =
    if (IDEMPOTENT and current >= 1) current else current + 1

  action init = all {
    accountState' = "unstarted",
    discoverState' = "unstarted",
    putAttempts' = 0,
    serverSaved' = false,
    receiptCount' = 0,
    localUsable' = false,
    ui' = "idle",
    unhandled' = false,
    log' = List(),
  }

  action accountFulfil = all {
    accountState == "unstarted",
    accountState' = "fulfilled",
    discoverState' = discoverState,
    putAttempts' = putAttempts,
    serverSaved' = serverSaved,
    receiptCount' = receiptCount,
    localUsable' = true,
    ui' = ui,
    unhandled' = unhandled,
    log' = log.append({ kind: "fulfil", op: "account" }),
  }

  action accountUnavailable = all {
    accountState == "unstarted",
    accountState' = "unavailable",
    discoverState' = discoverState,
    putAttempts' = putAttempts,
    serverSaved' = false,
    receiptCount' = 0,
    localUsable' = true,
    ui' = "local-only",
    unhandled' = (unhandled or not(HANDLES_EVERY_REJECTION)),
    log' = log.append({ kind: "status", op: "account" }),
  }

  action discoverFulfil = all {
    accountState == "fulfilled",
    discoverState == "unstarted",
    accountState' = accountState,
    discoverState' = "fulfilled",
    putAttempts' = putAttempts,
    serverSaved' = serverSaved,
    receiptCount' = receiptCount,
    localUsable' = true,
    ui' = ui,
    unhandled' = unhandled,
    log' = log.append({ kind: "fulfil", op: "discover" }),
  }

  action discoverUnavailable = all {
    accountState == "fulfilled",
    discoverState == "unstarted",
    accountState' = accountState,
    discoverState' = "unavailable",
    putAttempts' = putAttempts,
    serverSaved' = serverSaved,
    receiptCount' = receiptCount,
    localUsable' = true,
    ui' = ui,
    unhandled' = (unhandled or not(HANDLES_EVERY_REJECTION)),
    log' = log.append({ kind: "status", op: "discover" }),
  }

  action userTypes = all {
    accountState != "unstarted",
    ui == "idle" or ui == "local-only",
    accountState' = accountState,
    discoverState' = discoverState,
    putAttempts' = putAttempts,
    serverSaved' = serverSaved,
    receiptCount' = receiptCount,
    localUsable' = true,
    ui' = if (accountState == "fulfilled") "syncing" else "local-only",
    unhandled' = unhandled,
    log' = log.append({ kind: "start", op: "-" }),
  }

  action putFault(kind: str): bool = all {
    accountState == "fulfilled",
    ui == "syncing",
    putAttempts < MAX_PUT_ATTEMPTS,
    accountState' = accountState,
    discoverState' = discoverState,
    putAttempts' = putAttempts + 1,
    serverSaved' = serverSaved,
    receiptCount' = receiptCount,
    localUsable' = true,
    ui' = "syncing",
    unhandled' = (unhandled or not(HANDLES_EVERY_REJECTION)),
    log' = log.append({ kind: kind, op: "put" }),
  }

  action putFulfil = all {
    accountState == "fulfilled",
    ui == "syncing",
    putAttempts < MAX_PUT_ATTEMPTS,
    accountState' = accountState,
    discoverState' = discoverState,
    putAttempts' = putAttempts + 1,
    serverSaved' = true,
    receiptCount' = commitReceipt(receiptCount),
    localUsable' = true,
    ui' = "synced",
    unhandled' = unhandled,
    log' = log.append({ kind: "fulfil", op: "put" }),
  }

  action stutter = all {
    ui == "synced" or ui == "local-only" or putAttempts >= MAX_PUT_ATTEMPTS,
    accountState' = accountState,
    discoverState' = discoverState,
    putAttempts' = putAttempts,
    serverSaved' = serverSaved,
    receiptCount' = receiptCount,
    localUsable' = localUsable,
    ui' = ui,
    unhandled' = unhandled,
    log' = log,
  }

  action step = any {
    accountFulfil,
    accountUnavailable,
    discoverFulfil,
    discoverUnavailable,
    userTypes,
    putFault("status"),
    putFault("reject"),
    putFault("abort"),
    putFulfil,
    stutter,
  }

  // --- Safety invariants ------------------------------------------------
  val noDoubleReceipt = receiptCount <= 1
  val noUnhandled = not(unhandled)
  val noPhantomSync = ui != "synced" or serverSaved
  val noPutWithoutAccount = accountState != "unavailable" or putAttempts == 0
  val safety =
    noDoubleReceipt and noUnhandled and noPhantomSync and noPutWithoutAccount

  // --- Deterministic witness runs exported to ITF -----------------------
  run putCleanPassTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(putFulfil)
      .expect(safety and ui == "synced" and serverSaved and receiptCount == 1 and putAttempts == 1)

  run putStatus503RetryTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(putFault("status"))
      .then(putFulfil)
      .expect(safety and ui == "synced" and serverSaved and receiptCount == 1 and putAttempts == 2)

  run putDouble503RetryTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(putFault("status"))
      .then(putFault("status"))
      .then(putFulfil)
      .expect(safety and ui == "synced" and serverSaved and receiptCount == 1 and putAttempts == 3)

  run putRejectRetryTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(putFault("reject"))
      .then(putFulfil)
      .expect(safety and ui == "synced" and serverSaved and receiptCount == 1 and putAttempts == 2)

  run putAbortRetryTest =
    init
      .then(accountFulfil)
      .then(discoverFulfil)
      .then(userTypes)
      .then(putFault("abort"))
      .then(putFulfil)
      .expect(safety and ui == "synced" and serverSaved and receiptCount == 1 and putAttempts == 2)

  run discover503ThenPutOkTest =
    init
      .then(accountFulfil)
      .then(discoverUnavailable)
      .then(userTypes)
      .then(putFulfil)
      .expect(safety and ui == "synced" and serverSaved and receiptCount == 1 and putAttempts == 1)

  run account503LocalOnlyTest =
    init
      .then(accountUnavailable)
      .then(userTypes)
      .expect(safety and ui == "local-only" and not(serverSaved) and receiptCount == 0 and putAttempts == 0)
}
