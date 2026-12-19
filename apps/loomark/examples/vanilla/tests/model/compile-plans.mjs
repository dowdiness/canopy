#!/usr/bin/env node
/**
 * Compile Quint witness traces from `sync_faults.qnt` into committed
 * chaosbringer `FaultPlan` JSON files under `plans/`.
 *
 * Uses the repository's pinned Quint 0.32.0 installation
 * (`tools/verification/sync_session/node_modules/.bin/quint`) so no JVM or
 * external model checker is required.
 */
import { execFileSync } from "node:child_process"
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { compilePlan, parseItfJson, validatePlan } from "chaosbringer"

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, "../../../../../..")
const quintBin =
  process.env.QUINT_BIN ??
  join(repoRoot, "tools/verification/sync_session/node_modules/.bin/quint")
const plansDir = join(here, "plans")

const traceDir = mkdtempSync(join(tmpdir(), "loomark-chaos-itf-"))
try {
  execFileSync(
    quintBin,
    ["test", "sync_faults.qnt", "--backend", "typescript", "--out-itf", join(traceDir, "{test}.itf.json")],
    { cwd: here, stdio: "inherit" },
  )

  rmSync(plansDir, { recursive: true, force: true })
  mkdirSync(plansDir, { recursive: true })

  const traceFiles = readdirSync(traceDir)
    .filter((file) => file.endsWith(".itf.json"))
    .sort()

  if (traceFiles.length === 0) {
    throw new Error("Quint produced no ITF witness traces")
  }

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
    validatePlan(plan)
    writeFileSync(join(plansDir, `${planName}.plan.json`), `${JSON.stringify(plan, null, 2)}\n`, "utf8")
    console.log(`compiled ${planName}.plan.json (${plan.schedule.length} steps)`)
  }
} finally {
  rmSync(traceDir, { recursive: true, force: true })
}
