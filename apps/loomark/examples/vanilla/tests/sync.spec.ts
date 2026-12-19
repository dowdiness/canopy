import { expect, test, chromium, type BrowserContext, type Page } from "@playwright/test"
import {
  aggregateCoverage,
  applyFaults,
  chaos,
  dataSafety,
  faults,
  formatModelCoverage,
  modelRunPassed,
  notBlank,
  prototypePollution,
  renderedGarbage,
  runPlans,
  validatePlan,
  watchUnhandledRejections,
  type FaultPlan,
  type Invariant,
} from "chaosbringer"
import { readdirSync, readFileSync } from "node:fs"
import { scanStoreRecords } from "./document-store"
import { spawn, type ChildProcess } from "node:child_process"
import { once } from "node:events"
import { mkdtemp, rm } from "node:fs/promises"
import { tmpdir } from "node:os"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"

const ORIGIN = "http://127.0.0.1:4327"
const ACCOUNT = "11111111-1111-4111-8111-111111111111"
const CONFLICT_ACCOUNT = "33333333-3333-4333-8333-333333333333"
const DELETION_ACCOUNT = "55555555-5555-4555-8555-555555555555"
const ACCOUNT_A = "44444444-4444-4444-8444-444444444444"
const OTHER_ACCOUNT = "22222222-2222-4222-8222-222222222222"
const CHAOS_ACCOUNT = "66666666-6666-4666-8666-666666666666"
const CHAOS_DISCOVERY_ACCOUNT = "77777777-7777-4777-8777-777777777777"
const CHAOS_CONFLICT_ACCOUNT = "88888888-8888-4888-8888-888888888888"
const CHAOS_SAFETY_ACCOUNT = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
const CHAOS_AUTH_ACCOUNT = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
const CHAOS_OFFLINE_ACCOUNT = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
const CHAOS_SERVER_ACCOUNT = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
const here = dirname(fileURLToPath(import.meta.url))
const loomarkRoot = resolve(here, "../../..")
const wrangler = join(loomarkRoot, "node_modules/.bin/wrangler")

let workspace = ""
let worker: ChildProcess | undefined
// Wrangler's output since the current test began, attached when it fails.
let workerLog = ""
// Profiles still open, each with the name its trace is saved under.
const profiles = new Map<BrowserContext, string>()
let opened = 0

async function command(args: string[]): Promise<void> {
  const child = spawn(wrangler, args, { cwd: loomarkRoot, stdio: ["ignore", "pipe", "pipe"] })
  let output = ""
  child.stdout?.on("data", chunk => { output += String(chunk) })
  child.stderr?.on("data", chunk => { output += String(chunk) })
  const [code] = await once(child, "close")
  if (code !== 0) throw new Error(`wrangler ${args.join(" ")} failed:\n${output}`)
}

async function startWorker(): Promise<void> {
  worker = spawn(wrangler, [
    "dev",
    "--config", "wrangler.sync-e2e.jsonc",
    "--port", "4327",
    "--persist-to", join(workspace, "state"),
  ], { cwd: loomarkRoot, stdio: ["ignore", "pipe", "pipe"] })
  let output = ""
  worker.stdout?.on("data", chunk => { output += String(chunk); workerLog += String(chunk) })
  worker.stderr?.on("data", chunk => { output += String(chunk); workerLog += String(chunk) })
  for (let attempt = 0; attempt < 100; attempt += 1) {
    if (worker.exitCode !== null) throw new Error(`wrangler dev exited early:\n${output}`)
    try {
      const response = await fetch(`${ORIGIN}/api/account`, { signal: AbortSignal.timeout(1_000) })
      if (response.status === 401) return
    } catch {
      // The socket is not ready yet, or a starting Worker did not answer.
    }
    await new Promise(resolve => setTimeout(resolve, 100))
  }
  throw new Error(`wrangler dev did not become ready:\n${output}`)
}

async function stopWorker(): Promise<void> {
  if (!worker || worker.exitCode !== null) return
  worker.kill("SIGTERM")
  await Promise.race([
    once(worker, "close"),
    new Promise(resolve => setTimeout(resolve, 5_000)),
  ])
  if (worker.exitCode === null) worker.kill("SIGKILL")
  worker = undefined
}

async function restartWorker(): Promise<void> {
  await stopWorker()
  await startWorker()
}

// Each profile records a trace. The config keeps test output only for
// failures, so these traces survive only when the test fails.
async function openProfile(name: string, mobile = false): Promise<BrowserContext> {
  const context = await chromium.launchPersistentContext(join(workspace, name), {
    baseURL: ORIGIN,
    viewport: mobile ? { width: 390, height: 844 } : { width: 1280, height: 800 },
  })
  await context.tracing.start({ screenshots: true, snapshots: true })
  opened += 1
  profiles.set(context, `${opened}-${name}`)
  return context
}

async function closeProfile(context: BrowserContext): Promise<void> {
  const name = profiles.get(context)!
  profiles.delete(context)
  await context.tracing.stop({ path: test.info().outputPath(`${name}.trace.zip`) })
  await context.close()
}

async function signIn(
  context: BrowserContext,
  account: "phone" | "conflict" | "deletion" | "accountA" | "other" | "chaos" | "chaosDiscovery" | "chaosConflict" | "chaosSafety" | "chaosAuth" | "chaosOffline" | "chaosServer",
) {
  const response = await context.request.post(`${ORIGIN}/__e2e__/session`, {
    data: { account },
  })
  expect(response.status()).toBe(200)
  return response.json() as Promise<{ id: string; name: string }>
}

async function openActions(page: Page): Promise<void> {
  const toggle = page.getByRole("button", { name: "More actions" })
  if (await toggle.getAttribute("aria-expanded") !== "true") await toggle.click()
}

async function expectSynced(page: Page, documentId: string): Promise<void> {
  const text = await page.getByRole("textbox", { name: "Text" }).inputValue()
  const accountResponse = await page.request.get(`${ORIGIN}/api/account`)
  expect(accountResponse.status()).toBe(200)
  const account = await accountResponse.json() as { id: string }
  await expect.poll(async () => {
    const response = await page.request.get(`${ORIGIN}/api/documents/${documentId}`, {
      headers: { "X-Loomark-Account": account.id },
    })
    if (response.status() !== 200) return false
    const document = await response.json() as { id: string; text: string }
    return document.id === documentId && document.text === text
  }, { timeout: 20_000 }).toBe(true)
}

async function nextRender(page: Page): Promise<void> {
  await page.evaluate(() => new Promise<void>(resolve => {
    requestAnimationFrame(() => requestAnimationFrame(() => resolve()))
  }))
}

function captureMutationOperationIds(page: Page, operationIds: string[]): void {
  page.on("request", request => {
    if (
      request.url().startsWith(`${ORIGIN}/api/documents/`) &&
      (request.method() === "PUT" || request.method() === "DELETE")
    ) {
      const body = JSON.parse(request.postData() ?? "{}") as { operationId?: string }
      if (body.operationId) operationIds.push(body.operationId)
    }
  })
}

// A fresh profile starts on the Document index; open its Welcome card.
async function openWelcome(page: Page): Promise<void> {
  await page.goto("/")
  await page.getByRole("link", { name: /^Welcome to Loomark/ }).click()
  await expect(page.getByRole("textbox", { name: "Text" })).toBeVisible()
}

async function createSynced(page: Page, text: string): Promise<string> {
  await openWelcome(page)
  const editor = page.getByRole("textbox", { name: "Text" })
  await editor.fill(text)
  await openActions(page)
  const mutation = page.waitForRequest(request =>
    request.method() === "PUT" && request.url().startsWith(`${ORIGIN}/api/documents/`))
  await page.locator("#loomark-more-actions-content").getByRole("button", { name: "Sync", exact: true }).click()
  const id = (await mutation).url().slice(`${ORIGIN}/api/documents/`.length)
  await expectSynced(page, id)
  return id
}

async function openDocuments(page: Page): Promise<void> {
  const toggle = page.getByRole("button", { name: "Toggle documents" })
  await expect(toggle).toBeVisible()
  if (await toggle.getAttribute("aria-expanded") === "false") await toggle.click()
  await expect(toggle).toHaveAttribute("aria-expanded", "true")
}

async function openRemote(page: Page, name: string, text: string): Promise<void> {
  await page.goto("/")
  await openDocuments(page)
  const row = page.getByRole("button", { name, exact: true })
  await expect(row).toBeAttached({ timeout: 20_000 })
  await expect(row).toBeVisible({ timeout: 20_000 })
  await row.click()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(text)
}

test.beforeAll(async () => {
  workspace = await mkdtemp(join(tmpdir(), "loomark-sync-e2e-"))
  await command([
    "d1", "migrations", "apply", "AUTH_DB",
    "--local",
    "--config", "wrangler.sync-e2e.jsonc",
    "--persist-to", join(workspace, "state"),
  ])
  await startWorker()
})

test.beforeEach(() => {
  workerLog = ""
  opened = 0
})

test.afterEach(async ({}, testInfo) => {
  for (const context of [...profiles.keys()]) await closeProfile(context)
  if (testInfo.status !== testInfo.expectedStatus) {
    await testInfo.attach("wrangler.log", { body: workerLog, contentType: "text/plain" })
  }
})

test.afterAll(async () => {
  await stopWorker()
  await rm(workspace, { recursive: true, force: true })
})

test("durable operation survives a lost response, browser close, and Worker restart", async () => {
  const exact = "# Restart proof\nスマホからの正確な本文 🌳\n"
  const operationIds: string[] = []
  let phone = await openProfile("restart-phone", true)
  await signIn(phone, "phone")
  let page = phone.pages()[0] ?? await phone.newPage()
  captureMutationOperationIds(page, operationIds)
  await openWelcome(page)
  const editor = page.getByRole("textbox", { name: "Text" })
  await editor.fill(exact)
  await openActions(page)
  const sync = page.locator("#loomark-more-actions-content").getByRole("button", { name: "Sync", exact: true })
  await expect(sync).toBeVisible()
  expect((await page.request.post(`${ORIGIN}/__e2e__/lose-next-mutation-response`)).status())
    .toBe(204)
  await sync.click()
  await expect(page.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })).toBeVisible()
  const committed = await page.request.get(`${ORIGIN}/api/documents`, {
    headers: { "X-Loomark-Account": ACCOUNT },
  })
  const catalog = await committed.json() as { documents: Array<{ id: string; revision: number }> }
  expect(catalog).toMatchObject({ documents: [{ id: expect.any(String), revision: 1 }] })
  const id = catalog.documents[0].id
  await closeProfile(phone)

  await restartWorker()

  const pc = await openProfile("restart-pc")
  await signIn(pc, "phone")
  const pcPage = pc.pages()[0] ?? await pc.newPage()
  const persisted = await pcPage.request.get(`${ORIGIN}/api/documents`, {
    headers: { "X-Loomark-Account": ACCOUNT },
  })
  expect(await persisted.json()).toMatchObject({ documents: [{ revision: 1 }] })
  await openRemote(pcPage, "Restart proof", exact)
  await expectSynced(pcPage, id)
  await closeProfile(pc)

  phone = await openProfile("restart-phone", true)
  await signIn(phone, "phone")
  page = phone.pages()[0] ?? await phone.newPage()
  captureMutationOperationIds(page, operationIds)
  await openRemote(page, "Restart proof", exact)
  await expectSynced(page, id)
  const remote = await page.request.get(`${ORIGIN}/api/documents`, {
    headers: { "X-Loomark-Account": ACCOUNT },
  })
  expect(await remote.json()).toMatchObject({ documents: [{ revision: 1 }] })
  expect(operationIds).toHaveLength(2)
  expect(operationIds[1]).toBe(operationIds[0])
  await closeProfile(phone)
})

test("synchronized deletion survives a lost response and restart", async () => {
  const operationIds: string[] = []
  let context = await openProfile("deletion")
  await signIn(context, "deletion")
  let page = context.pages()[0] ?? await context.newPage()
  const id = await createSynced(page, "# Delete proof\n")
  page.on("request", request => {
    if (request.method() !== "DELETE") return
    const body = JSON.parse(request.postData() ?? "{}") as { operationId?: string }
    if (body.operationId) operationIds.push(body.operationId)
  })

  expect((await page.request.post(`${ORIGIN}/__e2e__/lose-next-mutation-response`)).status())
    .toBe(204)
  await openDocuments(page)
  const row = page.getByRole("button", { name: "Delete proof", exact: true }).locator("..")
  await row.getByRole("button", { name: 'Delete "Delete proof"', exact: true }).click()
  await expect(page.getByRole("alertdialog")).toContainText(
    "This deletes the synchronized document on all your devices.",
  )
  await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
  await expect(page.getByRole("button", { name: "Delete proof", exact: true })).toHaveCount(0)
  await expect.poll(async () => {
    const response = await page.request.get(`${ORIGIN}/api/documents`, {
      headers: { "X-Loomark-Account": DELETION_ACCOUNT },
    })
    return response.json()
  }).toMatchObject({ documents: [{ id, revision: 2, deleted: true }] })
  await closeProfile(context)

  await restartWorker()

  context = await openProfile("deletion")
  await signIn(context, "deletion")
  page = context.pages()[0] ?? await context.newPage()
  page.on("request", request => {
    if (request.method() !== "DELETE") return
    const body = JSON.parse(request.postData() ?? "{}") as { operationId?: string }
    if (body.operationId) operationIds.push(body.operationId)
  })
  await page.goto("/")
  await openDocuments(page)
  await expect(page.getByRole("button", { name: "Delete proof", exact: true })).toHaveCount(0)
  await expect.poll(() => operationIds.length).toBe(2)
  expect(operationIds[1]).toBe(operationIds[0])
  await closeProfile(context)

  const fresh = await openProfile("deletion-fresh")
  await signIn(fresh, "deletion")
  const freshPage = fresh.pages()[0] ?? await fresh.newPage()
  await freshPage.goto("/")
  await openDocuments(freshPage)
  await expect(freshPage.getByRole("button", { name: "Delete proof", exact: true }))
    .toHaveCount(0)
  await closeProfile(fresh)
})

test("divergent browser edits preserve the local branch and expose the remote branch", async () => {
  const baseline = "# Shared baseline\n"
  const phoneText = "# Phone branch\nオフラインの編集\n"
  const pcText = "# PC branch\nサーバー側の編集\n"
  const phone = await openProfile("conflict-phone")
  const pc = await openProfile("conflict-pc")
  await signIn(phone, "conflict")
  await signIn(pc, "conflict")
  const phonePage = phone.pages()[0] ?? await phone.newPage()
  const id = await createSynced(phonePage, baseline)
  const pcPage = pc.pages()[0] ?? await pc.newPage()
  await openRemote(pcPage, "Shared baseline", baseline)

  // Show the rows before composition starts; inspecting recovery must not blur IME.
  await openDocuments(phonePage)
  await phone.setOffline(true)
  const phoneEditor = phonePage.getByRole("textbox", { name: "Text" })
  await phoneEditor.evaluate(element => {
    ;(globalThis as typeof globalThis & { __conflictTextArea?: HTMLTextAreaElement })
      .__conflictTextArea = element as HTMLTextAreaElement
  })
  await phoneEditor.fill(phoneText)
  await expect(phonePage.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })).toBeVisible()
  await phoneEditor.press("End")
  await phoneEditor.pressSequentially("x")
  await phoneEditor.dispatchEvent("compositionstart", { data: "" })
  const composingText = `${phoneText}x`
  await expect(phoneEditor).toHaveValue(composingText)
  await phoneEditor.evaluate(element => {
    const textArea = element as HTMLTextAreaElement
    textArea.focus()
    textArea.setSelectionRange(2, 8)
  })

  await pcPage.getByRole("textbox", { name: "Text" }).fill(pcText)
  await expect.poll(async () => {
    const response = await pcPage.request.get(`${ORIGIN}/api/documents/${id}`, {
      headers: { "X-Loomark-Account": CONFLICT_ACCOUNT },
    })
    return response.json()
  }).toMatchObject({ id, revision: 2, text: pcText })
  await expectSynced(pcPage, id)

  await phone.setOffline(false)
  await phonePage.locator(".loomark-footer").getByRole("button", { name: "Retry sync" }).click()
  await expect(phoneEditor).toHaveValue(composingText)
  await expect(phonePage.getByRole("button", { name: "PC branch", exact: true }))
    .toBeVisible({ timeout: 20_000 })
  await expect(phonePage.getByRole("button", { name: "Phone branch", exact: true }))
    .toBeVisible()
  await expect.poll(() => phoneEditor.evaluate(element => (
    element === (globalThis as typeof globalThis & {
      __conflictTextArea?: HTMLTextAreaElement
    }).__conflictTextArea
  ))).toBe(true)
  expect(await phoneEditor.evaluate(element => {
    const textArea = element as HTMLTextAreaElement
    return [textArea.selectionStart, textArea.selectionEnd]
  })).toEqual([2, 8])
  await phoneEditor.dispatchEvent("compositionend", { data: "" })
  await nextRender(phonePage)
  await phoneEditor.press("Control+z")
  await expect(phoneEditor).toHaveValue(phoneText)
  await nextRender(phonePage)
  await phonePage.getByRole("button", { name: "Phone branch", exact: true }).click()
  await expect(phoneEditor).toHaveValue(phoneText)
  await phonePage.getByRole("button", { name: "PC branch", exact: true }).click()
  await expect(phoneEditor).toHaveValue(pcText)
  await closeProfile(phone)
  await closeProfile(pc)
})

test("switching accounts hides retained replicas and isolates guessed identities", async () => {
  const context = await openProfile("account-switch")
  await signIn(context, "accountA")
  const page = context.pages()[0] ?? await context.newPage()
  const firstId = await createSynced(page, "# Private A\n")
  const editor = page.getByRole("textbox", { name: "Text" })
  await openDocuments(page)

  const other = await signIn(context, "other")
  expect(other.id).toBe(OTHER_ACCOUNT)
  const pendingA = "# Private A\nPending while account changes\n"
  await editor.fill(pendingA)
  await expect(page.getByRole("button", { name: "Private A", exact: true })).toHaveCount(0)
  const guessed = await page.request.get(`${ORIGIN}/api/documents/${firstId}`, {
    headers: { "X-Loomark-Account": OTHER_ACCOUNT },
  })
  expect(guessed.status()).toBe(404)
  const guessedMutation = await page.request.delete(`${ORIGIN}/api/documents/${firstId}`, {
    headers: {
      "X-Loomark-Account": OTHER_ACCOUNT,
      "Content-Type": "application/json",
      Origin: ORIGIN,
    },
    data: { operationId: crypto.randomUUID(), baseRevision: 1 },
  })
  expect(guessedMutation.status()).toBe(409)

  await page.locator("#loomark-editor").getByRole("button", { name: "New document" }).click()
  await expect(editor).toHaveValue("")
  await editor.fill("# Private B\n")
  await openActions(page)
  // Private A's pending edit keeps retrying, so match Private B's own write.
  const mutation = page.waitForRequest(request =>
    request.method() === "PUT" &&
    request.url().startsWith(`${ORIGIN}/api/documents/`) &&
    (JSON.parse(request.postData() ?? "{}") as { text?: string }).text === "# Private B\n")
  await page.locator("#loomark-more-actions-content").getByRole("button", { name: "Sync", exact: true }).click()
  const otherId = (await mutation).url().slice(`${ORIGIN}/api/documents/`.length)
  await expectSynced(page, otherId)

  const original = await signIn(context, "accountA")
  expect(original.id).toBe(ACCOUNT_A)
  await page.reload()
  await openDocuments(page)
  const privateA = page.getByRole("button", { name: "Private A", exact: true })
  await expect(privateA).toBeVisible()
  await expect(page.getByRole("button", { name: "Private B", exact: true })).toHaveCount(0)
  await privateA.click()
  await expect(editor).toHaveValue(pendingA)
  await expectSynced(page, firstId)
  const unchanged = await page.request.get(`${ORIGIN}/api/documents/${firstId}`, {
    headers: { "X-Loomark-Account": ACCOUNT_A },
  })
  expect(await unchanged.json()).toMatchObject({ revision: 2, text: pendingA })
  await closeProfile(context)
})

async function watchChaosPage(page: Page) {
  const rejections = await watchUnhandledRejections(page)
  const pageErrors: string[] = []
  page.on("pageerror", error => pageErrors.push(error.message))
  return {
    async assertClean() {
      expect(await rejections.drain()).toEqual([])
      expect(pageErrors).toEqual([])
      const safetyFailures = await checkInvariants(page, [
        notBlank({ minText: 5 }),
        renderedGarbage(),
        prototypePollution(),
      ])
      expect(safetyFailures).toEqual([])
    },
  }
}

test("sync recovers from transient 503 and connection abort with a stable operationId", async () => {
  const context = await openProfile("chaos-transient-faults")
  await signIn(context, "chaos")
  const page = context.pages()[0] ?? await context.newPage()
  const monitor = await watchChaosPage(page)

  const id = await createSynced(page, "# Transient fault baseline\n")
  const operationIds: string[] = []
  captureMutationOperationIds(page, operationIds)

  const docUrl = new RegExp(`/api/documents/${id}$`)
  const statusFault = await applyFaults(page, {
    network: [
      faults.status(503, {
        urlPattern: docUrl,
        methods: ["PUT"],
        schedule: { decisions: ["inject", "pass"] },
        name: "put-503-once",
      }),
    ],
  })
  let abortFault: Awaited<ReturnType<typeof applyFaults>> | undefined

  try {
    const updated = "# Transient fault recovered\n503と切断を越えて同期\n"
    await page.getByRole("textbox", { name: "Text" }).fill(updated)

    const retry = page.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })
    await expect(retry).toBeVisible({ timeout: 15_000 })
    expect(statusFault.stats()).toEqual([
      expect.objectContaining({ rule: "put-503-once", injected: 1 }),
    ])
    await statusFault.dispose()

    abortFault = await applyFaults(page, {
      network: [
        faults.abort({
          urlPattern: docUrl,
          methods: ["PUT"],
          errorCode: "connectionreset",
          schedule: { decisions: ["inject", "pass"] },
          name: "put-abort-once",
        }),
      ],
    })
    await retry.click()
    await expect(retry).toBeVisible({ timeout: 15_000 })
    expect(abortFault.stats()).toEqual([
      expect.objectContaining({ rule: "put-abort-once", injected: 1 }),
    ])

    await retry.click()
    await expectSynced(page, id)
    const remote = await page.request.get(`${ORIGIN}/api/documents/${id}`, {
      headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
    })
    expect(await remote.json()).toMatchObject({ id, revision: 2, text: updated })
    expect(operationIds.length).toBeGreaterThanOrEqual(3)
    expect(new Set(operationIds).size).toBe(1)
    await monitor.assertClean()
  } finally {
    await statusFault.dispose()
    await abortFault?.dispose()
    await closeProfile(context)
  }
})

test("sync retry stays idempotent when response body parsing fails after server commit", async () => {
  const context = await openProfile("chaos-reject-body")
  await signIn(context, "chaos")
  const page = context.pages()[0] ?? await context.newPage()
  const monitor = await watchChaosPage(page)

  // Occurrence 0: initial create PUT passes; occurrence 1: edit PUT commits on
  // the Worker then rejects `response.arrayBuffer()`; occurrence 2: retry PUT passes.
  const faultSession = await applyFaults(page, {
    runtime: [
      faults.rejectBody({
        urlPattern: /\/api\/documents\//,
        methods: ["PUT"],
        consumers: ["arrayBuffer"],
        schedule: { decisions: ["pass", "inject", "pass"] },
        name: "put-reject-body-once",
      }),
    ],
  })

  try {
    const id = await createSynced(page, "# Reject-body baseline\n")
    const operationIds: string[] = []
    captureMutationOperationIds(page, operationIds)

    const updated = "# Committed before body rejection\n"
    await page.getByRole("textbox", { name: "Text" }).fill(updated)

    const retry = page.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })
    await expect(retry).toBeVisible({ timeout: 15_000 })

    // Server already committed revision 2 even though `response.arrayBuffer()` rejected.
    await expect.poll(async () => {
      const response = await page.request.get(`${ORIGIN}/api/documents/${id}`, {
        headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
      })
      return response.json()
    }).toMatchObject({ id, revision: 2, text: updated })

    await retry.click()
    await expectSynced(page, id)

    // Idempotent replay keeps revision at 2 with the same operationId.
    const afterRetry = await page.request.get(`${ORIGIN}/api/documents/${id}`, {
      headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
    })
    expect(await afterRetry.json()).toMatchObject({ id, revision: 2, text: updated })
    expect(operationIds.length).toBeGreaterThanOrEqual(2)
    expect(new Set(operationIds).size).toBe(1)
    expect(await faultSession.runtimeStats()).toEqual([
      expect.objectContaining({ rule: "put-reject-body-once", fired: 1 }),
    ])
    await monitor.assertClean()
  } finally {
    await faultSession.dispose()
    await closeProfile(context)
  }
})

test("delayed sync response does not clobber newer local edits typed in flight", async () => {
  const context = await openProfile("chaos-delayed-put")
  await signIn(context, "chaos")
  const page = context.pages()[0] ?? await context.newPage()
  const monitor = await watchChaosPage(page)

  const id = await createSynced(page, "# Delay baseline\n")
  const docUrl = new RegExp(`/api/documents/${id}$`)
  const faultSession = await applyFaults(page, {
    network: [
      faults.delay(1_500, {
        urlPattern: docUrl,
        methods: ["PUT"],
        schedule: { decisions: ["inject", "pass"] },
        name: "put-delay-once",
      }),
    ],
  })

  try {
    const editor = page.getByRole("textbox", { name: "Text" })
    const firstEdit = "# Slow in-flight edit\n"
    const secondEdit = "# Newer edit typed while slow PUT is in flight\n"

    const slowPutStarted = page.waitForRequest(request =>
      request.method() === "PUT" && request.url() === `${ORIGIN}/api/documents/${id}`)
    await editor.fill(firstEdit)
    await slowPutStarted

    // Type newer content before the 1.5s delayed PUT response arrives.
    await editor.fill(secondEdit)
    await expect(editor).toHaveValue(secondEdit)

    await expectSynced(page, id)
    await expect(editor).toHaveValue(secondEdit)
    const remote = await page.request.get(`${ORIGIN}/api/documents/${id}`, {
      headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
    })
    expect(await remote.json()).toMatchObject({ id, text: secondEdit })
    expect(faultSession.stats()).toEqual([
      expect.objectContaining({ rule: "put-delay-once", injected: 1 }),
    ])
    await monitor.assertClean()
  } finally {
    await faultSession.dispose()
    await closeProfile(context)
  }
})

test("corrupted 200 JSON receipt triggers retry and converges without error", async () => {
  const context = await openProfile("chaos-corrupt-receipt")
  await signIn(context, "chaos")
  const page = context.pages()[0] ?? await context.newPage()
  const monitor = await watchChaosPage(page)

  const id = await createSynced(page, "# Corrupt receipt baseline\n")
  const operationIds: string[] = []
  captureMutationOperationIds(page, operationIds)

  const docUrl = new RegExp(`/api/documents/${id}$`)
  const faultSession = await applyFaults(page, {
    network: [
      faults.status(200, {
        urlPattern: docUrl,
        methods: ["PUT"],
        body: "{truncated",
        contentType: "application/json",
        schedule: { decisions: ["inject", "pass"] },
        name: "put-corrupt-200-once",
      }),
    ],
  })

  try {
    const updated = "# Recovered from truncated 200 receipt\n"
    await page.getByRole("textbox", { name: "Text" }).fill(updated)

    const retry = page.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })
    await expect(retry).toBeVisible({ timeout: 15_000 })
    await retry.click()

    await expectSynced(page, id)
    const remote = await page.request.get(`${ORIGIN}/api/documents/${id}`, {
      headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
    })
    expect(await remote.json()).toMatchObject({ id, revision: 2, text: updated })
    expect(operationIds.length).toBeGreaterThanOrEqual(2)
    expect(new Set(operationIds).size).toBe(1)
    expect(faultSession.stats()).toEqual([
      expect.objectContaining({ rule: "put-corrupt-200-once", injected: 1 }),
    ])
    await monitor.assertClean()
  } finally {
    await faultSession.dispose()
    await closeProfile(context)
  }
})

test("synchronized deletion retry stays idempotent when response body read fails after commit", async () => {
  const context = await openProfile("chaos-delete-reject-body")
  await signIn(context, "chaos")
  const page = context.pages()[0] ?? await context.newPage()
  const monitor = await watchChaosPage(page)

  const faultSession = await applyFaults(page, {
    runtime: [
      faults.rejectBody({
        urlPattern: /\/api\/documents\//,
        methods: ["DELETE"],
        consumers: ["arrayBuffer"],
        schedule: { decisions: ["inject", "pass"] },
        name: "delete-reject-body-once",
      }),
    ],
  })

  try {
    const id = await createSynced(page, "# Delete reject-body proof\n")
    const deleteOperationIds: string[] = []
    page.on("request", request => {
      if (request.method() !== "DELETE" || !request.url().endsWith(`/api/documents/${id}`)) return
      const body = JSON.parse(request.postData() ?? "{}") as { operationId?: string }
      if (body.operationId) deleteOperationIds.push(body.operationId)
    })

    await openDocuments(page)
    const row = page.getByRole("button", { name: "Delete reject-body proof", exact: true }).locator("..")
    await row.getByRole("button", { name: 'Delete "Delete reject-body proof"', exact: true }).click()
    await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
    await expect(page.getByRole("button", { name: "Delete reject-body proof", exact: true })).toHaveCount(0)

    // Worker committed the deletion at revision 2 even though `arrayBuffer()` rejected.
    await expect.poll(async () => {
      const response = await page.request.get(`${ORIGIN}/api/documents`, {
        headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
      })
      const catalog = await response.json() as { documents: Array<{ id: string; revision: number; deleted: boolean }> }
      return catalog.documents.find(doc => doc.id === id)
    }).toMatchObject({ id, revision: 2, deleted: true })

    expect(await faultSession.runtimeStats()).toEqual([
      expect.objectContaining({ rule: "delete-reject-body-once", fired: 1 }),
    ])

    // Reloading replays the durable DELETE idempotently without bumping revision or resurrecting the doc.
    await page.reload()
    await openDocuments(page)
    await expect(page.getByRole("button", { name: "Delete reject-body proof", exact: true })).toHaveCount(0)
    await expect.poll(() => deleteOperationIds.length).toBeGreaterThanOrEqual(2)
    expect(new Set(deleteOperationIds).size).toBe(1)

    const afterReload = await page.request.get(`${ORIGIN}/api/documents`, {
      headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
    })
    const catalog = await afterReload.json() as { documents: Array<{ id: string; revision: number; deleted: boolean }> }
    expect(catalog.documents.find(doc => doc.id === id)).toMatchObject({ id, revision: 2, deleted: true })
    await monitor.assertClean()
  } finally {
    await faultSession.dispose()
    await closeProfile(context)
  }
})

test("catalog discovery faults (503, corrupt JSON, timed-out hang) keep local documents usable and recover", async () => {
  const seedContext = await openProfile("chaos-discovery-seed")
  await signIn(seedContext, "chaosDiscovery")
  const seedPage = seedContext.pages()[0] ?? await seedContext.newPage()
  const remoteText = "# Remote discovery target\nサーバー上の文書\n"
  await createSynced(seedPage, remoteText)
  await closeProfile(seedContext)

  const context = await openProfile("chaos-discovery-client")
  await signIn(context, "chaosDiscovery")
  const page = context.pages()[0] ?? await context.newPage()
  const monitor = await watchChaosPage(page)

  const catalogUrl = /\/api\/documents(?:\?.*)?$/
  const fault503 = await applyFaults(page, {
    network: [
      faults.status(503, {
        urlPattern: catalogUrl,
        methods: ["GET"],
        schedule: { decisions: ["inject", "pass"] },
        name: "catalog-503-once",
      }),
    ],
  })
  let faultCorrupt: Awaited<ReturnType<typeof applyFaults>> | undefined
  let faultHang: Awaited<ReturnType<typeof applyFaults>> | undefined

  try {
    // 1) Discovery 503 on startup: local editor remains usable without crashing.
    await openWelcome(page)
    const editor = page.getByRole("textbox", { name: "Text" })
    const localNote = "# Local note during discovery outage\n"
    await editor.fill(localNote)
    await expect(editor).toHaveValue(localNote)
    // Wait for debounced IndexedDB persistence before reloading.
    await openDocuments(page)
    await expect(page.getByRole("button", { name: "Local note during discovery outage", exact: true }))
      .toBeVisible({ timeout: 10_000 })
    await expect.poll(async () => {
      const records = await scanStoreRecords(page)
      return records.some(record =>
        typeof record.value === "string" && record.value.includes("Local note during discovery outage"))
    }, { timeout: 10_000 }).toBe(true)
    expect(fault503.stats()).toEqual([
      expect.objectContaining({ rule: "catalog-503-once", injected: 1 }),
    ])
    await fault503.dispose()

    // 2) Reload with corrupted 200 JSON catalog response: local note is preserved.
    faultCorrupt = await applyFaults(page, {
      network: [
        faults.status(200, {
          urlPattern: catalogUrl,
          methods: ["GET"],
          body: "{not-valid-json",
          contentType: "application/json",
          schedule: { decisions: ["inject", "pass"] },
          name: "catalog-corrupt-200-once",
        }),
      ],
    })
    await page.reload()
    await expect(editor).toHaveValue(localNote)
    expect(faultCorrupt.stats()).toEqual([
      expect.objectContaining({ rule: "catalog-corrupt-200-once", injected: 1 }),
    ])
    await faultCorrupt.dispose()

    // 3) Reload with hung catalog request that times out after 1.5s: still editable, no crash.
    faultHang = await applyFaults(page, {
      network: [
        faults.hang({
          urlPattern: catalogUrl,
          methods: ["GET"],
          releaseAfterMs: 1_500,
          schedule: { decisions: ["inject", "pass"] },
          name: "catalog-hang-once",
        }),
      ],
    })
    await page.reload()
    await expect(editor).toHaveValue(localNote)
    await expect.poll(() => faultHang!.stats()[0]?.injected ?? 0, { timeout: 10_000 }).toBe(1)
    await faultHang.dispose()

    // 4) Once catalog recovers, remote document is discovered cleanly alongside the local note.
    await page.reload()
    await openDocuments(page)
    const remoteRow = page.getByRole("button", { name: "Remote discovery target", exact: true })
    await expect(remoteRow).toBeVisible({ timeout: 20_000 })
    await remoteRow.click()
    await expect(editor).toHaveValue(remoteText)
    await monitor.assertClean()
  } finally {
    await fault503.dispose()
    await faultCorrupt?.dispose()
    await faultHang?.dispose()
    await closeProfile(context)
  }
})

test("two-device conflict under delayed and failing PUT preserves both branches", async () => {
  const baseline = "# Conflict chaos baseline\n"
  const deviceAText = "# Device A delayed branch\n"
  const deviceBText = "# Device B fast winner\n"

  const deviceA = await openProfile("chaos-conflict-a")
  const deviceB = await openProfile("chaos-conflict-b")
  await signIn(deviceA, "chaosConflict")
  await signIn(deviceB, "chaosConflict")
  const pageA = deviceA.pages()[0] ?? await deviceA.newPage()
  const pageB = deviceB.pages()[0] ?? await deviceB.newPage()
  const monitorA = await watchChaosPage(pageA)
  const monitorB = await watchChaosPage(pageB)

  const id = await createSynced(pageA, baseline)
  await openRemote(pageB, "Conflict chaos baseline", baseline)

  const docUrl = new RegExp(`/api/documents/${id}$`)
  const faultA = await applyFaults(pageA, {
    network: [
      faults.status(503, {
        urlPattern: docUrl,
        methods: ["PUT"],
        schedule: { decisions: ["inject", "pass"] },
        name: "conflict-a-503-once",
      }),
    ],
  })
  const faultB = await applyFaults(pageB, {
    network: [
      faults.delay(600, {
        urlPattern: docUrl,
        methods: ["PUT"],
        schedule: { decisions: ["inject", "pass"] },
        name: "conflict-b-delay-once",
      }),
    ],
  })

  try {
    // Device A edits while its PUT hits 503; Device B concurrently commits revision 2 under delay.
    await pageA.getByRole("textbox", { name: "Text" }).fill(deviceAText)
    const retryA = pageA.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })
    await expect(retryA).toBeVisible({ timeout: 15_000 })

    await pageB.getByRole("textbox", { name: "Text" }).fill(deviceBText)
    await expectSynced(pageB, id)
    await expect.poll(async () => {
      const response = await pageB.request.get(`${ORIGIN}/api/documents/${id}`, {
        headers: { "X-Loomark-Account": CHAOS_CONFLICT_ACCOUNT },
      })
      return response.json()
    }).toMatchObject({ id, revision: 2, text: deviceBText })

    // Device A retries into a real 409 conflict and must preserve both branches.
    await retryA.click()
    await openDocuments(pageA)
    await expect(pageA.getByRole("button", { name: "Device B fast winner", exact: true }))
      .toBeVisible({ timeout: 20_000 })
    await expect(pageA.getByRole("button", { name: "Device A delayed branch", exact: true }))
      .toBeVisible()
    await expect(pageA.getByRole("textbox", { name: "Text" })).toHaveValue(deviceAText)

    expect(faultA.stats()).toEqual([
      expect.objectContaining({ rule: "conflict-a-503-once", injected: 1 }),
    ])
    expect(faultB.stats()).toEqual([
      expect.objectContaining({ rule: "conflict-b-delay-once", injected: 1 }),
    ])
    await monitorA.assertClean()
    await monitorB.assertClean()
  } finally {
    await faultA.dispose()
    await faultB.dispose()
    await closeProfile(deviceA)
    await closeProfile(deviceB)
  }
})

async function checkInvariants(page: Page, checks: readonly Invariant[]): Promise<string[]> {
  const url = page.url()
  const failures: string[] = []
  for (const inv of checks) {
    const verdict = await inv.check({ page, url, errors: [], state: new Map() })
    if (verdict !== true) {
      failures.push(`${inv.name}: ${typeof verdict === "string" ? verdict : "failed"}`)
    }
  }
  return failures
}

test("model-driven fault coverage replays all Quint-derived sync plans", async () => {
  test.setTimeout(180_000)
  const plansDir = join(here, "model", "plans")
  const plans: FaultPlan[] = readdirSync(plansDir)
    .filter(file => file.endsWith(".plan.json"))
    .sort()
    .map(file => {
      const plan = JSON.parse(readFileSync(join(plansDir, file), "utf8")) as FaultPlan
      validatePlan(plan)
      return plan
    })
  expect(plans.length).toBe(7)

  const safetyChecks = [
    notBlank({ minText: 5 }),
    renderedGarbage(),
    prototypePollution(),
  ]
  const typedText = "# Model-driven sync proof\nVerified by Quint + chaosbringer\n"

  const results = await runPlans(plans, {
    baseUrl: `${ORIGIN}/__e2e__/enter?account=chaosModel&reset=1`,
    statusCode: 503,
    settleMs: 1_200,
    quiescenceMs: 500,
    asyncDrainCapMs: 1_500,
    rules: {
      account: { urlPattern: /\/api\/account(\?|$)/, methods: ["GET"] },
      discover: { urlPattern: /\/api\/documents(\?|$)/, methods: ["GET"] },
      put: { urlPattern: /\/api\/documents\/[^/?]+(\?|$)/, methods: ["PUT"] },
    },
    action: async (page) => {
      await page.getByRole("link", { name: /^Welcome to Loomark/ }).click()
      const editor = page.getByRole("textbox", { name: "Text" })
      await expect(editor).toBeVisible()
      await expect(editor).toHaveValue(/Welcome to Loomark/)
      await editor.fill(typedText)
      await expect(editor).toHaveValue(typedText)

      const toggle = page.getByRole("button", { name: "More actions" })
      if (await toggle.getAttribute("aria-expanded") !== "true") await toggle.click()
      const syncButton = page.locator("#loomark-more-actions-content").getByRole("button", { name: "Sync", exact: true })
      const canSync = await syncButton.waitFor({ state: "visible", timeout: 2_000 }).then(() => true, () => false)
      if (canSync) {
        await syncButton.click()
        const retry = page.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })
        for (let attempt = 0; attempt < 3; attempt += 1) {
          const d1 = await fetch(`${ORIGIN}/__e2e__/state?account=chaosModel`).then(r => r.json()) as {
            documentCount: number
          }
          if (d1.documentCount >= 1) break
          const retryVisible = await retry.waitFor({ state: "visible", timeout: 2_000 }).then(() => true, () => false)
          if (retryVisible) await retry.click()
        }
      }
    },
    uiProbe: async (page) => {
      // Pure DOM probe — never peeks at D1 or backend state.
      const footer = page.locator(".loomark-footer")
      if (await footer.getByRole("button", { name: "Retry sync" }).isVisible().catch(() => false)) {
        return "retrying"
      }
      const footerText = (await footer.textContent()) ?? ""
      if (footerText.includes("Sync paused")) return "paused"
      if (footerText.includes("Not saved")) return "unsaved"
      const toggle = page.getByRole("button", { name: "More actions" })
      if (await toggle.getAttribute("aria-expanded") !== "true") await toggle.click()
      const menu = page.locator("#loomark-more-actions-content")
      const signedIn = await menu.getByRole("button", { name: "Sign out", exact: true }).isVisible().catch(() => false)
      if (!signedIn) return "local-only"
      const syncPending = await menu.getByRole("button", { name: "Sync", exact: true }).isVisible().catch(() => false)
      return syncPending ? "local-only" : "synced"
    },
    stateProbe: async (page) => {
      const d1 = await fetch(`${ORIGIN}/__e2e__/state?account=chaosModel`).then(r => r.json()) as {
        documentCount: number
        receiptCount: number
        texts: string[]
      }
      const editorValue = await page.getByRole("textbox", { name: "Text" }).inputValue()
      return {
        serverSaved: d1.documentCount === 1 && d1.texts.some(text => text.includes("Model-driven sync proof")),
        receiptCount: d1.receiptCount,
        localUsable: editorValue.includes("Model-driven sync proof"),
      }
    },
    uiInvariants: {
      "*": async (page) => {
        const failures = await checkInvariants(page, safetyChecks)
        return failures.length > 0 ? failures.join("; ") : undefined
      },
    },
  })

  const coverage = aggregateCoverage(results, { spec: "tests/model/sync_faults.qnt" })
  const summary = formatModelCoverage(coverage)
  expect(modelRunPassed(coverage), summary).toBe(true)
})

test("adversarial remote payloads preserve data safety invariants without XSS or garbage", async () => {
  const seedContext = await openProfile("chaos-safety-seed")
  await signIn(seedContext, "chaosSafety")
  const seedPage = seedContext.pages()[0] ?? await seedContext.newPage()
  const hostileMarkdown = '# Hostile payload\n<img src=x onerror="window.__chaosXss=1">\n[trap](javascript:window.__chaosXss=1)\n'
  const id = await createSynced(seedPage, hostileMarkdown)
  await closeProfile(seedContext)

  const context = await openProfile("chaos-safety-client")
  await signIn(context, "chaosSafety")
  const page = context.pages()[0] ?? await context.newPage()
  const rejections = await watchUnhandledRejections(page)
  const pageErrors: string[] = []
  page.on("pageerror", error => pageErrors.push(error.message))

  const catalogUrl = /\/api\/documents(?:\?.*)?$/
  const protoPollutionBody =
    '{"__proto__":{"polluted":"yes"},"documents":[{"id":null,"revision":"NaN","deleted":false,"preview":null}],"next":null}'
  const faultSession = await applyFaults(page, {
    network: [
      faults.status(200, {
        urlPattern: catalogUrl,
        methods: ["GET"],
        body: protoPollutionBody,
        contentType: "application/json",
        schedule: { decisions: ["inject", "pass"] },
        name: "catalog-hostile-json-once",
      }),
    ],
  })

  try {
    // 1) Hostile prototype-pollution + null/NaN catalog payload must not pollute or render garbage.
    await openWelcome(page)
    expect(faultSession.stats()).toEqual([
      expect.objectContaining({ rule: "catalog-hostile-json-once", injected: 1 }),
    ])
    const hostileCatalogFailures = await checkInvariants(page, [
      ...dataSafety({ markers: ["__chaosXss"] }),
      notBlank({ minText: 5 }),
    ])
    expect(hostileCatalogFailures).toEqual([])

    // 2) Reload cleanly to open the real remote document carrying XSS/javascript: payloads.
    await page.reload()
    await openDocuments(page)
    const row = page.getByRole("button", { name: "Hostile payload", exact: true })
    await expect(row).toBeVisible({ timeout: 20_000 })
    await row.click()
    await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(hostileMarkdown)

    const renderedFailures = await checkInvariants(page, [
      ...dataSafety({ markers: ["__chaosXss"] }),
      notBlank({ minText: 5 }),
    ])
    expect(renderedFailures).toEqual([])
    const xssTriggered = await page.evaluate(() => Boolean((window as unknown as { __chaosXss?: unknown }).__chaosXss))
    expect(xssTriggered).toBe(false)
    expect(await rejections.drain()).toEqual([])
    expect(pageErrors).toEqual([])
    expect(id).toBeTruthy()
  } finally {
    await faultSession.dispose()
    await closeProfile(context)
  }
})

test("session expiry (401) preserves local edits and 422 rotates operationId", async () => {
  const context = await openProfile("chaos-auth-401-422")
  await signIn(context, "chaosAuth")
  const page = context.pages()[0] ?? await context.newPage()
  const rejections = await watchUnhandledRejections(page)
  const pageErrors: string[] = []
  page.on("pageerror", error => pageErrors.push(error.message))

  const id = await createSynced(page, "# Auth chaos baseline\n")
  const docUrl = new RegExp(`/api/documents/${id}$`)

  // 1) Inject 401 session expiry on PUT: local edit must stay intact with zero unhandled rejections.
  const fault401 = await applyFaults(page, {
    network: [
      faults.status(401, {
        urlPattern: docUrl,
        methods: ["PUT"],
        body: JSON.stringify({ error: "sign_in_required" }),
        contentType: "application/json",
        schedule: { decisions: ["inject", "pass"] },
        name: "put-401-once",
      }),
    ],
  })
  let fault422: Awaited<ReturnType<typeof applyFaults>> | undefined

  try {
    const editDuring401 = "# Preserved across 401 session expiry\n"
    await page.getByRole("textbox", { name: "Text" }).fill(editDuring401)
    await expect.poll(() => fault401.stats()[0]?.injected ?? 0, { timeout: 15_000 }).toBe(1)
    await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(editDuring401)
    await fault401.dispose()

    // Re-establish session and reload so the durable local edit converges to D1.
    await signIn(context, "chaosAuth")
    await page.reload()
    await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(editDuring401)
    await expectSynced(page, id)

    // 2) Inject 422 OperationRejected on PUT: Loomark retires the rejected operationId,
    // rotates to a fresh operationId (unlike 503 which reuses the same one), and converges cleanly.
    const opIdsAfter422: string[] = []
    page.on("request", request => {
      if (request.method() === "PUT" && request.url().endsWith(`/api/documents/${id}`)) {
        const body = JSON.parse(request.postData() ?? "{}") as { operationId?: string }
        if (body.operationId) opIdsAfter422.push(body.operationId)
      }
    })
    fault422 = await applyFaults(page, {
      network: [
        faults.status(422, {
          urlPattern: docUrl,
          methods: ["PUT"],
          body: JSON.stringify({ error: "invalid_operation" }),
          contentType: "application/json",
          schedule: { decisions: ["inject", "pass"] },
          name: "put-422-once",
        }),
      ],
    })
    const editDuring422 = "# Rotated operationId after 422\n"
    await page.getByRole("textbox", { name: "Text" }).fill(editDuring422)
    await expect.poll(() => fault422!.stats()[0]?.injected ?? 0, { timeout: 15_000 }).toBe(1)
    await expectSynced(page, id)
    expect(opIdsAfter422.length).toBe(2)
    expect(new Set(opIdsAfter422).size).toBe(2)

    const remote = await page.request.get(`${ORIGIN}/api/documents/${id}`, {
      headers: { "X-Loomark-Account": CHAOS_AUTH_ACCOUNT },
    })
    expect(await remote.json()).toMatchObject({ id, text: editDuring422 })
    expect(await rejections.drain()).toEqual([])
    expect(pageErrors).toEqual([])
  } finally {
    await fault401.dispose()
    await fault422?.dispose()
    await closeProfile(context)
  }
})

test("browser offline edit persists locally and converges automatically when back online", async () => {
  const context = await openProfile("chaos-offline-recovery")
  await signIn(context, "chaosOffline")
  const page = context.pages()[0] ?? await context.newPage()
  const rejections = await watchUnhandledRejections(page)
  const pageErrors: string[] = []
  page.on("pageerror", error => pageErrors.push(error.message))

  try {
    const id = await createSynced(page, "# Online baseline\n")
    const offlineText = "# Written while browser was offline\n"

    await context.setOffline(true)
    await page.getByRole("textbox", { name: "Text" }).fill(offlineText)
    await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(offlineText)

    // Wait for local IndexedDB persistence while completely offline.
    await expect.poll(async () => {
      const records = await scanStoreRecords(page)
      return records.some(record =>
        typeof record.value === "string" && record.value.includes("Written while browser was offline"))
    }, { timeout: 10_000 }).toBe(true)

    const retry = page.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })
    await expect(retry).toBeVisible({ timeout: 15_000 })

    // Restore connectivity and converge to D1.
    await context.setOffline(false)
    await retry.click()
    await expectSynced(page, id)

    const remote = await page.request.get(`${ORIGIN}/api/documents/${id}`, {
      headers: { "X-Loomark-Account": CHAOS_OFFLINE_ACCOUNT },
    })
    expect(await remote.json()).toMatchObject({ id, revision: 2, text: offlineText })
    expect(await rejections.drain()).toEqual([])
    expect(pageErrors).toEqual([])
  } finally {
    await context.setOffline(false).catch(() => {})
    await closeProfile(context)
  }
})

test("server-side D1 failure exercises Worker catch path without leaking internals and recovers", async () => {
  const context = await openProfile("chaos-server-d1")
  await signIn(context, "chaosServer")
  const page = context.pages()[0] ?? await context.newPage()
  const monitor = await watchChaosPage(page)

  try {
    const id = await createSynced(page, "# Server D1 baseline\n")
    const operationIds: string[] = []
    captureMutationOperationIds(page, operationIds)

    const faultResponse = await page.request.post(`${ORIGIN}/__e2e__/fault-next-d1`)
    expect(faultResponse.status()).toBe(204)

    const wireResponses: Array<{ status: number; body: string; cacheControl: string | null }> = []
    page.on("response", async response => {
      if (response.request().method() === "PUT" && response.url().endsWith(`/api/documents/${id}`)) {
        wireResponses.push({
          status: response.status(),
          body: await response.text().catch(() => ""),
          cacheControl: response.headers()["cache-control"] ?? null,
        })
      }
    })

    const updated = "# Recovered after real Worker D1 exception\n"
    await page.getByRole("textbox", { name: "Text" }).fill(updated)

    const retry = page.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })
    await expect(retry).toBeVisible({ timeout: 15_000 })
    await expect.poll(() => wireResponses.length).toBeGreaterThanOrEqual(1)

    // Verify the Worker's catch block redacted internal SQL/D1 error details.
    const failed = wireResponses[0]!
    expect(failed.status).toBe(503)
    expect(failed.cacheControl).toBe("no-store")
    expect(JSON.parse(failed.body)).toEqual({ error: "account_unavailable" })
    expect(failed.body).not.toContain("D1_ERROR")
    expect(failed.body).not.toContain("SECRET_SQL_TOKEN")

    // Retry reuses the same operationId and converges cleanly.
    await retry.click()
    await expectSynced(page, id)
    expect(operationIds.length).toBeGreaterThanOrEqual(2)
    expect(new Set(operationIds).size).toBe(1)

    const remote = await page.request.get(`${ORIGIN}/api/documents/${id}`, {
      headers: { "X-Loomark-Account": CHAOS_SERVER_ACCOUNT },
    })
    expect(await remote.json()).toMatchObject({ id, revision: 2, text: updated })
    await monitor.assertClean()
  } finally {
    await closeProfile(context)
  }
})

test("exploratory chaos crawl with storage wipe and API faults preserves data safety", async () => {
  test.setTimeout(90_000)
  const result = await chaos({
    baseUrl: `${ORIGIN}/__e2e__/enter?account=chaosCrawl&reset=1`,
    seed: 42,
    maxPages: 1,
    maxActionsPerPage: 12,
    strict: true,
    excludePatterns: ["/api/auth/", "accounts\\.google\\.com"],
    faultInjection: [
      faults.status(503, {
        urlPattern: /\/api\/documents/,
        probability: 0.25,
        name: "crawl-documents-503",
      }),
      faults.delay(200, {
        urlPattern: /\/api\/documents/,
        probability: 0.25,
        name: "crawl-documents-delay",
      }),
    ],
    lifecycleFaults: [
      faults.clearStorage({
        scopes: ["localStorage"],
        probability: 0.35,
        name: "crawl-clear-local-storage",
      }),
    ],
    invariants: [
      ...dataSafety(),
      notBlank({ minText: 5 }),
    ],
  })

  expect(result.report.actions.length).toBeGreaterThan(0)
  expect(result.report.summary.jsExceptions).toBe(0)
  expect(result.report.summary.unhandledRejections).toBe(0)
  expect(result.report.summary.invariantViolations).toBe(0)
  expect(result.passed).toBe(true)
})

test("clock skew runtime fault (+24h) does not break sync persistence", async () => {
  const context = await openProfile("chaos-clock-skew")
  await signIn(context, "chaos")
  const page = context.pages()[0] ?? await context.newPage()
  const monitor = await watchChaosPage(page)

  const faultSession = await applyFaults(page, {
    runtime: [
      faults.clockSkew(86_400_000, {
        name: "clock-skew-plus-24h",
      }),
    ],
  })

  try {
    const id = await createSynced(page, "# Skewed clock baseline\n")
    const updated = "# Edited under +24h clock skew\n"
    await page.getByRole("textbox", { name: "Text" }).fill(updated)
    await expectSynced(page, id)

    const remote = await page.request.get(`${ORIGIN}/api/documents/${id}`, {
      headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
    })
    expect(await remote.json()).toMatchObject({ id, revision: 2, text: updated })
    expect(await faultSession.runtimeStats()).toEqual([
      expect.objectContaining({ rule: "clock-skew-plus-24h", fired: expect.any(Number) }),
    ])
    const fired = (await faultSession.runtimeStats())[0]?.fired ?? 0
    expect(fired).toBeGreaterThan(0)
    await monitor.assertClean()
  } finally {
    await faultSession.dispose()
    await closeProfile(context)
  }
})
