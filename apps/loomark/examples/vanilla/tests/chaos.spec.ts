import { expect } from "@playwright/test"
import { chaosTest } from "chaosbringer/fixture"
import {
  dataSafety,
  faults,
  notBlank,
  prototypePollution,
  renderedGarbage,
  type ChaosTestOptions,
  type Invariant,
} from "chaosbringer"

// The static standalone server (`serve-standalone-dist.mjs`) has no `/api/*`
// Worker backend, so Loomark's startup `/api/account` probe logs a 404 console
// resource error. Ignore only that expected static-server 404 while keeping
// JS exceptions, unhandled rejections, and invariants strictly failing.
const STANDALONE_IGNORE_PATTERNS = ["Failed to load resource.*404"]

// Invariants that must hold on every Loomark editor interaction regardless of
// the random action sequence or injected fault.
const loomarkShellIntact: Invariant = {
  name: "loomark-shell-intact",
  when: "afterActions",
  check: async ({ page }) => {
    const app = page.locator("#app")
    if ((await app.count()) === 0) return "missing #app root"
    const hasEditor = (await page.getByRole("textbox", { name: "Text" }).count()) > 0
    const hasIndex = (await page.locator(".loomark-index").count()) > 0
    if (!hasEditor && !hasIndex) {
      return "neither Loomark editor textbox nor document index is mounted"
    }
    return true
  },
}

const EDITOR_INVARIANTS: Invariant[] = [
  notBlank(),
  renderedGarbage(),
  prototypePollution(),
  loomarkShellIntact,
]

const BASE_CHAOS_OPTIONS: ChaosTestOptions = {
  maxPages: 1,
  strict: true,
  blockExternalNavigation: true,
  ignoreErrorPatterns: STANDALONE_IGNORE_PATTERNS,
  invariants: EDITOR_INVARIANTS,
}

chaosTest.describe("Loomark standalone chaos", () => {
  chaosTest.use({
    chaosOptions: {
      ...BASE_CHAOS_OPTIONS,
      seed: 42,
      maxActionsPerPage: 12,
    },
  })

  chaosTest("seeded random interactions keep the editor shell and invariants intact", async ({ page, chaos }) => {
    const result = await chaos.testPage(page, "/")
    chaos.expectNoErrors(result)
    expect(result.status).toBe("success")
  })
})

chaosTest.describe("Loomark landing page chaos", () => {
  chaosTest.use({
    chaosOptions: {
      maxPages: 1,
      maxActionsPerPage: 8,
      seed: 101,
      strict: true,
      blockExternalNavigation: true,
      // Random clicks on `/about/index.html` can trigger same-origin links
      // (`../`, `./`) whose in-flight subresources abort when the page settles
      // or closes; filter `net::ERR_ABORTED` alongside the static-server 404.
      ignoreErrorPatterns: [...STANDALONE_IGNORE_PATTERNS, "net::ERR_ABORTED"],
      invariants: dataSafety(),
    },
  })

  chaosTest("about page survives seeded interactions with data-safety invariants intact", async ({ page, chaos }) => {
    const result = await chaos.testPage(page, "/about/index.html")
    chaos.expectNoErrors(result)
    expect(result.status).toBe("success")
  })
})

chaosTest.describe("Loomark storage wipe recovery", () => {
  chaosTest.use({
    chaosOptions: {
      ...BASE_CHAOS_OPTIONS,
      seed: 7,
      maxActionsPerPage: 8,
      lifecycleFaults: [
        faults.clearStorage({
          scopes: ["indexedDB", "localStorage"],
          when: "afterLoad",
        }),
      ],
    },
  })

  chaosTest("survives mid-session IndexedDB and localStorage wipe without crashing", async ({ page, chaos }) => {
    const result = await chaos.testPage(page, "/")
    chaos.expectNoErrors(result)

    const editor = page.getByRole("textbox", { name: "Text" })
    if ((await editor.count()) > 0 && (await editor.isVisible())) {
      await editor.fill("# Recovered after storage wipe\n")
      await expect(editor).toHaveValue("# Recovered after storage wipe\n")
    }
  })
})

chaosTest.describe("Loomark CPU throttle and clock skew resilience", () => {
  chaosTest.use({
    chaosOptions: {
      ...BASE_CHAOS_OPTIONS,
      seed: 13,
      maxActionsPerPage: 6,
      lifecycleFaults: [faults.cpu(4)],
      runtimeFaults: [faults.clockSkew(60 * 60 * 1000)],
    },
  })

  chaosTest("remains error-free under 4x CPU throttle and 1h clock skew", async ({ page, chaos }) => {
    const result = await chaos.testPage(page, "/")
    chaos.expectNoErrors(result)
  })
})

chaosTest.describe("Loomark API failure isolation", () => {
  chaosTest.use({
    chaosOptions: {
      ...BASE_CHAOS_OPTIONS,
      seed: 29,
      maxActionsPerPage: 6,
      // Chromium logs the injected 503 response on `/api/account` as a console
      // resource error; filter only that echo so JS/rejection/invariant checks
      // remain strict.
      ignoreErrorPatterns: ["Failed to load resource.*(404|503)"],
      faultInjection: [faults.status(503, { urlPattern: /\/api\// })],
    },
  })

  chaosTest("standalone editor remains usable when /api/* returns 503", async ({ page, chaos }) => {
    const result = await chaos.testPage(page, "/")
    chaos.expectNoErrors(result)
    expect(chaos.crawler.getFaultStats()[0]?.injected).toBeGreaterThanOrEqual(1)
  })
})
