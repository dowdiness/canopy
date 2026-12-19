import { defineConfig } from "@playwright/test"

const portText = process.env.LOOMARK_STANDALONE_PORT ?? "4317"
const port = Number(portText)
if (!/^\d+$/.test(portText) || !Number.isInteger(port) || port < 1 || port > 65_535) {
  throw new Error("LOOMARK_STANDALONE_PORT must be an integer from 1 through 65535")
}

export default defineConfig({
  testDir: "./tests",
  testMatch: "chaos.spec.ts",
  timeout: 60_000,
  fullyParallel: false,
  workers: 1,
  reporter: [["list"]],
  preserveOutput: "failures-only",
  use: {
    baseURL: `http://127.0.0.1:${port}`,
  },
})
