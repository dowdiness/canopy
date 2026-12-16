import { defineConfig } from "@playwright/test"
import standalone from "../playwright.standalone.config.ts"

export default defineConfig({
  ...standalone,
  testDir: ".",
  testMatch: "index.spec.ts",
  workers: 1,
  timeout: 180_000,
  use: { ...standalone.use, deviceScaleFactor: 2 },
  projects: ["reduce", "no-preference"].map(name => ({
    name,
    use: { contextOptions: { reducedMotion: name === "reduce" ? "reduce" : "no-preference" } },
  })),
})
