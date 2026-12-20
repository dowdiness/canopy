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
  readLocalDocument,
} from "./sync-harness"

const here = dirname(fileURLToPath(import.meta.url))

type WorkerMutationFault = "pass" | "lose-response"

interface WorkerStateSnapshot {
  accountId: string
  documents: Array<{ id: string; revision: number; text: string }>
  receipts: Array<{ operationId: string; documentId: string; revision: number }>
}

interface WorkerFaultStatus {
  scheduled: number
  consumed: number
  fired: { "lose-response": number; "d1-error": number }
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
    const workerSchedules: Record<string, WorkerMutationFault[]> = existsSync(workerSchedulesPath)
      ? (JSON.parse(readFileSync(workerSchedulesPath, "utf8")) as Record<string, WorkerMutationFault[]>)
      : {}

    const typedText = "# Model-driven sync proof\nVerified by Quint + chaosbringer\n"
    const results: PlanRunResult[] = []

    for (const plan of plans) {
      const resetRes = await fetch(`${ORIGIN}/__e2e__/session`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ account: "primary", reset: true }),
      })
      expect(resetRes.status).toBe(200)
      const { id: primaryAccountId } = await resetRes.json() as { id: string }

      const workerFaults = workerSchedules[plan.name] ?? []
      const expectedLostCount = workerFaults.filter(d => d === "lose-response").length
      if (workerFaults.length > 0) {
        const scheduleRes = await fetch(`${ORIGIN}/__e2e__/mutation-faults`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ faults: workerFaults }),
        })
        expect(scheduleRes.status).toBe(200)
      }

      // Derive retry clicks and expected wire-level PUT observations directly from the FaultPlan.
      const plannedPutCalls = plan.expect.calls?.put ?? 0
      const retryClicks = Math.max(0, plannedPutCalls - 1)
      // Runtime-layer faults (`reject`, `abort`) fail inside window.fetch before Chromium emits
      // a network request, whereas `status` and `pass` steps emit real HTTP PUTs observed by Playwright.
      const expectedNetworkPutCount = plan.schedule.filter(
        step => step.rule === "put" && (step.outcome === "pass" || step.outcome === "status"),
      ).length

      const wireOperationIds: string[] = []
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
          captureMutationOperationIds(page, wireOperationIds, { method: "PUT" })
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
          const docId = observedDocumentId ?? d1.documents[0]?.id
          const local = await readLocalDocument(page, d1.accountId, docId)

          const serverDoc = d1.documents.length === 1 ? d1.documents[0] : undefined
          const serverSaved = serverDoc !== undefined && serverDoc.text === typedText
          const serverRevision = serverDoc?.revision ?? 0

          // Verify D1 receipt-to-document referential integrity (`documentId` and `revision`).
          for (const receipt of d1.receipts) {
            if (!serverDoc || receipt.documentId !== serverDoc.id || receipt.revision !== serverDoc.revision) {
              throw new Error(
                `plan "${plan.name}": receipt (${receipt.operationId}, doc=${receipt.documentId}, rev=${receipt.revision}) ` +
                `does not match server document (${serverDoc?.id ?? "none"}, rev=${serverDoc?.revision ?? 0})`,
              )
            }
          }

          const replica = local.kind === "replica" ? local.replica : undefined
          if (replica?.pendingOperationId !== null && replica?.pendingOperationId !== undefined && replica.pendingBaseRevision !== 0) {
            throw new Error(
              `plan "${plan.name}": expected pendingBaseRevision=0 for first save, got ${replica.pendingBaseRevision}`,
            )
          }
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

          // Verify wire, IndexedDB, and D1 operationIds independently (never mask missing wire captures).
          if (wireOperationIds.length < expectedNetworkPutCount) {
            throw new Error(
              `plan "${plan.name}": expected at least ${expectedNetworkPutCount} wire PUT operationId(s), observed ${wireOperationIds.length}`,
            )
          }
          const wireDistinct = new Set(wireOperationIds)
          const receiptDistinct = new Set(d1.receipts.map(r => r.operationId))
          const crossLayerIds = new Set<string>([...wireDistinct, ...receiptDistinct])
          if (replica?.pendingOperationId) crossLayerIds.add(replica.pendingOperationId)

          return {
            serverSaved,
            serverRevision,
            receiptCount: d1.receipts.length,
            clientAckRevision,
            clientAcknowledged,
            pendingOperation,
            distinctOperationIds: crossLayerIds.size,
          }
        },
        uiInvariants: {
          "*": async (page) => {
            const failures = await checkInvariants(page, BASE_SAFETY_INVARIANTS)
            const editorValue = await page.getByRole("textbox", { name: "Text" }).inputValue()
            if (editorValue !== typedText) {
              failures.push(`editor text drifted: expected exact typedText (${typedText.length} chars), got ${editorValue.length} chars`)
            }
            const local = await readLocalDocument(page, primaryAccountId, observedDocumentId)
            const persistedOk = local.kind === "replica"
              ? local.replica.currentText === typedText
              : local.texts.includes(typedText)
            if (!persistedOk) {
              failures.push(`local ${local.kind} storage does not contain exact typedText`)
            }
            return failures.length > 0 ? failures.join("; ") : undefined
          },
        },
      })

      if (workerFaults.length > 0) {
        const status = await fetch(`${ORIGIN}/__e2e__/mutation-faults`)
          .then(r => r.json()) as WorkerFaultStatus
        expect(
          status.fired["lose-response"],
          `plan "${plan.name}": expected ${expectedLostCount} post-commit response loss(es) in Worker, got ${status.fired["lose-response"]}`,
        ).toBe(expectedLostCount)
        expect(
          status.consumed,
          `plan "${plan.name}": expected all ${workerFaults.length} Worker fault entries to be consumed, got ${status.consumed}`,
        ).toBe(workerFaults.length)
      }

      results.push(result)
    }

    const coverage = aggregateCoverage(results, { spec: "tests/model/sync_faults.qnt" })
    expect(modelRunPassed(coverage), formatModelCoverage(coverage)).toBe(true)
  })
}
