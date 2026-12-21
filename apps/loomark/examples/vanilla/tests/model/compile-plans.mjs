#!/usr/bin/env node
/**
 * Model-check `sync_faults.qnt` and compile its Quint witness traces into
 * committed chaosbringer `FaultPlan` JSON files + derived Worker post-commit
 * response-loss schedules and browser IndexedDB persistence schedules under `plans/`.
 *
 * Modes:
 *   node tests/model/compile-plans.mjs          # verify + regenerate plans/
 *   node tests/model/compile-plans.mjs --check  # verify + fail on any drift
 */
import { execFileSync } from "node:child_process"
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { compilePlan, parseItfJson, validatePlan } from "chaosbringer"

const checkOnly = process.argv.includes("--check")
const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, "../../../../../..")
const quintBin =
  process.env.QUINT_BIN ??
  join(repoRoot, "tools/verification/sync_session/node_modules/.bin/quint")
const plansDir = join(here, "plans")
const WORKER_SCHEDULES_FILE = "worker-schedules.json"
const PERSIST_SCHEDULES_FILE = "persist-schedules.json"
const AUX_FILES = new Set([WORKER_SCHEDULES_FILE, PERSIST_SCHEDULES_FILE])

function decodeClientState(client) {
  if (!client || typeof client !== "object" || typeof client.tag !== "string") {
    throw new Error(`Unexpected Quint ClientState in ITF trace: ${JSON.stringify(client)}`)
  }
  switch (client.tag) {
    case "ClientReady":
      return { clientAckRevision: Number(client.value), pendingOperation: false }
    case "ClientSending":
    case "ClientAwaitingPersist":
    case "ClientPersistFailed":
      return { clientAckRevision: 0, pendingOperation: true }
    case "ClientIdle":
      return { clientAckRevision: 0, pendingOperation: false }
    default:
      throw new Error(`Unknown Quint ClientState tag: ${client.tag}`)
  }
}

// 1) Model-check the nondeterministic state machine against `safety`.
//    `max-steps 24` covers 3-attempt commit/response-loss recovery plus persistence retries.
execFileSync(
  quintBin,
  [
    "run",
    "sync_faults.qnt",
    "--backend",
    "typescript",
    "--seed",
    "0x032",
    "--invariant",
    "safety",
    "--max-steps",
    "24",
    "--max-samples",
    "500",
  ],
  { cwd: here, stdio: "inherit" },
)

// 2) Export deterministic ITF witness traces and compile them to FaultPlans.
const traceDir = mkdtempSync(join(tmpdir(), "loomark-chaos-itf-"))
try {
  execFileSync(
    quintBin,
    ["test", "sync_faults.qnt", "--backend", "typescript", "--out-itf", join(traceDir, "{test}.itf.json")],
    { cwd: here, stdio: "inherit" },
  )

  const traceFiles = readdirSync(traceDir)
    .filter((file) => file.endsWith(".itf.json"))
    .sort()

  if (traceFiles.length === 0) {
    throw new Error("Quint produced no ITF witness traces")
  }

  const generated = new Map()
  const workerSchedules = {}
  const persistSchedules = {}

  for (const file of traceFiles) {
    const rawName = file.replace(/\.itf\.json$/, "").replace(/Test$/, "")
    const planName = rawName.replace(/([a-z0-9])([A-Z])/g, "$1-$2").toLowerCase()
    const trace = parseItfJson(readFileSync(join(traceDir, file), "utf8"))
    const last = trace.states.at(-1)
    if (!last) {
      throw new Error(`ITF trace for ${planName} has no states`)
    }

    const plan = compilePlan(trace, {
      name: planName,
      spec: "tests/model/sync_faults.qnt",
      actionOutcomes: { loseResponse: "pass" },
      ignoreActions: ["init", "start", "stutter", "noop", "unchanged", "persistFail", "persistOk"],
      stateVars: ["serverRevision"],
      callsVars: { put: "putAttempts" },
    })

    const { clientAckRevision, pendingOperation } = decodeClientState(last.vars.client)
    const serverRevision = Number(last.vars.serverRevision)
    const receipts = last.vars.receipts
    const sentOpIds = last.vars.sentOpIds
    const receiptCount =
      receipts && typeof receipts === "object" && !Array.isArray(receipts)
        ? Object.keys(receipts).length
        : 0
    const distinctOperationIds = Array.isArray(sentOpIds) ? sentOpIds.length : 0

    plan.spec = "tests/model/sync_faults.qnt"
    plan.expect.unhandledRejection = false
    plan.expect.state = {
      ...plan.expect.state,
      serverSaved: serverRevision > 0,
      receiptCount,
      clientAckRevision,
      clientAcknowledged: clientAckRevision > 0,
      pendingOperation,
      distinctOperationIds,
    }
    validatePlan(plan)
    generated.set(`${planName}.plan.json`, `${JSON.stringify(plan, null, 2)}\n`)

    const log = Array.isArray(last.vars.log) ? last.vars.log : []

    // Derive server-side post-commit response-loss decisions directly from the Quint log.
    // Pre-commit failures (`status`, `reject`, `abort`) are intercepted before the Worker,
    // so only `loseResponse` and `fulfil` PUT events reach the Worker.
    const serverPutDecisions = log
      .filter((entry) => entry && entry.op === "put" && (entry.kind === "loseResponse" || entry.kind === "fulfil"))
      .map((entry) => (entry.kind === "loseResponse" ? "lose-response" : "pass"))
    if (serverPutDecisions.includes("lose-response")) {
      workerSchedules[planName] = serverPutDecisions
    }

    // Derive browser-side IndexedDB receipt-persistence schedules directly from the Quint log.
    const persistDecisions = log
      .filter((entry) => entry && entry.op === "persist" && (entry.kind === "persistFail" || entry.kind === "persistOk"))
      .map((entry) => (entry.kind === "persistFail" ? "fail" : "pass"))
    if (persistDecisions.includes("fail")) {
      persistSchedules[planName] = persistDecisions
    }
  }

  const sortObject = (obj) =>
    Object.fromEntries(Object.entries(obj).sort(([a], [b]) => a.localeCompare(b)))

  generated.set(WORKER_SCHEDULES_FILE, `${JSON.stringify(sortObject(workerSchedules), null, 2)}\n`)
  generated.set(PERSIST_SCHEDULES_FILE, `${JSON.stringify(sortObject(persistSchedules), null, 2)}\n`)

  if (checkOnly) {
    const existing = existsSync(plansDir)
      ? readdirSync(plansDir)
          .filter((file) => file.endsWith(".plan.json") || AUX_FILES.has(file))
          .sort()
      : []
    const expected = [...generated.keys()].sort()
    if (JSON.stringify(existing) !== JSON.stringify(expected)) {
      throw new Error(`Plan file set drift: committed=${JSON.stringify(existing)} generated=${JSON.stringify(expected)}`)
    }
    for (const [filename, content] of generated) {
      const committed = readFileSync(join(plansDir, filename), "utf8")
      if (committed !== content) {
        throw new Error(`Plan content drift in ${filename}; run \`npm run test:model:compile\``)
      }
    }
    console.log(
      `verified ${generated.size - AUX_FILES.size} committed plans + ${WORKER_SCHEDULES_FILE} + ${PERSIST_SCHEDULES_FILE} match sync_faults.qnt with zero drift`,
    )
  } else {
    rmSync(plansDir, { recursive: true, force: true })
    mkdirSync(plansDir, { recursive: true })
    for (const [filename, content] of generated) {
      writeFileSync(join(plansDir, filename), content, "utf8")
      console.log(`compiled ${filename}`)
    }
  }
} finally {
  rmSync(traceDir, { recursive: true, force: true })
}
