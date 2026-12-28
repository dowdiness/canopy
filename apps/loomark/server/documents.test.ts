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
    id, revision: 1, text: "# スマホ\n続き 🌳", deleted: false, changedAt: 1000, path: null,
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
    id: present, revision: 1, deleted: false, preview: "界".repeat(80), changedAt: 1000, path: null,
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

test("a retry may spell the IDs in another case", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  const operationId = crypto.randomUUID();
  for (const spelled of [(value: string) => value, (value: string) => value.toUpperCase()]) {
    const answer = await client.request(`/${spelled(id)}`, "PUT", {
      operationId: spelled(operationId), baseRevision: 0, changedAt: 1000, text: "旧",
    });
    expect(await answer.json()).toEqual({ id, operationId, revision: 1 });
  }
});

test("a change under a receipt of another form is refused, and what is stored stays", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  const sent = { ...operation(), baseRevision: 0, changedAt: 1000, text: "mine" };
  expect((await client.request(`/${id}`, "PUT", sent)).status).toBe(200);
  await env.AUTH_DB.prepare("UPDATE loomark_receipt SET request_hash = 'earlier' WHERE owner = ?").bind(client.id).run();
  expect((await client.request(`/${id}`, "PUT", sent)).status).toBe(422);
  // The device sends it as a new operation, is refused, and finds its own text.
  expect((await client.request(`/${id}`, "PUT", { ...sent, ...operation() })).status).toBe(409);
  expect(await (await client.request(`/${id}`)).json()).toMatchObject({ revision: 1, text: "mine" });
});

const operation = () => ({ operationId: crypto.randomUUID() });

test("a new document takes its path along, and later saves keep it", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  const created = { ...operation(), baseRevision: 0, changedAt: 1000, text: "v1", path: "notes/Plan.md" };
  const answer = await client.request(`/${id}`, "PUT", created);
  expect([answer.status, await answer.json()]).toEqual([200, { id, operationId: created.operationId, revision: 1 }]);
  expect((await client.request(`/${id}`, "PUT", {
    ...operation(), baseRevision: 1, changedAt: 2000, text: "v2",
  })).status).toBe(200);
  expect(await (await client.request(`/${id}`)).json()).toEqual({
    id, revision: 2, text: "v2", deleted: false, changedAt: 2000, path: "notes/Plan.md",
  });
  expect(await (await client.request("")).json()).toEqual({
    documents: [{ id, revision: 2, deleted: false, preview: "v2", changedAt: 2000, path: "notes/Plan.md" }],
    next: null,
  });
});

test("a move changes the revision and the path, and nothing else", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  await client.request(`/${id}`, "PUT", { ...operation(), baseRevision: 0, changedAt: 1000, text: "# 本文" });
  const move = { ...operation(), baseRevision: 1, path: "a.md" };
  const answer = await client.request(`/${id}`, "PUT", move);
  expect([answer.status, await answer.json()]).toEqual([200, { id, operationId: move.operationId, revision: 2 }]);
  expect(await (await client.request("")).json()).toMatchObject({
    documents: [{ id, revision: 2, preview: "本文", changedAt: 1000, path: "a.md" }],
  });
  expect((await client.request(`/${id}`, "PUT", { ...operation(), baseRevision: 1, path: "stale.md" })).status).toBe(409);
  // Its own place is not taken, whatever the case.
  expect((await client.request(`/${id}`, "PUT", { ...operation(), baseRevision: 2, path: "A.md" })).status).toBe(200);
  expect((await client.request(`/${id}`, "PUT", { ...move, path: "b.md" })).status).toBe(422);
  expect(await (await client.request(`/${id}`)).json()).toEqual({
    id, revision: 3, text: "# 本文", deleted: false, changedAt: 1000, path: "A.md",
  });
  expect((await client.request(`/${crypto.randomUUID()}`, "PUT", move)).status).toBe(422);
  expect((await client.request(`/${crypto.randomUUID()}`, "PUT", {
    ...operation(), baseRevision: 0, path: "unknown.md",
  })).status).toBe(409);
});

test("one place holds one document of an account", async () => {
  const [client, other] = [await account(), await account()];
  const [first, second] = [crypto.randomUUID(), crypto.randomUUID()];
  const create = (id: string, path: string, by = client) => by.request(`/${id}`, "PUT", {
    ...operation(), baseRevision: 0, changedAt: 1000, text: "text", path,
  });
  expect((await create(first, "notes/É.md")).status).toBe(200);
  const taken = await create(second, "NOTES/É.md");
  expect([taken.status, await taken.json()]).toEqual([409, { error: "revision_conflict" }]);
  expect((await client.request(`/${second}`)).status).toBe(404);
  // Only the case of ASCII letters is ignored, and only within the account.
  expect((await create(second, "notes/é.md")).status).toBe(200);
  expect((await create(crypto.randomUUID(), "notes/É.md", other)).status).toBe(200);
  expect((await client.request(`/${second}`, "PUT", {
    ...operation(), baseRevision: 1, path: "Notes/É.md",
  })).status).toBe(409);
  expect(await (await client.request(`/${second}`)).json()).toMatchObject({ revision: 1, path: "notes/é.md" });
});

test("two documents that claim one place at once leave it to one of them", async () => {
  const client = await account();
  const answers = await Promise.all(["Plan.md", "plan.md"].map(path =>
    client.request(`/${crypto.randomUUID()}`, "PUT", {
      ...operation(), baseRevision: 0, changedAt: 1000, text: path, path,
    })));
  expect(answers.map(answer => answer.status).sort()).toEqual([200, 409]);
});

test("a deleted document gives its place up, and a retry does not take it back", async () => {
  const client = await account();
  const [first, second] = [crypto.randomUUID(), crypto.randomUUID()];
  const created = { ...operation(), baseRevision: 0, changedAt: 1000, text: "first", path: "a.md" };
  const accepted = await (await client.request(`/${first}`, "PUT", created)).json();
  const deletion = { ...operation(), baseRevision: 1 };
  expect((await client.request(`/${first}`, "DELETE", deletion)).status).toBe(200);
  const successor = { ...created, ...operation(), text: "second" };
  expect((await client.request(`/${second}`, "PUT", successor)).status).toBe(200);

  const retry = await client.request(`/${first}`, "PUT", created);
  expect([retry.status, await retry.json()]).toEqual([200, accepted]);
  expect((await client.request(`/${first}`, "DELETE", deletion)).status).toBe(200);
  expect(await (await client.request(`/${first}`)).json()).toEqual({ id: first, revision: 2, text: null, deleted: true });
  expect(await (await client.request(`/${second}`)).json()).toMatchObject({ revision: 1, text: "second", path: "a.md" });
});

test("a retried move does not undo a later one", async () => {
  const client = await account();
  const [first, second] = [crypto.randomUUID(), crypto.randomUUID()];
  await client.request(`/${first}`, "PUT", { ...operation(), baseRevision: 0, changedAt: 1000, text: "first" });
  const move = { ...operation(), baseRevision: 1, path: "a.md" };
  const accepted = await (await client.request(`/${first}`, "PUT", move)).json();
  await client.request(`/${first}`, "PUT", { ...operation(), baseRevision: 2, path: "b.md" });
  await client.request(`/${second}`, "PUT", {
    ...operation(), baseRevision: 0, changedAt: 1000, text: "second", path: "a.md",
  });
  const retry = await client.request(`/${first}`, "PUT", move);
  expect([retry.status, await retry.json()]).toEqual([200, accepted]);
  expect(await (await client.request(`/${first}`)).json()).toMatchObject({ revision: 3, path: "b.md" });
});

test.each([
  "../x.md", "/x.md", ".x.md", "a//x.md", "a\\x.md", "x.txt", `${"a".repeat(253)}.md`, "", null, 1,
])("the path %j is refused", async path => {
  const client = await account();
  const id = crypto.randomUUID();
  expect((await client.request(`/${id}`, "PUT", {
    ...operation(), baseRevision: 0, changedAt: 1000, text: "text", path,
  })).status).toBe(400);
  await client.request(`/${id}`, "PUT", { ...operation(), baseRevision: 0, changedAt: 1000, text: "text" });
  expect((await client.request(`/${id}`, "PUT", { ...operation(), baseRevision: 1, path })).status).toBe(400);
});

test("only a new document sends its text and its path together", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  await client.request(`/${id}`, "PUT", { ...operation(), baseRevision: 0, changedAt: 1000, text: "text" });
  expect((await client.request(`/${id}`, "PUT", {
    ...operation(), baseRevision: 1, changedAt: 1000, text: "text", path: "a.md",
  })).status).toBe(400);
});

test("the largest text and path fit in one request, however JSON spells them", async () => {
  const client = await account();
  const id = crypto.randomUUID();
  const path = `${`${"a".repeat(254)}/`.repeat(4)}a.md`;
  const spell = (value: string) => value.replace(/[a-z.]/g, char => `\\u${char.charCodeAt(0).toString(16).padStart(4, "0")}`);
  const body = JSON.stringify({
    ...operation(), baseRevision: 0, changedAt: 1000, text: "TEXT", path: "PATH",
  }).replace("TEXT", spell("a".repeat(1024 * 1024))).replace("PATH", spell(path));
  const answer = await worker.fetch(new Request(`https://loomark.test/api/documents/${id}`, {
    method: "PUT", headers: client.headers, body,
  }), env);
  expect(answer.status).toBe(200);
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
