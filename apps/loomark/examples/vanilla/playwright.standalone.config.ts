import { defineConfig } from "@playwright/test"

const environment = (globalThis as {
  process?: { env?: Record<string, string | undefined> }
}).process?.env
const port = Number.parseInt(environment?.LOOMARK_STANDALONE_PORT ?? "4317", 10)

export default defineConfig({
  testDir: "./tests",
  testMatch: ["standalone.spec.ts", "writing-focus.spec.ts", "document-index.spec.ts", "two-tabs.spec.ts"],
  timeout: 30_000,
  fullyParallel: true,
  reporter: [["list"]],
  // CI uploads test-results when this suite fails; keep only failures there.
  preserveOutput: "failures-only",
  use: {
    baseURL: `http://127.0.0.1:${port}`,
    trace: "retain-on-failure",
  },
})
