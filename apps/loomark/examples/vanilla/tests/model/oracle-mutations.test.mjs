/**
 * Browser-free end-to-end probe + oracle mutation tests.
 *
 * Feeds real `sync_codec.mbt`-encoded IndexedDB replica payloads, D1 snapshots,
 * and full wire PUT requests (`ObservedPut[]`) through the exact shared
 * `decodeStoredReplica` -> `projectSyncState` -> `evaluatePlanOracle` pipeline
 * used by Playwright.
 */
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { describe, it } from "node:test"
import { fileURLToPath } from "node:url"
import { evaluatePlanOracle, validatePlan } from "chaosbringer"
import { expectedReplicaKey, projectSyncState } from "./sync-probe.mjs"

const plansDir = join(dirname(fileURLToPath(import.meta.url)), "plans")
const ACCOUNT_ID = "11111111-1111-4111-8111-111111111111"
const DOC_ID = "doc-alpha"
const OP_ID = "op-0001"
const CHANGED_AT = 1000
const TYPED_TEXT = "# Model-driven sync proof\nVerified by Quint + chaosbringer\n"

function loadPlan(name) {
  const plan = JSON.parse(readFileSync(join(plansDir, `${name}.plan.json`), "utf8"))
  validatePlan(plan)
  return plan
}

function makePut(overrides = {}) {
  return {
    documentId: DOC_ID,
    operationId: OP_ID,
    baseRevision: 0,
    text: TYPED_TEXT,
    changedAt: CHANGED_AT,
    ...overrides,
  }
}

/** Encodes a replica record in the exact MoonBit `#derive(ToJson, FromJson)` `StoredDoc::Synced` format. */
function encodeReplicaRecord({
  storageKey,
  accountId = ACCOUNT_ID,
  documentId = DOC_ID,
  currentText = TYPED_TEXT,
  baseline = { kind: "missing" },
  phase = { kind: "ready" },
  misplacedStateOperation,
}) {
  const encodeContent = (op) => {
    if (op.kind === "delete") return "Delete"
    if (op.kind === "save") {
      const changedAt = "changed_at" in op ? op.changed_at : CHANGED_AT
      return ["Save", op.text, changedAt]
    }
    return op.kind
  }
  const encodeOp = (op) => ({
    ...(op.operation_id !== undefined ? { id: op.operation_id } : {}),
    ...(op.base_revision !== undefined ? { base_revision: op.base_revision } : {}),
    ...(op.kind !== undefined ? { content: encodeContent(op) } : {}),
  })

  let encodedBaseline = undefined
  if (baseline !== null) {
    if (baseline.kind === "missing") {
      encodedBaseline = "Missing"
    } else if (baseline.kind === "present") {
      encodedBaseline = ["Present", baseline.revision, baseline.text, baseline.changed_at ?? CHANGED_AT]
    } else {
      encodedBaseline = baseline.kind
    }
  }

  const replica = {
    account: accountId,
    ...(encodedBaseline !== undefined ? { baseline: encodedBaseline } : {}),
    ...(phase.operation !== undefined ? { pending: encodeOp(phase.operation) } : {}),
  }

  const body = {
    id: documentId,
    text: currentText,
    changed_at: CHANGED_AT,
    deleting: false,
    replica,
    ...(misplacedStateOperation !== undefined ? { operation: encodeOp(misplacedStateOperation) } : {}),
  }
  const key = storageKey ?? expectedReplicaKey(accountId, documentId)
  return { key, value: JSON.stringify(["Synced", body]) }
}

function evaluateScenario(planName, { ui, observedPuts, d1, records, matchedPut }) {
  const plan = loadPlan(planName)
  const expectedNetworkPutCount = plan.schedule.filter(
    (step) => step.rule === "put" && (step.outcome === "pass" || step.outcome === "status"),
  ).length

  let state
  let probeError
  try {
    state = projectSyncState({
      planName: plan.name,
      typedText: TYPED_TEXT,
      expectedNetworkPutCount,
      observedPuts,
      d1,
      records,
    })
  } catch (err) {
    probeError = err instanceof Error ? err.message : String(err)
  }

  return evaluatePlanOracle({
    plan,
    observed: {
      ui,
      state,
      probeError,
      unhandledRejection: false,
      fired: {},
      matched: { account: 1, discover: 1, put: matchedPut ?? (plan.expect.calls?.put ?? 0) },
    },
    expectedInjections: new Map(),
    expectedObservations: new Map(),
    hasUiProbe: true,
    hasStateProbe: true,
    settleMs: 1_200,
    quiescenceMs: 500,
  })
}

const cleanSyncedD1 = {
  accountId: ACCOUNT_ID,
  documents: [{ id: DOC_ID, revision: 1, text: TYPED_TEXT }],
  receipts: [{ operationId: OP_ID, documentId: DOC_ID, revision: 1 }],
}

const cleanReadyReplica = encodeReplicaRecord({
  baseline: { kind: "present", revision: 1, text: TYPED_TEXT },
  phase: { kind: "ready" },
})

const cleanSendingReplica = encodeReplicaRecord({
  baseline: { kind: "missing" },
  phase: {
    kind: "sending",
    operation: { kind: "save", operation_id: OP_ID, base_revision: 0, text: TYPED_TEXT, changed_at: CHANGED_AT },
  },
})

describe("End-to-end sync-probe + FaultPlan oracle mutation guards", () => {
  it("accepts clean encoded observations for lost-response and synced plans", () => {
    assert.deepEqual(
      evaluateScenario("put-commit-response-lost", {
        ui: "retrying",
        observedPuts: [makePut()],
        d1: cleanSyncedD1,
        records: [cleanSendingReplica],
      }),
      [],
    )
    assert.deepEqual(
      evaluateScenario("put-commit-response-lost-retry", {
        ui: "synced",
        observedPuts: [makePut(), makePut()],
        d1: cleanSyncedD1,
        records: [cleanReadyReplica],
      }),
      [],
    )
    assert.deepEqual(
      evaluateScenario("put-clean-pass", {
        ui: "synced",
        observedPuts: [makePut()],
        d1: cleanSyncedD1,
        records: [cleanReadyReplica],
      }),
      [],
    )
    assert.deepEqual(
      evaluateScenario("put-reject-then-response-lost", {
        ui: "synced",
        observedPuts: [makePut(), makePut()],
        d1: cleanSyncedD1,
        records: [cleanReadyReplica],
      }),
      [],
    )
    assert.deepEqual(
      evaluateScenario("put-ack-persist-failed", {
        ui: "unsaved",
        observedPuts: [makePut()],
        d1: cleanSyncedD1,
        records: [cleanSendingReplica],
      }),
      [],
    )
    assert.deepEqual(
      evaluateScenario("put-ack-persist-failed-retry", {
        ui: "synced",
        observedPuts: [makePut()],
        d1: cleanSyncedD1,
        records: [cleanReadyReplica],
      }),
      [],
    )
    assert.deepEqual(
      evaluateScenario("put-response-lost-then-persist-failed-retry", {
        ui: "synced",
        observedPuts: [makePut(), makePut()],
        d1: cleanSyncedD1,
        records: [cleanReadyReplica],
      }),
      [],
    )
  })

  it("rejects revision increment on same-operationId retry", () => {
    const mismatches = evaluateScenario("put-commit-response-lost-retry", {
      ui: "synced",
      observedPuts: [makePut(), makePut()],
      d1: {
        accountId: ACCOUNT_ID,
        documents: [{ id: DOC_ID, revision: 2, text: TYPED_TEXT }],
        receipts: [{ operationId: OP_ID, documentId: DOC_ID, revision: 2 }],
      },
      records: [
        encodeReplicaRecord({
          baseline: { kind: "present", revision: 2, text: TYPED_TEXT },
          phase: { kind: "ready" },
        }),
      ],
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("serverRevision")))
  })

  it("rejects marking an unacknowledged save as synced", () => {
    const mismatches = evaluateScenario("put-commit-response-lost", {
      ui: "synced",
      observedPuts: [makePut()],
      d1: cleanSyncedD1,
      records: [cleanSendingReplica],
    })
    assert.ok(mismatches.some((m) => m.field === "ui"))
  })

  it("rejects rotating operationId on retry", () => {
    const mismatches = evaluateScenario("put-commit-response-lost-retry", {
      ui: "synced",
      observedPuts: [makePut(), makePut({ operationId: "op-0002" })],
      d1: {
        accountId: ACCOUNT_ID,
        documents: [{ id: DOC_ID, revision: 1, text: TYPED_TEXT }],
        receipts: [
          { operationId: OP_ID, documentId: DOC_ID, revision: 1 },
          { operationId: "op-0002", documentId: DOC_ID, revision: 1 },
        ],
      },
      records: [cleanReadyReplica],
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("distinctOperationIds")))
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("receiptCount")))
  })

  it("rejects replica remaining in Sending after acknowledgement", () => {
    const mismatches = evaluateScenario("put-commit-response-lost-retry", {
      ui: "synced",
      observedPuts: [makePut(), makePut()],
      d1: cleanSyncedD1,
      records: [cleanSendingReplica],
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("pendingOperation")))
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("clientAcknowledged")))
  })

  it("rejects missing baseline revision update after acknowledgement", () => {
    const mismatches = evaluateScenario("put-commit-response-lost-retry", {
      ui: "synced",
      observedPuts: [makePut(), makePut()],
      d1: cleanSyncedD1,
      records: [
        encodeReplicaRecord({
          baseline: { kind: "missing" },
          phase: { kind: "ready" },
        }),
      ],
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("clientAckRevision")))
  })

  it("rejects partial text loss (heading only) in D1", () => {
    const mismatches = evaluateScenario("put-clean-pass", {
      ui: "synced",
      observedPuts: [makePut()],
      d1: {
        accountId: ACCOUNT_ID,
        documents: [{ id: DOC_ID, revision: 1, text: "# Model-driven sync proof\n" }],
        receipts: [{ operationId: OP_ID, documentId: DOC_ID, revision: 1 }],
      },
      records: [cleanReadyReplica],
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("serverSaved")))
  })

  it("rejects Sending replica with missing pending operationId (P1)", () => {
    const mismatches = evaluateScenario("put-commit-response-lost", {
      ui: "retrying",
      observedPuts: [makePut()],
      d1: cleanSyncedD1,
      records: [
        encodeReplicaRecord({
          baseline: { kind: "missing" },
          phase: {
            kind: "sending",
            operation: { kind: "save", base_revision: 0, text: TYPED_TEXT },
          },
        }),
      ],
    })
    assert.ok(mismatches.some((m) => m.field === "probeError" && m.detail.includes("Malformed replica record")))
  })

  it("rejects Sending replica with missing operation object (P1)", () => {
    const mismatches = evaluateScenario("put-commit-response-lost", {
      ui: "retrying",
      observedPuts: [makePut()],
      d1: cleanSyncedD1,
      records: [
        encodeReplicaRecord({
          baseline: { kind: "missing" },
          phase: { kind: "sending" },
        }),
      ],
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("pendingOperation=true")))
  })

  it("rejects Sending replica whose pending operation text mutated (P1)", () => {
    const mismatches = evaluateScenario("put-commit-response-lost", {
      ui: "retrying",
      observedPuts: [makePut()],
      d1: cleanSyncedD1,
      records: [
        encodeReplicaRecord({
          baseline: { kind: "missing" },
          phase: {
            kind: "sending",
            operation: { kind: "save", operation_id: OP_ID, base_revision: 0, text: "# Corrupted retry payload\n" },
          },
        }),
      ],
    })
    assert.ok(mismatches.some((m) => m.field === "probeError" && m.detail.includes("pending operation text")))
  })

  it("rejects D1 document/receipt saved under a different documentId than PUT and IndexedDB (P2)", () => {
    const mismatches = evaluateScenario("put-commit-response-lost-retry", {
      ui: "synced",
      observedPuts: [makePut(), makePut()],
      d1: {
        accountId: ACCOUNT_ID,
        documents: [{ id: "doc-beta", revision: 1, text: TYPED_TEXT }],
        receipts: [{ operationId: OP_ID, documentId: "doc-beta", revision: 1 }],
      },
      records: [cleanReadyReplica],
    })
    assert.ok(mismatches.some((m) => m.field === "probeError" && m.detail.includes("does not match PUT document id")))
  })

  it("rejects IndexedDB replica whose storage key disagrees with header identity (P2)", () => {
    const mismatches = evaluateScenario("put-commit-response-lost-retry", {
      ui: "synced",
      observedPuts: [makePut(), makePut()],
      d1: cleanSyncedD1,
      records: [
        encodeReplicaRecord({
          storageKey: expectedReplicaKey(ACCOUNT_ID, "doc-wrong-key"),
          baseline: { kind: "present", revision: 1, text: TYPED_TEXT },
          phase: { kind: "ready" },
        }),
      ],
    })
    assert.ok(mismatches.some((m) => m.field === "probeError" && m.detail.includes("does not match header identity")))
  })

  it("rejects Ready replica whose baseline text is stale despite revision=1 (P2)", () => {
    const mismatches = evaluateScenario("put-commit-response-lost-retry", {
      ui: "synced",
      observedPuts: [makePut(), makePut()],
      d1: cleanSyncedD1,
      records: [
        encodeReplicaRecord({
          currentText: TYPED_TEXT,
          baseline: { kind: "present", revision: 1, text: "# Welcome to Loomark\nOld text\n" },
          phase: { kind: "ready" },
        }),
      ],
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("clientAcknowledged")))
  })

  it("rejects Sending replica with missing operation.changed_at (P2)", () => {
    const mismatches = evaluateScenario("put-commit-response-lost", {
      ui: "retrying",
      observedPuts: [makePut()],
      d1: cleanSyncedD1,
      records: [
        encodeReplicaRecord({
          baseline: { kind: "missing" },
          phase: {
            kind: "sending",
            operation: {
              kind: "save",
              operation_id: OP_ID,
              base_revision: 0,
              text: TYPED_TEXT,
              changed_at: undefined,
            },
          },
        }),
      ],
    })
    assert.ok(mismatches.some((m) => m.field === "probeError" && m.detail.includes("Malformed replica record")))
  })

  it("rejects Sending replica whose pending changed_at diverges from wire PUT (P2)", () => {
    const mismatches = evaluateScenario("put-commit-response-lost", {
      ui: "retrying",
      observedPuts: [makePut({ changedAt: 1000 })],
      d1: cleanSyncedD1,
      records: [
        encodeReplicaRecord({
          baseline: { kind: "missing" },
          phase: {
            kind: "sending",
            operation: {
              kind: "save",
              operation_id: OP_ID,
              base_revision: 0,
              text: TYPED_TEXT,
              changed_at: 1001,
            },
          },
        }),
      ],
    })
    assert.ok(mismatches.some((m) => m.field === "probeError" && m.detail.includes("does not match wire PUT changedAt")))
  })

  it("rejects Sending replica with missing baseline field (P2)", () => {
    const mismatches = evaluateScenario("put-commit-response-lost", {
      ui: "retrying",
      observedPuts: [makePut()],
      d1: cleanSyncedD1,
      records: [
        encodeReplicaRecord({
          baseline: null,
          phase: {
            kind: "sending",
            operation: { kind: "save", operation_id: OP_ID, base_revision: 0, text: TYPED_TEXT },
          },
        }),
      ],
    })
    assert.ok(mismatches.some((m) => m.field === "probeError" && m.detail.includes("Malformed replica record")))
  })

  it("rejects replica with pending operation misplaced on state instead of state.phase (P2)", () => {
    const mismatches = evaluateScenario("put-commit-response-lost", {
      ui: "retrying",
      observedPuts: [makePut()],
      d1: cleanSyncedD1,
      records: [
        encodeReplicaRecord({
          baseline: { kind: "missing" },
          phase: { kind: "sending" },
          misplacedStateOperation: { kind: "save", operation_id: OP_ID, base_revision: 0, text: TYPED_TEXT },
        }),
      ],
    })
    assert.ok(mismatches.some((m) => m.field === "probeError" && m.detail.includes("Malformed replica record")))
  })

  it("rejects retry PUT whose documentId changes mid-retry (B -> A) (P2)", () => {
    const mismatches = evaluateScenario("put-status503-retry", {
      ui: "synced",
      observedPuts: [makePut({ documentId: "doc-beta" }), makePut({ documentId: DOC_ID })],
      d1: cleanSyncedD1,
      records: [cleanReadyReplica],
    })
    assert.ok(
      mismatches.some((m) => m.field === "probeError" && m.detail.includes("does not match initial PUT documentId")),
    )
  })

  it("rejects retry PUT whose changedAt changes mid-retry (1000 -> 1001) (P2)", () => {
    const mismatches = evaluateScenario("put-commit-response-lost-retry", {
      ui: "synced",
      observedPuts: [makePut({ changedAt: 1000 }), makePut({ changedAt: 1001 })],
      d1: cleanSyncedD1,
      records: [cleanReadyReplica],
    })
    assert.ok(
      mismatches.some((m) => m.field === "probeError" && m.detail.includes("does not match initial PUT changedAt")),
    )
  })

  it("rejects claiming synced when IndexedDB receipt persistence failed", () => {
    const mismatches = evaluateScenario("put-ack-persist-failed", {
      ui: "synced",
      observedPuts: [makePut()],
      d1: cleanSyncedD1,
      records: [cleanSendingReplica],
    })
    assert.ok(mismatches.some((m) => m.field === "ui"))
  })

  it("rejects extra PUT call on IndexedDB persistence retry", () => {
    const mismatches = evaluateScenario("put-ack-persist-failed-retry", {
      ui: "synced",
      observedPuts: [makePut(), makePut()],
      matchedPut: 2,
      d1: cleanSyncedD1,
      records: [cleanReadyReplica],
    })
    assert.ok(mismatches.some((m) => m.field === "amplification" && m.detail.includes("put")))
  })

  it("rejects lost Sending replica after IndexedDB receipt persistence failure", () => {
    const mismatches = evaluateScenario("put-ack-persist-failed", {
      ui: "unsaved",
      observedPuts: [makePut()],
      d1: cleanSyncedD1,
      records: [
        encodeReplicaRecord({
          baseline: { kind: "missing" },
          phase: { kind: "ready" },
        }),
      ],
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("pendingOperation")))
  })
})
