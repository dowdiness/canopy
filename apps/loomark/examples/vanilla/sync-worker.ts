/// <reference path="../../server/worker-configuration.d.ts" />

import { betterAuth } from "better-auth"
import { testUtils } from "better-auth/plugins"
import { createAuth } from "../../server/auth"
import production from "../../server/index"

const accounts = {
  primary: {
    id: "11111111-1111-4111-8111-111111111111",
    name: "Primary account",
    email: "primary@loomark.test",
  },
  secondary: {
    id: "22222222-2222-4222-8222-222222222222",
    name: "Secondary account",
    email: "secondary@loomark.test",
  },
} as const

type AccountKey = keyof typeof accounts
type MutationFault = "pass" | "lose-response" | "d1-error"

let mutationFaultQueue: {
  faults: MutationFault[]
  index: number
  fired: Record<Exclude<MutationFault, "pass">, number>
} | null = null

function lookupAccount(name: string | undefined) {
  if (!name || !(name in accounts)) return undefined
  return accounts[name as AccountKey]
}

async function resetAccountData(accountId: string, env: Env): Promise<void> {
  mutationFaultQueue = null
  await env.AUTH_DB.prepare("DELETE FROM loomark_receipt WHERE owner = ?").bind(accountId).run()
  await env.AUTH_DB.prepare("DELETE FROM loomark_document WHERE owner = ?").bind(accountId).run()
  await env.AUTH_DB.prepare("DELETE FROM cli_tokens WHERE owner = ?").bind(accountId).run()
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
    "SELECT operation_id, document_id, revision FROM loomark_receipt WHERE owner = ? ORDER BY revision, operation_id",
  )
    .bind(account.id)
    .all<{ operation_id: string; document_id: string; revision: number }>()

  const liveDocs = docs.results.filter((row) => row.deleted === 0)
  return Response.json(
    {
      accountId: account.id,
      documents: liveDocs.map((row) => ({
        id: row.id,
        revision: Number(row.revision),
        text: row.text ?? "",
      })),
      receipts: receipts.results.map((row) => ({
        operationId: row.operation_id,
        documentId: row.document_id,
        revision: Number(row.revision),
      })),
    },
    { headers: { "Cache-Control": "no-store" } },
  )
}

function withFaultyDocumentDb(env: Env): Env {
  let tripped = false
  const faultyDb = new Proxy(env.AUTH_DB, {
    get(target, prop, receiver) {
      if (prop === "prepare") {
        return (query: string) => {
          if (!tripped && query.includes("loomark_")) {
            tripped = true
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

function takeNextMutationFault(): MutationFault | null {
  if (!mutationFaultQueue || mutationFaultQueue.index >= mutationFaultQueue.faults.length) {
    return null
  }
  const fault = mutationFaultQueue.faults[mutationFaultQueue.index]
  mutationFaultQueue.index += 1
  return fault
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
    if (url.pathname === "/__e2e__/mutation-faults" && request.method === "POST") {
      const body = await request.json<{ faults?: unknown }>()
      const faults = Array.isArray(body.faults)
        ? body.faults.filter(
            (item): item is MutationFault =>
              item === "pass" || item === "lose-response" || item === "d1-error",
          )
        : []
      mutationFaultQueue = faults.length > 0
        ? { faults, index: 0, fired: { "lose-response": 0, "d1-error": 0 } }
        : null
      return Response.json(
        { scheduled: faults.length },
        { headers: { "Cache-Control": "no-store" } },
      )
    }
    if (url.pathname === "/__e2e__/mutation-faults" && request.method === "GET") {
      return Response.json(
        mutationFaultQueue
          ? {
              scheduled: mutationFaultQueue.faults.length,
              consumed: mutationFaultQueue.index,
              fired: mutationFaultQueue.fired,
              remaining: mutationFaultQueue.faults.length - mutationFaultQueue.index,
            }
          : { scheduled: 0, consumed: 0, fired: { "lose-response": 0, "d1-error": 0 }, remaining: 0 },
        { headers: { "Cache-Control": "no-store" } },
      )
    }

    const mutation = url.pathname.startsWith("/api/documents/") &&
      (request.method === "PUT" || request.method === "DELETE")
    const fault = mutation ? takeNextMutationFault() : null
    if (fault === "d1-error" && mutationFaultQueue) {
      mutationFaultQueue.fired["d1-error"] += 1
    }
    const runtimeEnv = fault === "d1-error" ? withFaultyDocumentDb(env) : env
    const response = await production.fetch(request, runtimeEnv)
    if (fault === "lose-response" && response.status === 200) {
      if (mutationFaultQueue) mutationFaultQueue.fired["lose-response"] += 1
      return Response.json({ error: "response_lost" }, { status: 503 })
    }
    return response
  },
} satisfies ExportedHandler<Env>
