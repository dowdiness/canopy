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
} as const

type AccountKey = keyof typeof accounts
type MutationFault = "lose-response" | "d1-error"

let nextMutationFault: MutationFault | null = null

function lookupAccount(name: string | undefined) {
  if (!name || !(name in accounts)) return undefined
  return accounts[name as AccountKey]
}

async function resetAccountData(accountId: string, env: Env): Promise<void> {
  await env.AUTH_DB.prepare("DELETE FROM loomark_receipt WHERE owner = ?").bind(accountId).run()
  await env.AUTH_DB.prepare("DELETE FROM loomark_document WHERE owner = ?").bind(accountId).run()
}

async function sessionHeaders(
  account: (typeof accounts)[AccountKey],
  env: Env,
  extra: Record<string, string>,
): Promise<Headers> {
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
  const login = await test.login({ userId: account.id })
  const headers = new Headers({ "Cache-Control": "no-store", ...extra })
  for (const cookie of login.cookies) {
    headers.append(
      "Set-Cookie",
      `${cookie.name}=${cookie.value}; Path=${cookie.path}; HttpOnly; SameSite=${cookie.sameSite ?? "Lax"}`,
    )
  }
  return headers
}

async function createSession(request: Request, env: Env): Promise<Response> {
  const body = await request.json<{ account?: string; reset?: boolean }>()
  const account = lookupAccount(body.account)
  if (!account) return Response.json({ error: "unknown_account" }, { status: 400 })
  if (body.reset) await resetAccountData(account.id, env)
  const headers = await sessionHeaders(account, env, { "Content-Type": "application/json" })
  return new Response(JSON.stringify(account), { headers })
}

async function enterSignedIn(url: URL, env: Env): Promise<Response> {
  const account = lookupAccount(url.searchParams.get("account") ?? undefined)
  if (!account) return Response.json({ error: "unknown_account" }, { status: 400 })
  if (url.searchParams.get("reset") === "1") await resetAccountData(account.id, env)
  const headers = await sessionHeaders(account, env, { Location: "/" })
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
          if (nextMutationFault === "d1-error" && query.includes("loomark_")) {
            nextMutationFault = null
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
      nextMutationFault = "lose-response"
      return new Response(null, { status: 204 })
    }
    if (url.pathname === "/__e2e__/fault-next-d1" && request.method === "POST") {
      nextMutationFault = "d1-error"
      return new Response(null, { status: 204 })
    }

    const mutation = url.pathname.startsWith("/api/documents/") &&
      (request.method === "PUT" || request.method === "DELETE")
    const runtimeEnv = mutation && nextMutationFault === "d1-error" ? withFaultyDocumentDb(env) : env
    const response = await production.fetch(request, runtimeEnv)
    if (mutation && nextMutationFault === "lose-response" && response.status === 200) {
      nextMutationFault = null
      return Response.json({ error: "response_lost" }, { status: 503 })
    }
    return response
  },
} satisfies ExportedHandler<Env>
