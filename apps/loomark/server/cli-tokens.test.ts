import { env } from "cloudflare:workers";
import { betterAuth } from "better-auth";
import { testUtils } from "better-auth/plugins";
import { expect, test, vi } from "vitest";
import { createAuth } from "./auth";
import worker from "./index";

const SITE = "https://loomark.test";
const NEW_TOKEN = { name: "laptop", scope: "read", expiresInDays: 90 };

type Headers = Record<string, string>;
type Call = { method?: string; headers?: Headers; body?: unknown; env?: Env };
type CreatedToken = { secret: string; token: { id: string; createdAt: number; expiresAt: number } };

function send(path: string, { method = "GET", headers = {}, body, env: bindings = env }: Call = {}) {
  return worker.fetch(new Request(SITE + path, {
    method,
    headers: { "Content-Type": "application/json", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  }), bindings);
}

async function person() {
  const { test: helpers } = await betterAuth({
    ...createAuth(env).options, plugins: [testUtils()],
  }).$context;
  const user = await helpers.saveUser(helpers.createUser());
  const cookie = (await helpers.getAuthHeaders({ userId: user.id })).get("cookie")!;
  const browser: Headers = { Cookie: cookie, "X-Loomark-Account": user.id, Origin: SITE };
  return {
    id: user.id,
    name: user.name,
    browser,
    sessionToken: decodeURIComponent(cookie.split("session_token=")[1].split(";")[0]),
    cli: (secret: string): Headers => ({
      Authorization: `Bearer ${secret}`, "X-Loomark-Account": user.id,
    }),
    async createToken(choices: Partial<typeof NEW_TOKEN> = {}) {
      const created = await send("/api/cli-tokens", {
        method: "POST", headers: browser, body: { ...NEW_TOKEN, ...choices },
      });
      expect(created.status).toBe(201);
      return created.json<CreatedToken>();
    },
    async listTokens() {
      const listed = await send("/api/cli-tokens", { headers: browser });
      return (await listed.json<{ tokens: Record<string, unknown>[] }>()).tokens;
    },
  };
}

const saving = (text: string, baseRevision = 0) =>
  ({ operationId: crypto.randomUUID(), baseRevision, changedAt: 1, text });
const deleting = (baseRevision: number) => ({ operationId: crypto.randomUUID(), baseRevision });

/** Every stored document, receipt and token, except when a token was last used. */
async function storedState() {
  const tables = ["loomark_document", "loomark_receipt", "cli_tokens"].map(async table => {
    const { results } = await env.AUTH_DB.prepare(`SELECT * FROM ${table}`).all();
    return results.map(({ last_used_at: _, ...row }) => row);
  });
  return JSON.stringify(await Promise.all(tables));
}

/** A refusal says why and changes no document or token, whatever its status claims. */
async function expectRefusal(path: string, call: Call, status: number, error: string) {
  const before = await storedState();
  const response = await send(path, call);
  expect([response.status, await response.json()]).toEqual([status, { error }]);
  expect(response.headers.get("cache-control")).toBe("no-store");
  expect(await storedState()).toBe(before);
}

/** The real database, except for the statements `replace` answers itself. */
function databaseWith(replace: (sql: string) => D1PreparedStatement | undefined): Env {
  const AUTH_DB = new Proxy(env.AUTH_DB, {
    get(target, key) {
      if (key === "prepare") return (sql: string) => replace(sql) ?? target.prepare(sql);
      const value = Reflect.get(target, key);
      return typeof value === "function" ? value.bind(target) : value;
    },
  });
  return { ...env, AUTH_DB };
}

const databaseFailing = (fails: (sql: string) => boolean) => databaseWith(sql => {
  if (fails(sql)) throw new Error("test-only storage failure");
  return undefined;
});

test("a read_write token syncs without an Origin and a read token only reads", async () => {
  const user = await person();
  const writer = user.cli((await user.createToken({ scope: "read_write" })).secret);
  const reader = user.cli((await user.createToken({ scope: "read" })).secret);
  const path = `/api/documents/${crypto.randomUUID()}`;

  expect((await send(path, { method: "PUT", headers: writer, body: saving("text") })).status).toBe(200);
  expect(await (await send(path, { headers: reader })).json()).toMatchObject({ text: "text", revision: 1 });
  // A browser sign-in sent along must not lend the token its authority.
  for (const headers of [reader, { ...user.browser, ...reader }]) {
    await expectRefusal(path, { method: "PUT", headers, body: saving("x", 1) }, 403, "read_only_token");
    await expectRefusal(path, { method: "DELETE", headers, body: deleting(1) }, 403, "read_only_token");
  }
  expect((await send(path, { method: "DELETE", headers: writer, body: deleting(1) })).status).toBe(200);
});

test("a bad credential is refused even beside a valid sign-in", async () => {
  const user = await person();
  const good = await user.createToken({ scope: "read_write" });
  const revoked = await user.createToken({ scope: "read_write" });
  const expired = await user.createToken({ scope: "read_write" });
  const revocation = { method: "DELETE", headers: user.browser };
  expect((await send(`/api/cli-tokens/${revoked.token.id}`, revocation)).status).toBe(200);
  await expectRefusal(`/api/cli-tokens/${revoked.token.id}`, revocation, 404, "not_found");
  await env.AUTH_DB.prepare("UPDATE cli_tokens SET created_at = 1, expires_at = ? WHERE id = ?")
    .bind(Date.now() - 1, expired.token.id).run();

  for (const Authorization of [
    "",
    "Bearer",
    "Basic dTpw",
    `Bearer ${revoked.secret}`,
    `Bearer ${expired.secret}`,
    `Bearer loomark_${"0".repeat(64)}`,
    `Bearer ${good.secret}, Bearer ${good.secret}`,
    `Bearer ${user.sessionToken}`,
    `Bearer ${user.sessionToken.split(".")[0]}`,
  ]) {
    const headers = { ...user.browser, Authorization };
    const document = `/api/documents/${crypto.randomUUID()}`;
    await expectRefusal("/api/account", { headers }, 401, "invalid_token");
    await expectRefusal("/api/documents", { headers }, 401, "invalid_token");
    await expectRefusal(document, { method: "PUT", headers, body: saving("x") }, 401, "invalid_token");
    await expectRefusal("/api/cli-tokens", { method: "POST", headers, body: NEW_TOKEN }, 401, "invalid_token");
  }
});

test("Better Auth accepts a session from the cookie and never from Authorization", async () => {
  const user = await person();
  const { secret } = await user.createToken({ scope: "read_write" });
  const session = async (headers: Headers) => (await send("/api/auth/get-session", { headers })).json();
  for (const bearer of [secret, user.sessionToken, user.sessionToken.split(".")[0]]) {
    expect(await session({ Authorization: `Bearer ${bearer}` })).toBeNull();
  }
  expect(await session({ Cookie: user.browser.Cookie })).toMatchObject({ user: { id: user.id } });
});

test("tokens cannot manage tokens, with or without a sign-in beside them", async () => {
  const user = await person();
  const { secret, token } = await user.createToken({ scope: "read_write" });
  for (const headers of [user.cli(secret), { ...user.browser, ...user.cli(secret) }]) {
    const code = "token_cannot_manage_tokens";
    await expectRefusal("/api/cli-tokens", { headers }, 403, code);
    await expectRefusal("/api/cli-tokens", { method: "POST", headers, body: NEW_TOKEN }, 403, code);
    await expectRefusal(`/api/cli-tokens/${token.id}`, { method: "DELETE", headers }, 403, code);
  }
});

test("a signed-in browser changes things only from our own site", async () => {
  const user = await person();
  const { token } = await user.createToken();
  const document = `/api/documents/${crypto.randomUUID()}`;
  const { Origin: _, ...withoutOrigin } = user.browser;
  for (const headers of [
    withoutOrigin,
    { ...withoutOrigin, Origin: "null" },
    { ...withoutOrigin, Origin: "https://attacker.test" },
  ]) {
    const code = "origin_not_allowed";
    await expectRefusal(document, { method: "PUT", headers, body: saving("x") }, 403, code);
    await expectRefusal(document, { method: "DELETE", headers, body: deleting(1) }, 403, code);
    await expectRefusal("/api/cli-tokens", { method: "POST", headers, body: NEW_TOKEN }, 403, code);
    await expectRefusal(`/api/cli-tokens/${token.id}`, { method: "DELETE", headers }, 403, code);
  }
});

test("a request naming another account, or none, is refused before anything else about it", async () => {
  const user = await person();
  const other = await person();
  const { secret } = await user.createToken({ scope: "read" });
  const document = `/api/documents/${crypto.randomUUID()}`;
  const elsewhere = { "X-Loomark-Account": other.id };
  await expectRefusal("/api/cli-tokens",
    { method: "POST", headers: { ...user.browser, ...elsewhere }, body: NEW_TOKEN }, 409, "account_changed");
  await expectRefusal(document,
    { method: "PUT", headers: { ...user.cli(secret), ...elsewhere }, body: saving("x") }, 409, "account_changed");
  await expectRefusal("/api/documents",
    { headers: { Authorization: `Bearer ${secret}` } }, 409, "account_changed");
  await expectRefusal("/api/cli-tokens", { headers: { Cookie: user.browser.Cookie } }, 409, "account_changed");
});

test("the account endpoint tells a token whose and what it is", async () => {
  const user = await person();
  const { secret, token } = await user.createToken();
  const shown = {
    id: token.id, name: "laptop", scope: "read",
    createdAt: token.createdAt, expiresAt: token.createdAt + 90 * 86_400_000,
  };
  const account = await send("/api/account", { headers: { Authorization: `Bearer ${secret}` } });
  expect(await account.json()).toEqual({
    id: user.id, name: user.name, token: { ...shown, lastUsedAt: null },
  });
  expect(await (await send("/api/account", { headers: { Cookie: user.browser.Cookie } })).json())
    .toEqual({ id: user.id, name: user.name });
  expect(await user.listTokens()).toEqual([{ ...shown, lastUsedAt: expect.any(Number) }]);
});

test("each account sees, uses and revokes only its own tokens", async () => {
  const alice = await person();
  const bob = await person();
  const alices = await alice.createToken({ name: "alice's laptop" });
  const bobs = await bob.createToken({ name: "bob's laptop" });
  expect(await alice.listTokens()).toEqual([expect.objectContaining({ id: alices.token.id })]);
  expect(await bob.listTokens()).toEqual([expect.objectContaining({ id: bobs.token.id })]);

  const alicesDocument = crypto.randomUUID();
  const bobsDocument = crypto.randomUUID();
  for (const [owner, id] of [[alice, alicesDocument], [bob, bobsDocument]] as const) {
    const saved = await send(`/api/documents/${id}`, { method: "PUT", headers: owner.browser, body: saving("text") });
    expect(saved.status).toBe(200);
  }
  const alicesTokenInBobsBrowser = { ...bob.browser, ...alice.cli(alices.secret) };
  expect(await (await send("/api/account", { headers: alicesTokenInBobsBrowser })).json())
    .toMatchObject({ id: alice.id, token: { id: alices.token.id } });
  expect(await (await send("/api/documents", { headers: alicesTokenInBobsBrowser })).json())
    .toMatchObject({ documents: [{ id: alicesDocument }], next: null });
  await expectRefusal(`/api/documents/${bobsDocument}`, { headers: alicesTokenInBobsBrowser }, 404, "not_found");

  await expectRefusal(`/api/cli-tokens/${bobs.token.id}`,
    { method: "DELETE", headers: alice.browser }, 404, "not_found");
  const revoked = await send(`/api/cli-tokens/${alices.token.id}`, { method: "DELETE", headers: alice.browser });
  expect(await revoked.json()).toEqual({ id: alices.token.id });
  expect((await send("/api/documents", { headers: alice.cli(alices.secret) })).status).toBe(401);
  expect((await send("/api/documents", { headers: bob.cli(bobs.secret) })).status).toBe(200);
});

test("an account holds at most ten usable tokens, even when created at once", async () => {
  const user = await person();
  const creations = await Promise.all(Array.from({ length: 13 }, () =>
    send("/api/cli-tokens", { method: "POST", headers: user.browser, body: NEW_TOKEN })));
  expect(creations.map(({ status }) => status).sort()).toEqual([...Array(10).fill(201), 409, 409, 409]);
  await expectRefusal("/api/cli-tokens",
    { method: "POST", headers: user.browser, body: NEW_TOKEN }, 409, "token_limit_reached");

  await env.AUTH_DB.prepare("UPDATE cli_tokens SET created_at = 1, expires_at = 2 WHERE owner = ?")
    .bind(user.id).run();
  expect(await user.listTokens()).toEqual([]);
  await user.createToken();
  const rows = () => env.AUTH_DB.prepare("SELECT count(*) AS count FROM cli_tokens WHERE owner = ?")
    .bind(user.id).first("count");
  expect(await rows()).toBe(1);
  await env.AUTH_DB.prepare('DELETE FROM "user" WHERE id = ?').bind(user.id).run();
  expect(await rows()).toBe(0);
});

test("tokens are listed newest first", async () => {
  const user = await person();
  const [older, newer] = [await user.createToken(), await user.createToken()];
  for (const [createdAt, { token }] of [[1, older], [2, newer]] as const) {
    await env.AUTH_DB.prepare("UPDATE cli_tokens SET created_at = ? WHERE id = ?").bind(createdAt, token.id).run();
  }
  expect((await user.listTokens()).map(({ id }) => id)).toEqual([newer.token.id, older.token.id]);
});

test("a request without a credential, a known action or a valid cursor is refused", async () => {
  const user = await person();
  const headers = user.browser;
  await expectRefusal("/api/account", {}, 401, "sign_in_required");
  await expectRefusal("/api/documents", { headers: { "X-Loomark-Account": user.id } }, 401, "sign_in_required");
  await expectRefusal("/api/unknown", { headers }, 404, "not_found");
  await expectRefusal("/api/documents", { method: "POST", headers, body: {} }, 405, "method_not_allowed");
  await expectRefusal("/api/documents?after=x", { headers }, 400, "invalid_cursor");
});

test("a 401 names the way to authenticate and a 405 the methods there are", async () => {
  const user = await person();
  const headersOf = async (path: string, call: Call) => (await send(path, call)).headers;
  expect((await headersOf("/api/account", {})).get("www-authenticate")).toBe("Bearer");
  expect((await headersOf("/api/account", { headers: { Authorization: "Bearer x" } })).get("www-authenticate"))
    .toBe('Bearer error="invalid_token"');
  expect((await headersOf("/api/cli-tokens", { method: "PUT", headers: user.browser, body: {} })).get("allow"))
    .toBe("GET, POST");
});

test("a malformed creation request is refused", async () => {
  const user = await person();
  const create = (body: unknown, headers = user.browser) => ({ method: "POST", headers, body });
  for (const body of [
    {},
    "{",
    { ...NEW_TOKEN, scope: "admin" },
    { ...NEW_TOKEN, expiresInDays: 366 },
    { ...NEW_TOKEN, owner: "forged" },
    { ...NEW_TOKEN, name: "x".repeat(2000) },
  ]) {
    await expectRefusal("/api/cli-tokens", create(body), 400, "invalid_request");
  }
  await expectRefusal("/api/cli-tokens",
    create(NEW_TOKEN, { ...user.browser, "Content-Type": "text/plain" }), 415, "json_required");
});

test("a failed token lookup is a server error, not a reason to try the sign-in", async () => {
  const user = await person();
  const { secret } = await user.createToken();
  const response = await send("/api/documents", {
    headers: { ...user.browser, ...user.cli(secret) },
    env: databaseFailing(sql => sql.includes("WHERE token_hash")),
  });
  expect([response.status, await response.json()]).toEqual([503, { error: "account_unavailable" }]);
});

test("a token row this server never writes is a server error", async () => {
  const user = await person();
  const { secret, token } = await user.createToken();
  for (const expiresAt of ["never", 9_999_999_999_999.5]) {
    await env.AUTH_DB.prepare("UPDATE cli_tokens SET expires_at = ? WHERE id = ?")
      .bind(expiresAt, token.id).run();
    expect((await send("/api/documents", { headers: user.cli(secret) })).status).toBe(503);
    expect((await send("/api/cli-tokens", { headers: user.browser })).status).toBe(503);
  }
});

test("the secret is shown once and neither stored nor logged", async () => {
  const user = await person();
  const logs = (["error", "warn", "info", "debug", "log"] as const)
    .map(level => vi.spyOn(console, level).mockImplementation(() => {}));
  try {
    const { secret } = await user.createToken();
    expect(secret).toMatch(/^loomark_[0-9a-f]{64}$/);
    const random = secret.slice("loomark_".length);
    await send("/api/documents", {
      headers: user.cli(secret), env: databaseFailing(sql => sql.includes("WHERE token_hash")),
    });
    expect(logs[0]).toHaveBeenCalled();
    expect(JSON.stringify(logs.map(log => log.mock.calls))).not.toContain(random);
    expect(await storedState()).toContain(user.id);
    expect(await storedState()).not.toContain(random);
    expect(JSON.stringify(await user.listTokens())).not.toContain(random);
  } finally {
    logs.forEach(log => log.mockRestore());
  }
});

test("only a request that relies on the sign-in renews it", async () => {
  const user = await person();
  const { secret } = await user.createToken();
  const dueForRenewal = new Date(Date.now() + 60_000).toISOString();
  await env.AUTH_DB.prepare('UPDATE "session" SET "expiresAt" = ? WHERE "userId" = ?')
    .bind(dueForRenewal, user.id).run();
  const expiry = () => env.AUTH_DB.prepare('SELECT "expiresAt" FROM "session" WHERE "userId" = ?')
    .bind(user.id).first("expiresAt");

  for (const [path, headers] of [
    ["/api/documents", { ...user.browser, ...user.cli(secret) }],
    ["/api/unknown", user.browser],
  ] as const) {
    expect((await send(path, { headers })).headers.getSetCookie()).toEqual([]);
    expect(await expiry()).toBe(dueForRenewal);
  }
  const renewed = await send("/api/documents", { headers: user.browser });
  expect(renewed.headers.getSetCookie()).not.toEqual([]);
  expect(await expiry()).not.toBe(dueForRenewal);
});

test("the last use is recorded for allowed requests, never backwards, and never in their way", async () => {
  const user = await person();
  const { secret, token } = await user.createToken({ scope: "read" });
  const headers = user.cli(secret);
  const lastUsed = () => env.AUTH_DB.prepare("SELECT last_used_at FROM cli_tokens WHERE id = ?")
    .bind(token.id).first("last_used_at");
  const recordsUse = (sql: string) => sql.startsWith("UPDATE cli_tokens SET last_used_at");

  await expectRefusal(`/api/documents/${crypto.randomUUID()}`,
    { method: "PUT", headers, body: saving("x") }, 403, "read_only_token");
  expect(await lastUsed()).toBeNull();

  expect((await send("/api/documents", { headers, env: databaseFailing(recordsUse) })).status).toBe(200);
  expect(await lastUsed()).toBeNull();

  // Within the hour nothing is written; after it, the time moves on.
  for (const [minutesAgo, isRecorded] of [[59, false], [61, true]] as const) {
    const before = Date.now() - minutesAgo * 60_000;
    await env.AUTH_DB.prepare("UPDATE cli_tokens SET last_used_at = ? WHERE id = ?").bind(before, token.id).run();
    expect((await send("/api/documents", { headers })).status).toBe(200);
    expect(await lastUsed() !== before).toBe(isRecorded);
  }
  await env.AUTH_DB.prepare("UPDATE cli_tokens SET last_used_at = NULL WHERE id = ?").bind(token.id).run();

  // Another request records its use between this one's lookup and its update.
  const newer = Date.now() + 1000;
  const overtaken = databaseWith(sql => {
    if (!recordsUse(sql)) return undefined;
    const update = env.AUTH_DB.prepare(sql);
    return {
      bind: (...values: unknown[]) => ({
        async all() {
          await env.AUTH_DB.prepare("UPDATE cli_tokens SET last_used_at = ? WHERE id = ?")
            .bind(newer, token.id).run();
          return update.bind(...values).all();
        },
      }),
    } as unknown as D1PreparedStatement;
  });
  expect((await send("/api/documents", { headers, env: overtaken })).status).toBe(200);
  expect(await lastUsed()).toBe(newer);
});
