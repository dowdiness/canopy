/// <reference path="../../server/worker-configuration.d.ts" />

import { betterAuth } from "better-auth"
import { testUtils } from "better-auth/plugins"
import { createAuth } from "../../server/auth"
import production from "../../server/index"

const accounts = {
  phone: {
    id: "11111111-1111-4111-8111-111111111111",
    name: "Phone account",
    email: "phone@loomark.test",
  },
  conflict: {
    id: "33333333-3333-4333-8333-333333333333",
    name: "Conflict account",
    email: "conflict@loomark.test",
  },
  deletion: {
    id: "55555555-5555-4555-8555-555555555555",
    name: "Deletion account",
    email: "deletion@loomark.test",
  },
  accountA: {
    id: "44444444-4444-4444-8444-444444444444",
    name: "Account A",
    email: "account-a@loomark.test",
  },
  other: {
    id: "22222222-2222-4222-8222-222222222222",
    name: "Other account",
    email: "other@loomark.test",
  },
  chaos: {
    id: "66666666-6666-4666-8666-666666666666",
    name: "Chaos account",
    email: "chaos@loomark.test",
  },
  chaosDiscovery: {
    id: "77777777-7777-4777-8777-777777777777",
    name: "Chaos discovery account",
    email: "chaos-discovery@loomark.test",
  },
  chaosConflict: {
    id: "88888888-8888-4888-8888-888888888888",
    name: "Chaos conflict account",
    email: "chaos-conflict@loomark.test",
  },
  chaosModel: {
    id: "99999999-9999-4999-8999-999999999999",
    name: "Chaos model account",
    email: "chaos-model@loomark.test",
  },
  chaosSafety: {
    id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
    name: "Chaos safety account",
    email: "chaos-safety@loomark.test",
  },
  chaosAuth: {
    id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
    name: "Chaos auth account",
    email: "chaos-auth@loomark.test",
  },
  chaosOffline: {
    id: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
    name: "Chaos offline account",
    email: "chaos-offline@loomark.test",
  },
  chaosServer: {
    id: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
    name: "Chaos server account",
    email: "chaos-server@loomark.test",
  },
  chaosCrawl: {
    id: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
    name: "Chaos crawl account",
    email: "chaos-crawl@loomark.test",
  },
} as const

type AccountKey = keyof typeof accounts

let loseNextMutationResponse = false
let failNextDocumentD1 = false

function lookupAccount(name: string | undefined) {
  if (!name || !(name in accounts)) return undefined
  return accounts[name as AccountKey]
}

async function loginAccount(account: (typeof accounts)[AccountKey], env: Env) {
  const auth = betterAuth({ ...createAuth(env).options, plugins: [testUtils()] })
  const { test } = await auth.$context
  const existing = await env.AUTH_DB.prepare('SELECT "id" FROM "user" WHERE "id" = ?')
    .bind(account.id)
    .first()
  if (!existing) {
    await test.saveUser(test.createUser({
      id: account.id,
      name: account.name,
      email: account.email,
      emailVerified: true,
    }))
  }
  return test.login({ userId: account.id })
}

async function createSession(request: Request, env: Env): Promise<Response> {
  const body = await request.json<{ account?: string }>()
  const account = lookupAccount(body.account)
  if (!account) return Response.json({ error: "unknown_account" }, { status: 400 })

  const login = await loginAccount(account, env)
  const headers = new Headers({
    "Content-Type": "application/json",
    "Cache-Control": "no-store",
  })
  for (const cookie of login.cookies) {
    headers.append(
      "Set-Cookie",
      `${cookie.name}=${cookie.value}; Path=${cookie.path}; HttpOnly; SameSite=${cookie.sameSite ?? "Lax"}`,
    )
  }
  return new Response(JSON.stringify(account), { headers })
}

async function enterSignedIn(url: URL, env: Env): Promise<Response> {
  const account = lookupAccount(url.searchParams.get("account") ?? undefined)
  if (!account) return Response.json({ error: "unknown_account" }, { status: 400 })

  if (url.searchParams.get("reset") === "1") {
    await env.AUTH_DB.prepare("DELETE FROM loomark_receipt WHERE owner = ?").bind(account.id).run()
    await env.AUTH_DB.prepare("DELETE FROM loomark_document WHERE owner = ?").bind(account.id).run()
  }

  const login = await loginAccount(account, env)
  const headers = new Headers({
    Location: "/",
    "Cache-Control": "no-store",
  })
  for (const cookie of login.cookies) {
    headers.append(
      "Set-Cookie",
      `${cookie.name}=${cookie.value}; Path=${cookie.path}; HttpOnly; SameSite=${cookie.sameSite ?? "Lax"}`,
    )
  }
  return new Response(null, { status: 302, headers })
}

async function readAccountState(url: URL, env: Env): Promise<Response> {
  const account = lookupAccount(url.searchParams.get("account") ?? undefined)
  if (!account) return Response.json({ error: "unknown_account" }, { status: 400 })

  const docs = await env.AUTH_DB.prepare(
    "SELECT id, revision, text, deleted FROM loomark_document WHERE owner = ? ORDER BY id",
  )
    .bind(account.id)
    .all<{ id: string; revision: number; text: string | null; deleted: number }>()
  const receipts = await env.AUTH_DB.prepare(
    "SELECT COUNT(*) AS count FROM loomark_receipt WHERE owner = ?",
  )
    .bind(account.id)
    .first<{ count: number }>()

  const liveDocs = docs.results.filter((row) => row.deleted === 0)
  return Response.json(
    {
      documentCount: liveDocs.length,
      receiptCount: Number(receipts?.count ?? 0),
      texts: liveDocs.map((row) => row.text ?? ""),
    },
    { headers: { "Cache-Control": "no-store" } },
  )
}

function withFaultyDocumentDb(env: Env): Env {
  const faultyDb = new Proxy(env.AUTH_DB, {
    get(target, prop, receiver) {
      if (prop === "prepare") {
        return (query: string) => {
          if (failNextDocumentD1 && query.includes("loomark_")) {
            failNextDocumentD1 = false
            throw new Error("D1_ERROR: simulated internal storage fault (SECRET_SQL_TOKEN)")
          }
          return target.prepare(query)
        }
      }
      const value = Reflect.get(target, prop, receiver)
      return typeof value === "function" ? value.bind(target) : value
    },
  })
  return { ...env, AUTH_DB: faultyDb }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url)
    if (url.pathname === "/__e2e__/session" && request.method === "POST") {
      return createSession(request, env)
    }
    if (url.pathname === "/__e2e__/enter" && request.method === "GET") {
      return enterSignedIn(url, env)
    }
    if (url.pathname === "/__e2e__/state" && request.method === "GET") {
      return readAccountState(url, env)
    }
    if (url.pathname === "/__e2e__/lose-next-mutation-response" && request.method === "POST") {
      loseNextMutationResponse = true
      return new Response(null, { status: 204 })
    }
    if (url.pathname === "/__e2e__/fault-next-d1" && request.method === "POST") {
      failNextDocumentD1 = true
      return new Response(null, { status: 204 })
    }

    const mutation = url.pathname.startsWith("/api/documents/") &&
      (request.method === "PUT" || request.method === "DELETE")
    const runtimeEnv = mutation && failNextDocumentD1 ? withFaultyDocumentDb(env) : env
    const response = await production.fetch(request, runtimeEnv)
    if (mutation && loseNextMutationResponse && response.status === 200) {
      loseNextMutationResponse = false
      return Response.json({ error: "response_lost" }, { status: 503 })
    }
    return response
  },
} satisfies ExportedHandler<Env>
