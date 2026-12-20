#!/usr/bin/env node
/**
 * Model-check `sync_faults.qnt` and compile its Quint witness traces into
 * committed chaosbringer `FaultPlan` JSON files under `plans/`.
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

// 1) Model-check the nondeterministic state machine against `safety`.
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
    "10",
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
  for (const file of traceFiles) {
    const rawName = file.replace(/\.itf\.json$/, "").replace(/Test$/, "")
    const planName = rawName.replace(/([a-z0-9])([A-Z])/g, "$1-$2").toLowerCase()
    const trace = parseItfJson(readFileSync(join(traceDir, file), "utf8"))
    const plan = compilePlan(trace, {
      name: planName,
      spec: "tests/model/sync_faults.qnt",
      stateVars: ["serverSaved", "receiptCount", "localUsable"],
      callsVars: { put: "putAttempts" },
    })
    plan.spec = "tests/model/sync_faults.qnt"
    plan.expect.unhandledRejection = false
    validatePlan(plan)
    generated.set(`${planName}.plan.json`, `${JSON.stringify(plan, null, 2)}\n`)
  }

  if (checkOnly) {
    const existing = existsSync(plansDir)
      ? readdirSync(plansDir).filter((file) => file.endsWith(".plan.json")).sort()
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
    console.log(`verified ${generated.size} committed plans match sync_faults.qnt with zero drift`)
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
