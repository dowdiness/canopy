import { expect, test } from "@playwright/test"
import {
  aggregateCoverage,
  formatModelCoverage,
  modelRunPassed,
  runPlans,
  validatePlan,
  type FaultPlan,
} from "chaosbringer"
import { readdirSync, readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"
import {
  BASE_SAFETY_INVARIANTS,
  ORIGIN,
  checkInvariants,
  openActions,
  openWelcomeFromIndex,
  readStoredDocumentTexts,
} from "./sync-harness"

const here = dirname(fileURLToPath(import.meta.url))
// Mirrors MAX_PUT_ATTEMPTS = 3 in sync_faults.qnt (1 initial Sync + up to 2 Retry sync clicks).
const MAX_RETRY_CLICKS = 2

export function registerSyncModelTests(): void {
  test("model-driven fault coverage replays all Quint-derived sync plans", async () => {
    test.setTimeout(180_000)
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

    const typedText = "# Model-driven sync proof\nVerified by Quint + chaosbringer\n"

    const results = await runPlans(plans, {
      baseUrl: `${ORIGIN}/__e2e__/enter?account=primary&reset=1`,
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
        for (let attempt = 0; attempt < MAX_RETRY_CLICKS; attempt += 1) {
          const retryAppeared = await retry.waitFor({ state: "visible", timeout: 1_500 }).then(() => true, () => false)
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
        const d1 = await fetch(`${ORIGIN}/__e2e__/state?account=primary`).then(r => r.json()) as {
          documentCount: number
          receiptCount: number
          texts: string[]
        }
        const editorValue = await page.getByRole("textbox", { name: "Text" }).inputValue()
        const storedTexts = await readStoredDocumentTexts(page)
        return {
          serverSaved: d1.documentCount === 1 && d1.texts[0] === typedText,
          receiptCount: d1.receiptCount,
          localUsable: editorValue === typedText && storedTexts.includes(typedText),
        }
      },
      uiInvariants: {
        "*": async (page) => {
          const failures = await checkInvariants(page, BASE_SAFETY_INVARIANTS)
          return failures.length > 0 ? failures.join("; ") : undefined
        },
      },
    })

    const coverage = aggregateCoverage(results, { spec: "tests/model/sync_faults.qnt" })
    expect(modelRunPassed(coverage), formatModelCoverage(coverage)).toBe(true)
  })
}
