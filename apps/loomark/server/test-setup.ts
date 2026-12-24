import { applyD1Migrations, type D1Migration } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { beforeAll } from "vitest";
import worker from "./index";

declare global {
  namespace Cloudflare {
    interface Env { TEST_MIGRATIONS: D1Migration[] }
  }
}

beforeAll(async () => { await applyD1Migrations(env.AUTH_DB, env.TEST_MIGRATIONS); });

// The first API request loads the compiled server, which takes seconds under
// Vite. Do it here, so that it does not use up the first test's time limit.
beforeAll(async () => {
  await worker.fetch(new Request("https://loomark.test/api/unknown"), env);
}, 60_000);
