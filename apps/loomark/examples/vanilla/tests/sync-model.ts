import { expect, test } from "@playwright/test"
import {
  aggregateCoverage,
  formatModelCoverage,
  modelRunPassed,
  runPlan,
  validatePlan,
  type FaultPlan,
  type PlanRunResult,
} from "chaosbringer"
import { existsSync, readdirSync, readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"
import {
  BASE_SAFETY_INVARIANTS,
  ORIGIN,
  captureMutationOperationIds,
  checkInvariants,
  openActions,
  openWelcomeFromIndex,
  readStoredDocumentTexts,
  readStoredReplicas,
} from "./sync-harness"

const here = dirname(fileURLToPath(import.meta.url))

type WorkerMutationDecision = "pass" | "lose-response"

interface WorkerStateSnapshot {
  accountId: string
  documentCount: number
  receiptCount: number
  texts: string[]
  documents: Array<{ id: string; revision: number; text: string }>
  receipts: Array<{ operationId: string; documentId: string; revision: number }>
}

interface WorkerScheduleStatus {
  scheduled: number
  consumed: number
  lostCount: number
  remaining: number
}

export function registerSyncModelTests(): void {
  test("model-driven fault coverage replays all Quint-derived sync plans", async () => {
    test.setTimeout(300_000)
    const plansDir = join(here, "model", "plans")
    const plans: FaultPlan[] = readdirSync(plansDir)
      .filter(file => file.endsWith(".plan.json"))
      .sort()
      .map(file => {
        const plan = JSON.parse(readFileSync(join(plansDir, file), "utf8")) as FaultPlan
        validatePlan(plan)
        return plan
      })
    expect(plans.length).toBeGreaterThan(0)

    const workerSchedulesPath = join(plansDir, "worker-schedules.json")
    const workerSchedules: Record<string, WorkerMutationDecision[]> = existsSync(workerSchedulesPath)
      ? (JSON.parse(readFileSync(workerSchedulesPath, "utf8")) as Record<string, WorkerMutationDecision[]>)
      : {}

    const typedText = "# Model-driven sync proof\nVerified by Quint + chaosbringer\n"
    const results: PlanRunResult[] = []

    for (const plan of plans) {
      // 1) Reset D1 + Worker fault state before arming this plan's post-commit schedule,
      //    so `/__e2e__/enter?account=primary` (without reset=1) preserves the armed schedule.
      const resetRes = await fetch(`${ORIGIN}/__e2e__/session`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ account: "primary", reset: true }),
      })
      expect(resetRes.status).toBe(200)

      const workerDecisions = workerSchedules[plan.name] ?? []
      const expectedLostCount = workerDecisions.filter(d => d === "lose-response").length
      if (workerDecisions.length > 0) {
        const scheduleRes = await fetch(`${ORIGIN}/__e2e__/mutation-response-schedule`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ decisions: workerDecisions }),
        })
        expect(scheduleRes.status).toBe(200)
      }

      // Derive exact retry click count from the Quint model's planned PUT attempts (no hardcoding).
      const plannedPutCalls = plan.expect.calls?.put ?? 0
      const retryClicks = Math.max(0, plannedPutCalls - 1)
      const observedOperationIds: string[] = []
      let observedDocumentId: string | undefined

      const result = await runPlan(plan, {
        baseUrl: `${ORIGIN}/__e2e__/enter?account=primary`,
        statusCode: 503,
        settleMs: 1_200,
        quiescenceMs: 500,
        asyncDrainCapMs: 1_500,
        rules: {
          account: { urlPattern: /\/api\/account(\?|$)/, methods: ["GET"] },
          discover: { urlPattern: /\/api\/documents(\?|$)/, methods: ["GET"] },
          put: { urlPattern: /\/api\/documents\/[^/?]+(\?|$)/, methods: ["PUT"] },
        },
        action: async (page) => {
          // Pure UI driver — never peeks at D1 or backend state.
          captureMutationOperationIds(page, observedOperationIds, { method: "PUT" })
          page.on("request", request => {
            if (request.method() === "PUT" && request.url().startsWith(`${ORIGIN}/api/documents/`)) {
              observedDocumentId = new URL(request.url()).pathname.slice("/api/documents/".length)
            }
          })

          await openWelcomeFromIndex(page)
          const editor = page.locator("#loomark-editor:not([inert]) #loomark-text")
          await editor.fill(typedText)
          await expect(editor).toHaveValue(typedText)

          await openActions(page)
          const menu = page.locator("#loomark-more-actions-content")
          const syncButton = menu.getByRole("button", { name: "Sync", exact: true })
          const canSync = await syncButton.waitFor({ state: "visible", timeout: 2_000 }).then(() => true, () => false)
          if (!canSync) return

          await syncButton.click()
          const retry = page.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })
          for (let attempt = 0; attempt < retryClicks; attempt += 1) {
            const retryAppeared = await retry.waitFor({ state: "visible", timeout: 2_000 }).then(() => true, () => false)
            if (!retryAppeared) break
            await retry.click()
            await retry.waitFor({ state: "hidden", timeout: 800 }).then(() => undefined, () => undefined)
          }
        },
        uiProbe: async (page) => {
          // Pure DOM probe — never peeks at D1 or backend state.
          const footer = page.locator(".loomark-footer")
          if (await footer.getByRole("button", { name: "Retry sync" }).isVisible()) {
            return "retrying"
          }
          const footerText = (await footer.textContent()) ?? ""
          if (footerText.includes("Not saved")) return "unsaved"

          await openActions(page)
          const menu = page.locator("#loomark-more-actions-content")
          const menuAttention = (await menu.locator(".loomark-menu-attention").textContent()) ?? ""
          if (menuAttention.includes("Sync paused")) return "paused"
          if (menuAttention.includes("Not saved")) return "unsaved"
          if (await menu.getByRole("button", { name: "Retry sync", exact: true }).isVisible()) {
            return "retrying"
          }
          if (!await menu.getByRole("button", { name: "Sign out", exact: true }).isVisible()) {
            return "local-only"
          }
          const syncPending = await menu.getByRole("button", { name: "Sync", exact: true }).isVisible()
          return syncPending ? "local-only" : "synced"
        },
        stateProbe: async (page) => {
          const d1 = await fetch(`${ORIGIN}/__e2e__/state?account=primary`).then(r => r.json()) as WorkerStateSnapshot
          const editorValue = await page.getByRole("textbox", { name: "Text" }).inputValue()
          const storedTexts = await readStoredDocumentTexts(page)

          const docId = observedDocumentId ?? d1.documents[0]?.id
          const replicas = await readStoredReplicas(page, {
            accountId: d1.accountId,
            ...(docId ? { documentId: docId } : {}),
          })
          const replica = replicas.length === 1 ? replicas[0] : replicas.find(r => r.currentText === typedText)

          const serverDoc = d1.documents.length === 1 ? d1.documents[0] : undefined
          const serverSaved =
            d1.documentCount === 1
            && serverDoc !== undefined
            && serverDoc.text === typedText
          const serverRevision = serverDoc?.revision ?? 0

          const pendingOperation =
            replica !== undefined && (replica.phaseKind === "sending" || replica.pendingOperationId !== null)
          const clientAckRevision = replica?.baselineKind === "present" ? replica.baselineRevision : 0
          const clientAcknowledged =
            replica !== undefined
            && replica.stateKind === "live"
            && replica.phaseKind === "ready"
            && replica.baselineKind === "present"
            && replica.baselineRevision > 0
            && replica.pendingOperationId === null

          const allOpIds = new Set<string>(observedOperationIds)
          if (replica?.pendingOperationId) allOpIds.add(replica.pendingOperationId)
          for (const receipt of d1.receipts) allOpIds.add(receipt.operationId)
          const distinctOperationIds = allOpIds.size

          const localEditPreserved =
            editorValue === typedText
            && (replica ? replica.currentText === typedText : storedTexts.includes(typedText))

          return {
            serverSaved,
            serverRevision,
            receiptCount: d1.receiptCount,
            clientAckRevision,
            clientAcknowledged,
            pendingOperation,
            distinctOperationIds,
            localEditPreserved,
          }
        },
        uiInvariants: {
          "*": async (page) => {
            const failures = await checkInvariants(page, BASE_SAFETY_INVARIANTS)
            return failures.length > 0 ? failures.join("; ") : undefined
          },
        },
      })

      // Verify post-commit Worker response-loss faults actually fired as scheduled.
      if (workerDecisions.length > 0) {
        const status = await fetch(`${ORIGIN}/__e2e__/mutation-response-schedule`)
          .then(r => r.json()) as WorkerScheduleStatus
        expect(
          status.lostCount,
          `plan "${plan.name}": expected ${expectedLostCount} post-commit response loss(es) in Worker, got ${status.lostCount}`,
        ).toBe(expectedLostCount)
        expect(
          status.consumed,
          `plan "${plan.name}": expected all ${workerDecisions.length} Worker schedule entries to be consumed, got ${status.consumed}`,
        ).toBe(workerDecisions.length)
      }

      results.push(result)
    }

    const coverage = aggregateCoverage(results, { spec: "tests/model/sync_faults.qnt" })
    expect(modelRunPassed(coverage), formatModelCoverage(coverage)).toBe(true)
  })
}
