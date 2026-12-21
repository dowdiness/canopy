import { expect, test, type Page } from "@playwright/test"
import {
  aggregateCoverage,
  formatModelCoverage,
  modelRunPassed,
  runPlan,
  validatePlan,
  type FaultPlan,
  type PlanRunResult,
} from "chaosbringer"
import { readdirSync, readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"
import { scanStoreRecords } from "./document-store"
import {
  REPLICA_FRAME_PREFIX,
  REPLICA_KEY_PREFIX,
  projectSyncState,
  type ObservedPut,
  type WorkerStateSnapshot,
} from "./model/sync-probe.mjs"
import {
  BASE_SAFETY_INVARIANTS,
  ORIGIN,
  checkInvariants,
  openActions,
  openWelcomeFromIndex,
  readLocalDocument,
} from "./sync-harness"

const here = dirname(fileURLToPath(import.meta.url))

type WorkerMutationFault = "pass" | "lose-response"
type PersistFault = "pass" | "fail"

interface PlanFaultSchedule {
  worker?: WorkerMutationFault[]
  persist?: PersistFault[]
}

interface WorkerFaultStatus {
  scheduled: number
  consumed: number
  fired: { "lose-response": number; "d1-error": number }
  remaining: number
}

interface PersistFaultStatus {
  scheduled: number
  consumed: number
  fired: { fail: number; pass: number }
  remaining: number
}

/**
 * Installs a deterministic, occurrence-indexed fault schedule on IndexedDB
 * receipt-acknowledgement writes (`replica/` records transitioning to
 * `live` + `ready` + `baseline: present`), leaving initial `source` and
 * `Sending` replica writes untouched.
 */
async function installAckPersistSchedule(page: Page, faults: readonly PersistFault[]): Promise<void> {
  await page.evaluate(
    ({ scheduledFaults, keyPrefix, framePrefix }) => {
      const state = globalThis as typeof globalThis & {
        __loomarkPersistFault?: {
          scheduled: number
          consumed: number
          fired: { fail: number; pass: number }
          remaining: number
        }
        __loomarkPersistPutOriginal?: typeof IDBObjectStore.prototype.put
      }
      const prototype = IDBObjectStore.prototype as unknown as {
        put: typeof IDBObjectStore.prototype.put
      }
      const originalPut = state.__loomarkPersistPutOriginal ?? prototype.put
      state.__loomarkPersistPutOriginal = originalPut

      const queue = [...scheduledFaults]
      const status = {
        scheduled: queue.length,
        consumed: 0,
        fired: { fail: 0, pass: 0 },
        remaining: queue.length,
      }
      state.__loomarkPersistFault = status

      const isAckReplicaWrite = (recordKey: IDBValidKey | undefined, value: unknown): boolean => {
        if (typeof recordKey !== "string" || !recordKey.startsWith(keyPrefix)) return false
        if (typeof value !== "string" || !value.startsWith(framePrefix)) return false
        const lengthStart = framePrefix.length
        const lengthEnd = value.indexOf("\n", lengthStart)
        if (lengthEnd < 0) return false
        const headerLength = Number(value.slice(lengthStart, lengthEnd))
        if (!Number.isSafeInteger(headerLength) || headerLength < 0) return false
        const headerStart = lengthEnd + 1
        if (headerStart + headerLength > value.length) return false
        try {
          const header = JSON.parse(value.slice(headerStart, headerStart + headerLength)) as {
            state?: { kind?: string; phase?: { kind?: string }; baseline?: { kind?: string } }
          }
          return (
            header?.state?.kind === "live"
            && header?.state?.phase?.kind === "ready"
            && header?.state?.baseline?.kind === "present"
          )
        } catch {
          return false
        }
      }

      prototype.put = function(this: IDBObjectStore, value: unknown, recordKey?: IDBValidKey) {
        if (isAckReplicaWrite(recordKey, value)) {
          const next = queue.shift() ?? "pass"
          status.consumed += 1
          status.remaining = queue.length
          if (next === "fail") {
            status.fired.fail += 1
            throw new DOMException("full", "QuotaExceededError")
          }
          status.fired.pass += 1
        }
        return originalPut.call(this, value, recordKey)
      }
    },
    {
      scheduledFaults: faults,
      keyPrefix: REPLICA_KEY_PREFIX,
      framePrefix: REPLICA_FRAME_PREFIX,
    },
  )
}

async function readAckPersistStatus(page: Page): Promise<PersistFaultStatus | undefined> {
  return page.evaluate(() => {
    const state = globalThis as typeof globalThis & { __loomarkPersistFault?: PersistFaultStatus }
    return state.__loomarkPersistFault
  })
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

    const faultSchedules = JSON.parse(
      readFileSync(join(plansDir, "fault-schedules.json"), "utf8"),
    ) as Record<string, PlanFaultSchedule>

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

      const schedule = faultSchedules[plan.name]
      const workerFaults = schedule?.worker ?? []
      const expectedLostCount = workerFaults.filter(d => d === "lose-response").length
      if (workerFaults.length > 0) {
        const scheduleRes = await fetch(`${ORIGIN}/__e2e__/mutation-faults`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ faults: workerFaults }),
        })
        expect(scheduleRes.status).toBe(200)
      }

      const persistFaults = schedule?.persist ?? []
      const expectedPersistFailCount = persistFaults.filter(d => d === "fail").length
      let lastPersistStatus: PersistFaultStatus | undefined

      // Derive retry clicks and expected wire-level PUT observations directly from the FaultPlan.
      const plannedPutCalls = plan.expect.calls?.put ?? 0
      const retryClicks = Math.max(0, plannedPutCalls - 1)
      const persistRetries = Math.max(0, persistFaults.length - 1)
      // Runtime-layer faults (`reject`, `abort`) fail inside window.fetch before Chromium emits
      // a network request, whereas `status` and `pass` steps emit real HTTP PUTs observed by Playwright.
      const expectedNetworkPutCount = plan.schedule.filter(
        step => step.rule === "put" && (step.outcome === "pass" || step.outcome === "status"),
      ).length

      const observedPuts: ObservedPut[] = []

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
          page.on("request", request => {
            if (request.method() !== "PUT") return
            if (!request.url().startsWith(`${ORIGIN}/api/documents/`)) return
            const documentId = new URL(request.url()).pathname.slice("/api/documents/".length)
            const body = JSON.parse(request.postData() ?? "{}") as Record<string, unknown>
            observedPuts.push({
              documentId,
              operationId: body.operationId as string,
              baseRevision: body.baseRevision as number,
              text: body.text as string,
              changedAt: body.changedAt as number,
            })
          })

          await openWelcomeFromIndex(page)
          const editor = page.locator("#loomark-editor:not([inert]) #loomark-text")
          await editor.fill(typedText)
          await expect(editor).toHaveValue(typedText)

          if (persistFaults.length > 0) {
            await installAckPersistSchedule(page, persistFaults)
          }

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

          for (let attempt = 0; attempt < persistRetries; attempt += 1) {
            await expect.poll(
              async () => (await readAckPersistStatus(page))?.consumed ?? 0,
              { timeout: 5_000 },
            ).toBeGreaterThanOrEqual(attempt + 1)
            await expect(page.locator(".loomark-footer")).toHaveAttribute("data-attention", "true", { timeout: 5_000 })
            // Trigger Loomark's visibility-return recovery (`VisibilityChanged(false)` -> `settle_account(..., retry_failed=true)`),
            // which retries the failed IndexedDB receipt write without issuing another network PUT.
            await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")))
            await expect.poll(
              async () => (await readAckPersistStatus(page))?.consumed ?? 0,
              { timeout: 5_000 },
            ).toBeGreaterThanOrEqual(attempt + 2)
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
          if (
            menuAttention.includes("Not saved")
            || menuAttention.includes("Sync information was not saved on this device.")
          ) {
            return "unsaved"
          }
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
          if (persistFaults.length > 0) {
            lastPersistStatus = await readAckPersistStatus(page)
          }
          const d1 = await fetch(`${ORIGIN}/__e2e__/state?account=primary`).then(r => r.json()) as WorkerStateSnapshot
          const records = await scanStoreRecords(page)
          return projectSyncState({
            planName: plan.name,
            typedText,
            expectedNetworkPutCount,
            observedPuts,
            d1,
            records,
          })
        },
        uiInvariants: {
          "*": async (page) => {
            const failures = await checkInvariants(page, BASE_SAFETY_INVARIANTS)
            const editorValue = await page.getByRole("textbox", { name: "Text" }).inputValue()
            if (editorValue !== typedText) {
              failures.push(`editor text drifted: expected exact typedText (${typedText.length} chars), got ${editorValue.length} chars`)
            }
            const local = await readLocalDocument(page, primaryAccountId, observedPuts[0]?.documentId)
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

      if (persistFaults.length > 0) {
        expect(
          lastPersistStatus,
          `plan "${plan.name}": expected IndexedDB persistence fault status to be observed`,
        ).toBeDefined()
        expect(
          lastPersistStatus!.fired.fail,
          `plan "${plan.name}": expected ${expectedPersistFailCount} IndexedDB persistence failure(s), got ${lastPersistStatus!.fired.fail}`,
        ).toBe(expectedPersistFailCount)
        expect(
          lastPersistStatus!.consumed,
          `plan "${plan.name}": expected all ${persistFaults.length} IndexedDB persistence entries to be consumed, got ${lastPersistStatus!.consumed}`,
        ).toBe(persistFaults.length)
      }

      results.push(result)
    }

    const coverage = aggregateCoverage(results, { spec: "tests/model/sync_faults.qnt" })
    expect(modelRunPassed(coverage), formatModelCoverage(coverage)).toBe(true)
  })
}
