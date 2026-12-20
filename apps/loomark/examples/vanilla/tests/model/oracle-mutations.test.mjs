/**
 * Browser-free regression tests verifying that the committed Quint-derived
 * FaultPlans + chaosbringer's `evaluatePlanOracle` reject protocol bugs
 * across commit, receipt replay, acknowledgement, and persistence boundaries.
 */
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { describe, it } from "node:test"
import { fileURLToPath } from "node:url"
import { evaluatePlanOracle, validatePlan } from "chaosbringer"

const plansDir = join(dirname(fileURLToPath(import.meta.url)), "plans")

function loadPlan(name) {
  const plan = JSON.parse(readFileSync(join(plansDir, `${name}.plan.json`), "utf8"))
  validatePlan(plan)
  return plan
}

function runOracle(planName, { ui, state, uiInvariantFailures = [] }) {
  const plan = loadPlan(planName)
  return evaluatePlanOracle({
    plan,
    observed: {
      ui,
      state,
      unhandledRejection: false,
      fired: {},
      matched: { account: 1, discover: 1, put: plan.expect.calls?.put ?? 0 },
    },
    uiInvariantFailures,
    expectedInjections: new Map(),
    expectedObservations: new Map(),
    hasUiProbe: true,
    hasStateProbe: true,
    settleMs: 1_200,
    quiescenceMs: 500,
  })
}

const syncedState = {
  serverSaved: true,
  serverRevision: 1,
  receiptCount: 1,
  clientAckRevision: 1,
  clientAcknowledged: true,
  pendingOperation: false,
  distinctOperationIds: 1,
}

const unackedCommittedState = {
  serverSaved: true,
  serverRevision: 1,
  receiptCount: 1,
  clientAckRevision: 0,
  clientAcknowledged: false,
  pendingOperation: true,
  distinctOperationIds: 1,
}

describe("Quint FaultPlan oracle mutation guards", () => {
  it("accepts clean observations for synced and unacknowledged-commit plans", () => {
    assert.deepEqual(runOracle("put-clean-pass", { ui: "synced", state: syncedState }), [])
    assert.deepEqual(runOracle("put-commit-response-lost", { ui: "retrying", state: unackedCommittedState }), [])
    assert.deepEqual(runOracle("put-commit-response-lost-retry", { ui: "synced", state: syncedState }), [])
    assert.deepEqual(runOracle("put-reject-then-response-lost", { ui: "synced", state: syncedState }), [])
  })

  it("rejects revision increment on same-operationId retry", () => {
    const mismatches = runOracle("put-commit-response-lost-retry", {
      ui: "synced",
      state: { ...syncedState, serverRevision: 2, clientAckRevision: 2 },
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("serverRevision")))
  })

  it("rejects marking an unacknowledged save as synced", () => {
    const mismatches = runOracle("put-commit-response-lost", {
      ui: "synced",
      state: unackedCommittedState,
    })
    assert.ok(mismatches.some((m) => m.field === "ui"))
  })

  it("rejects rotating operationId on retry", () => {
    const mismatches = runOracle("put-commit-response-lost-retry", {
      ui: "synced",
      state: { ...syncedState, distinctOperationIds: 2, receiptCount: 2 },
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("distinctOperationIds")))
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("receiptCount")))
  })

  it("rejects replica remaining in Sending after acknowledgement", () => {
    const mismatches = runOracle("put-commit-response-lost-retry", {
      ui: "synced",
      state: { ...syncedState, pendingOperation: true, clientAcknowledged: false },
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("pendingOperation")))
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("clientAcknowledged")))
  })

  it("rejects missing baseline revision update after acknowledgement", () => {
    const mismatches = runOracle("put-commit-response-lost-retry", {
      ui: "synced",
      state: { ...syncedState, clientAckRevision: 0, clientAcknowledged: false },
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("clientAckRevision")))
  })

  it("rejects partial text loss on server or local storage", () => {
    const mismatches = runOracle("put-clean-pass", {
      ui: "synced",
      state: { ...syncedState, serverSaved: false },
      uiInvariantFailures: [{ key: "*", message: "local replica storage does not contain exact typedText" }],
    })
    assert.ok(mismatches.some((m) => m.field === "state" && m.detail.includes("serverSaved")))
    assert.ok(mismatches.some((m) => m.field === "uiInvariant"))
  })
})
