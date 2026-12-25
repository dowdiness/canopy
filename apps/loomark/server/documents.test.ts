import { env } from "cloudflare:workers";
import { betterAuth } from "better-auth";
import { testUtils } from "better-auth/plugins";
import { expect, test } from "vitest";
import { createAuth } from "./auth";
import { respondToApiRequest } from "./api";
import worker from "./index";

async function account() {
  const { test: helpers } = await betterAuth({
    ...createAuth(env).options, plugins: [testUtils()],
  }).$context;
  const user = await helpers.saveUser(helpers.createUser());
  const headers = await helpers.getAuthHeaders({ userId: user.id });
  headers.set("X-Loomark-Account", user.id);
  headers.set("Origin", "https://loomark.test");
  headers.set("Content-Type", "application/json");
  return {
    id: user.id,
    async request(path: string, method = "GET", body?: unknown) {
      return worker.fetch(new Request(`https://loomark.test/api/documents${path}`, {
        method, headers, body: body === undefined ? undefined : JSON.stringify(body),
      }), env);
    },
    headers,
  };
}

test("a newly signed-in device can list and reopen a committed document", async () => {
  const phone = await account();
  const id = crypto.randomUUID();
  const write = await phone.request(`/${id}`, "PUT", {
    operationId: crypto.randomUUID(), baseRevision: 0, changedAt: 1000, text: "# スマホ\n続き 🌳",
  });
  expect(write.status).toBe(200);
  expect(await write.json()).toMatchObject({ id, revision: 1 });
  const list = await phone.request("");
  expect(await list.json()).toMatchObject({
    documents: [{ id, revision: 1, deleted: false, preview: "スマホ", changedAt: 1000 }],
  });
  // Every request constructs a new auth instance; no live peer or in-memory room.
  const opened = await phone.request(`/${id}`);
  expect(await opened.json()).toEqual({
    id, revision: 1, text: "# スマホ\n続き 🌳", deleted: false, changedAt: 1000,
  });
});

test("document discovery returns bounded previews and tombstones without text", async () => {
  const client = await account();
  const present = crypto.randomUUID();
  const deleted = crypto.randomUUID();
  const heading = "界".repeat(100);
  for (const id of [present, deleted]) {
    await client.request(`/${id}`, "PUT", {
      operationId: crypto.randomUUID(), baseRevision: 0, changedAt: 1000, text: `# ${heading}\nbody`,
    });
  }
  await client.request(`/${deleted}`, "DELETE", {
    operationId: crypto.randomUUID(), baseRevision: 1,
  });

  const response = await client.request("");
  const body = await response.json() as {
    documents: Array<Record<string, unknown>>;
  };
  expect(body.documents.find(document => document.id === present)).toEqual({
    id: present, revision: 1, deleted: false, preview: "界".repeat(80), changedAt: 1000,
  });
  expect(body.documents.find(document => document.id === deleted)).toEqual({
    id: deleted, revision: 2, deleted: true,
  });
});

test("a lost response retry cannot overwrite a later PC edit", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  const first = { operationId: crypto.randomUUID(), baseRevision: 0, changedAt: 1000, text: "phone" };
  const accepted = await client.request(`/${id}`, "PUT", first);
  expect(accepted.status).toBe(200);
  const second = await client.request(`/${id}`, "PUT", {
    operationId: crypto.randomUUID(), baseRevision: 1, changedAt: 1000, text: "phone + PC",
  });
  expect(second.status).toBe(200);
  const replay = await client.request(`/${id}`, "PUT", first);
  expect(await replay.json()).toEqual(await accepted.json());
  expect(await (await client.request(`/${id}`)).json()).toMatchObject({ revision: 2, text: "phone + PC" });
  const misuse = await client.request(`/${id}`, "PUT", { ...first, text: "different" });
  expect([misuse.status, await misuse.json()]).toEqual([422, { error: "operation_id_reused" }]);
  const retimed = await client.request(`/${id}`, "PUT", { ...first, changedAt: 2000 });
  expect(retimed.status).toBe(422);
});

test("the server keeps each save's client Change time instead of its own clock", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  // An old device clock is kept as sent: ordering follows the device that edited.
  await client.request(`/${id}`, "PUT", {
    operationId: crypto.randomUUID(), baseRevision: 0, changedAt: 5, text: "first",
  });
  expect(await (await client.request(`/${id}`)).json()).toMatchObject({ revision: 1, changedAt: 5 });
  await client.request(`/${id}`, "PUT", {
    operationId: crypto.randomUUID(), baseRevision: 1, changedAt: 1_700_000_000_123, text: "second",
  });
  expect(await (await client.request(`/${id}`)).json()).toMatchObject({
    revision: 2, text: "second", changedAt: 1_700_000_000_123,
  });
  expect(await (await client.request("")).json()).toMatchObject({
    documents: [{ id, revision: 2, changedAt: 1_700_000_000_123 }],
  });
  for (const changedAt of [undefined, -1, 1.5, "1000"]) {
    expect((await client.request(`/${id}`, "PUT", {
      operationId: crypto.randomUUID(), baseRevision: 2, changedAt, text: "invalid",
    })).status).toBe(400);
  }
});

test("concurrent saves accept one version and preserve it against stale writes/deletes", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  expect((await client.request(`/${id}`, "PUT", {
    operationId: crypto.randomUUID(), baseRevision: 0, changedAt: 1000, text: "base",
  })).status).toBe(200);
  const edits = await Promise.all(["phone", "PC"].map(text => client.request(`/${id}`, "PUT", {
    operationId: crypto.randomUUID(), baseRevision: 1, changedAt: 1000, text,
  })));
  expect(edits.map(response => response.status).sort()).toEqual([200, 409]);
  expect(await edits.find(response => response.status === 409)!.json()).toEqual({ error: "revision_conflict" });
  expect((await client.request(`/${id}`, "DELETE", {
    operationId: crypto.randomUUID(), baseRevision: 1,
  })).status).toBe(409);
  expect(await (await client.request(`/${id}`)).json()).toMatchObject({ revision: 2, deleted: false });
});

test("a tombstone survives repeated deletion and cannot be recreated by an offline device", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  await client.request(`/${id}`, "PUT", {
    operationId: crypto.randomUUID(), baseRevision: 0, changedAt: 1000, text: "original",
  });
  const deletion = { operationId: crypto.randomUUID(), baseRevision: 1 };
  const deleted = await client.request(`/${id}`, "DELETE", deletion);
  expect(deleted.status).toBe(200);
  expect(await (await client.request(`/${id}`, "DELETE", deletion)).json()).toEqual(await deleted.json());
  for (const baseRevision of [0, 1, 2]) {
    expect((await client.request(`/${id}`, "PUT", {
      operationId: crypto.randomUUID(), baseRevision, changedAt: 1000, text: "offline edit",
    })).status).toBe(409);
  }
  expect(await (await client.request(`/${id}`)).json()).toEqual({ id, revision: 2, text: null, deleted: true });
});

test("another account cannot read or mutate a guessed document identity", async () => {
  const owner = await account();
  const other = await account();
  const id = crypto.randomUUID();
  await owner.request(`/${id}`, "PUT", {
    operationId: crypto.randomUUID(), baseRevision: 0, changedAt: 1000, text: "private",
  });
  expect((await other.request(`/${id}`)).status).toBe(404);
  expect(await (await other.request("")).json()).toMatchObject({ documents: [] });
  expect((await other.request(`/${id}`, "PUT", {
    operationId: crypto.randomUUID(), baseRevision: 1, changedAt: 1000, text: "attack",
  })).status).toBe(409);
  other.headers.set("X-Loomark-Account", owner.id);
  expect((await other.request(`/${id}`)).status).toBe(409);
  expect(await (await owner.request(`/${id}`)).json()).toMatchObject({ text: "private" });
});

test("document mutations reject cross-origin requests and malformed data", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  const body = { operationId: crypto.randomUUID(), baseRevision: 0, changedAt: 1000, text: "valid" };
  expect((await client.request(`/${id}`, "PUT", { ...body, owner: "forged" })).status).toBe(400);
  client.headers.set("Origin", "https://attacker.test");
  expect((await client.request(`/${id}`, "PUT", body)).status).toBe(403);
  expect((await client.request(`/${id}`)).status).toBe(404);
});

test.each(["prepare", "batch"])("synchronous D1 %s exceptions reject the FFI promise instead of hanging", async (failingMethod) => {
  const request = new Request(`https://loomark.test/api/documents/${crypto.randomUUID()}`, {
    method: "PUT",
    headers: {
      "X-Loomark-Account": "account", Origin: "https://loomark.test", "Content-Type": "application/json",
    },
    body: JSON.stringify({ operationId: crypto.randomUUID(), baseRevision: 0, changedAt: 1000, text: "retained locally" }),
  });
  const brokenDb = new Proxy(env.AUTH_DB, {
    get(target, key, receiver) {
      if (key === failingMethod) return () => { throw new Error("test-only storage failure"); };
      return Reflect.get(target, key, receiver);
    },
  });
  const signIn = async () => ({ id: "account", name: "Account" });
  await expect(respondToApiRequest(request, brokenDb, signIn, "https://loomark.test")).rejects.toBeDefined();
});

test("an incomplete sign-in rejects instead of hanging", async () => {
  const request = new Request("https://loomark.test/api/account");
  const signIn = async () => ({ id: "account", name: null as unknown as string });
  await expect(respondToApiRequest(request, env.AUTH_DB, signIn, "https://loomark.test")).rejects.toBeDefined();
});

test("Unicode byte limits and invalid UTF-8 reject without replacing saved text", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  const text = "界".repeat(349525) + "a"; // exactly 1 MiB, not 1 Mi characters
  expect((await client.request(`/${id}`, "PUT", {
    operationId: crypto.randomUUID(), baseRevision: 0, changedAt: 1000, text,
  })).status).toBe(200);
  const tooLarge = await client.request(`/${id}`, "PUT", {
    operationId: crypto.randomUUID(), baseRevision: 1, changedAt: 1000, text: text + "a",
  });
  expect([tooLarge.status, await tooLarge.json()]).toEqual([413, { error: "document_too_large" }]);
  const invalid = await worker.fetch(new Request(`https://loomark.test/api/documents/${id}`, {
    method: "PUT", headers: client.headers, body: new Uint8Array([0xff]),
  }), env);
  expect(invalid.status).toBe(400);
  expect(await (await client.request(`/${id}`)).json()).toMatchObject({ revision: 1, text });
});

test("failed D1 document write rolls back its receipt and permits the same retry", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  const body = { operationId: crypto.randomUUID(), baseRevision: 0, changedAt: 1000, text: "recoverable" };
  // Make the real session refresh-due without expiring it.
  const oldExpiry = Date.now() + 60_000;
  await env.AUTH_DB.prepare('UPDATE "session" SET "expiresAt" = ? WHERE "userId" = ?')
    .bind(new Date(oldExpiry).toISOString(), client.id).run();
  // Disposable test D1 only. Fail the second statement after receipt admission.
  await env.AUTH_DB.exec(`CREATE TRIGGER loomark_test_fail_write BEFORE INSERT ON loomark_document BEGIN SELECT RAISE(ABORT, 'test-only failure'); END`);
  try {
    const failed = await client.request(`/${id}`, "PUT", body);
    expect(failed.status).toBe(503);
    expect(await failed.json()).toEqual({ error: "account_unavailable" });
    const session = await env.AUTH_DB.prepare('SELECT "expiresAt" FROM "session" WHERE "userId" = ?')
      .bind(client.id).first<{ expiresAt: string }>();
    expect(new Date(session!.expiresAt).getTime()).toBeGreaterThan(oldExpiry);
    const cookies = failed.headers.getSetCookie().filter(cookie => cookie.includes("session_token="));
    expect(cookies).toHaveLength(1);
    expect(cookies[0]).toContain("HttpOnly");
    expect(failed.headers.get("cache-control")).toBe("no-store");
    expect(await env.AUTH_DB.prepare("SELECT revision FROM loomark_receipt WHERE owner = ? AND operation_id = ?")
      .bind(client.id, body.operationId).first()).toBeNull();
    expect((await client.request(`/${id}`)).status).toBe(404);
  } finally {
    await env.AUTH_DB.exec("DROP TRIGGER loomark_test_fail_write");
  }
  expect((await client.request(`/${id}`, "PUT", body)).status).toBe(200);
  expect(await (await client.request(`/${id}`)).json()).toMatchObject({ revision: 1, text: "recoverable" });
});

test("a retry is still answered by the receipt an earlier release stored", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  const operationId = crypto.randomUUID();
  // Written out rather than produced by the server: stored receipts keep this form.
  const digest = await crypto.subtle.digest(
    "SHA-256", new TextEncoder().encode(`["${id}",0,"旧",1000]`),
  );
  const requestHash = [...new Uint8Array(digest)].map(byte => byte.toString(16).padStart(2, "0")).join("");
  await env.AUTH_DB.batch([
    env.AUTH_DB.prepare(
      "INSERT INTO loomark_receipt (owner, operation_id, document_id, request_hash, revision) VALUES (?, ?, ?, ?, 1)",
    ).bind(client.id, operationId, id, requestHash),
    env.AUTH_DB.prepare(
      "INSERT INTO loomark_document (owner, id, revision, text, preview, changed_at, deleted) VALUES (?, ?, 1, '旧', '旧', 1000, 0)",
    ).bind(client.id, id),
  ]);
  for (const spelled of [(value: string) => value, (value: string) => value.toUpperCase()]) {
    const retry = await client.request(`/${spelled(id)}`, "PUT", {
      operationId: spelled(operationId), baseRevision: 0, changedAt: 1000, text: "旧",
    });
    expect(await retry.json()).toEqual({ id, operationId, revision: 1 });
  }
});

test("a full page has no next cursor until there is one more document", async () => {
  const client = await account();
  const ids = Array.from({ length: 101 }, () => crypto.randomUUID()).sort();
  const add = (id: string) => env.AUTH_DB.prepare(
    "INSERT INTO loomark_document (owner, id, revision, deleted) VALUES (?, ?, 2, 1)",
  ).bind(client.id, id);
  const page = async (query = "") =>
    (await client.request(query)).json<{ documents: { id: string }[]; next: string | null }>();

  await env.AUTH_DB.batch(ids.slice(0, 100).map(add));
  expect(await page()).toMatchObject({ next: null });
  await add(ids[100]).run();
  const first = await page();
  expect(first.documents.map(document => document.id)).toEqual(ids.slice(0, 100));
  expect(first.next).toBe(ids[99]);
  expect(await page(`?after=${first.next}`)).toEqual({
    documents: [{ id: ids[100], revision: 2, deleted: true }], next: null,
  });
});

test.each([
  ["a fractional revision", 1.5, 1],
  ["a fractional Change time", 1, 1.5],
])("a stored document with %s is a server error", async (_, revision, changedAt) => {
  const client = await account();
  const id = crypto.randomUUID();
  await env.AUTH_DB.prepare(
    "INSERT INTO loomark_document (owner, id, revision, text, preview, changed_at, deleted) VALUES (?, ?, ?, 't', 'p', ?, 0)",
  ).bind(client.id, id, revision, changedAt).run();
  expect((await client.request("")).status).toBe(503);
  expect((await client.request(`/${id}`)).status).toBe(503);
});

test("a stored receipt with a fractional revision is a server error for any request", async () => {
  const client = await account();
  const operationId = crypto.randomUUID();
  await env.AUTH_DB.prepare(
    "INSERT INTO loomark_receipt (owner, operation_id, document_id, request_hash, revision) VALUES (?, ?, ?, 'another request', 1.5)",
  ).bind(client.id, operationId, crypto.randomUUID()).run();
  const response = await client.request(`/${crypto.randomUUID()}`, "PUT", {
    operationId, baseRevision: 0, changedAt: 1000, text: "text",
  });
  expect(response.status).toBe(503);
});
