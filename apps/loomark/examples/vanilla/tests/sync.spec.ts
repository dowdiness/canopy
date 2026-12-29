import { expect, test, chromium, type BrowserContext, type Page } from "@playwright/test"
import { spawn, type ChildProcess } from "node:child_process"
import { once } from "node:events"
import { mkdtemp, rm } from "node:fs/promises"
import { tmpdir } from "node:os"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { registerSyncChaosTests } from "./sync-chaos"
import { registerCliTests } from "./sync-cli"
import { registerCliTokenTests } from "./sync-cli-tokens"
import {
  ORIGIN,
  captureMutationOperationIds,
  createSynced,
  expectSynced,
  openActions,
  openDocuments,
  openRemote,
  openWelcome,
  WELCOME_PATTERN,
  readStoredDocumentTexts,
  type SyncAccount,
  type SyncHarness,
} from "./sync-harness"
import { registerSyncModelTests } from "./sync-model"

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
  account: SyncAccount,
  options?: { reset?: boolean },
) {
  const response = await context.request.post(`${ORIGIN}/__e2e__/session`, {
    data: { account, ...(options?.reset ? { reset: true } : {}) },
  })
  expect(response.status()).toBe(200)
  return response.json() as Promise<{ id: string; name: string }>
}

async function nextRender(page: Page): Promise<void> {
  await page.evaluate(() => new Promise<void>(resolve => {
    requestAnimationFrame(() => requestAnimationFrame(() => resolve()))
  }))
}

const harness: SyncHarness = { openProfile, closeProfile, signIn }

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
  const account = await signIn(phone, "primary", { reset: true })
  let page = phone.pages()[0] ?? await phone.newPage()
  captureMutationOperationIds(page, operationIds)
  await openWelcome(page)
  const editor = page.getByRole("textbox", { name: "Text" })
  await editor.fill(exact)
  await openActions(page)
  const sync = page.locator("#loomark-more-actions-content").getByRole("button", { name: "Sync", exact: true })
  await expect(sync).toBeVisible()
  expect((await page.request.post(`${ORIGIN}/__e2e__/mutation-faults`, {
    data: { faults: ["lose-response"] },
  })).status()).toBe(200)
  await sync.click()
  await expect(page.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })).toBeVisible()
  const committed = await page.request.get(`${ORIGIN}/api/documents`, {
    headers: { "X-Loomark-Account": account.id },
  })
  const catalog = await committed.json() as { documents: Array<{ id: string; revision: number }> }
  expect(catalog).toMatchObject({ documents: [{ id: expect.any(String), revision: 1 }] })
  const id = catalog.documents[0].id
  await closeProfile(phone)

  await restartWorker()

  const pc = await openProfile("restart-pc")
  await signIn(pc, "primary")
  const pcPage = pc.pages()[0] ?? await pc.newPage()
  const persisted = await pcPage.request.get(`${ORIGIN}/api/documents`, {
    headers: { "X-Loomark-Account": account.id },
  })
  expect(await persisted.json()).toMatchObject({ documents: [{ revision: 1 }] })
  await openRemote(pcPage, "Restart proof", exact)
  await expectSynced(pcPage, id)
  await closeProfile(pc)

  phone = await openProfile("restart-phone", true)
  await signIn(phone, "primary")
  page = phone.pages()[0] ?? await phone.newPage()
  captureMutationOperationIds(page, operationIds)
  await openRemote(page, "Restart proof", exact)
  await expectSynced(page, id)
  const remote = await page.request.get(`${ORIGIN}/api/documents`, {
    headers: { "X-Loomark-Account": account.id },
  })
  expect(await remote.json()).toMatchObject({ documents: [{ revision: 1 }] })
  expect(operationIds).toHaveLength(2)
  expect(operationIds[1]).toBe(operationIds[0])
})

test("synchronized deletion survives a lost response and restart", async () => {
  const operationIds: string[] = []
  let context = await openProfile("deletion")
  const account = await signIn(context, "primary", { reset: true })
  let page = context.pages()[0] ?? await context.newPage()
  const id = await createSynced(page, "# Delete proof\n")
  captureMutationOperationIds(page, operationIds, { kind: "Delete" })

  expect((await page.request.post(`${ORIGIN}/__e2e__/mutation-faults`, {
    data: { faults: ["lose-response"] },
  })).status()).toBe(200)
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
      headers: { "X-Loomark-Account": account.id },
    })
    return response.json()
  }).toMatchObject({ documents: [{ id, revision: 2, deleted: true }] })
  await closeProfile(context)

  await restartWorker()

  context = await openProfile("deletion")
  await signIn(context, "primary")
  page = context.pages()[0] ?? await context.newPage()
  captureMutationOperationIds(page, operationIds, { kind: "Delete" })
  await page.goto("/")
  await openDocuments(page)
  await expect(page.getByRole("button", { name: "Delete proof", exact: true })).toHaveCount(0)
  await expect.poll(() => operationIds.length).toBe(2)
  expect(operationIds[1]).toBe(operationIds[0])
  await closeProfile(context)

  const fresh = await openProfile("deletion-fresh")
  await signIn(fresh, "primary")
  const freshPage = fresh.pages()[0] ?? await fresh.newPage()
  await freshPage.goto("/")
  await openDocuments(freshPage)
  await expect(freshPage.getByRole("button", { name: "Delete proof", exact: true }))
    .toHaveCount(0)
})

test("a file moved elsewhere disturbs neither typing nor deletion", async () => {
  const context = await openProfile("moved")
  const account = await signIn(context, "primary", { reset: true })
  const page = context.pages()[0] ?? await context.newPage()
  const id = await createSynced(page, "# Move proof\n")
  const headers = { "X-Loomark-Account": account.id, Origin: ORIGIN }
  const read = async () => (await page.request.get(`${ORIGIN}/api/documents/${id}`, { headers })).json()
  const move = async (baseRevision: number, path: string) => {
    const answer = await page.request.put(`${ORIGIN}/api/documents/${id}`, {
      headers, data: { id: crypto.randomUUID(), change: ["Move", baseRevision, path] },
    })
    expect(answer.status()).toBe(200)
  }

  await move(1, "notes/plan.md")
  const edited = "# Move proof\nedited after the move\n"
  await page.getByRole("textbox", { name: "Text" }).fill(edited)
  await expect.poll(read).toMatchObject({ revision: 3, text: edited, path: "notes/plan.md" })
  // The welcome document became this one, so a recovery would be a second text.
  expect(await readStoredDocumentTexts(page)).toEqual([edited])

  await move(3, "archive/plan.md")
  await openDocuments(page)
  await page.getByRole("button", { name: 'Delete "Move proof"', exact: true }).click()
  await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
  await expect.poll(read).toEqual({ id, revision: 5, text: null, deleted: true })
})

test("of a line that two devices changed, the one being written counts, and no document is added", async () => {
  const baseline = "# Shared baseline\n"
  const phoneText = "# Phone branch\nオフラインの編集\n"
  const pcText = "# PC branch\nサーバー側の編集\n"
  const phone = await openProfile("conflict-phone")
  const pc = await openProfile("conflict-pc")
  const account = await signIn(phone, "primary", { reset: true })
  await signIn(pc, "primary")
  const phonePage = phone.pages()[0] ?? await phone.newPage()
  const id = await createSynced(phonePage, baseline)
  const pcPage = pc.pages()[0] ?? await pc.newPage()
  await openRemote(pcPage, "Shared baseline", baseline)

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
      headers: { "X-Loomark-Account": account.id },
    })
    return response.json()
  }).toMatchObject({ id, revision: 2, text: pcText })
  await expectSynced(pcPage, id)

  await phone.setOffline(false)
  await phonePage.locator(".loomark-footer").getByRole("button", { name: "Retry sync" }).click()
  await expect.poll(async () => {
    const response = await phonePage.request.get(`${ORIGIN}/api/documents/${id}`, {
      headers: { "X-Loomark-Account": account.id },
    })
    return response.json()
  }, { timeout: 20_000 }).toMatchObject({ id, revision: 3, text: composingText })
  await expect(phoneEditor).toHaveValue(composingText)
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
  await expect.poll(async () => {
    const response = await phonePage.request.get(`${ORIGIN}/api/documents/${id}`, {
      headers: { "X-Loomark-Account": account.id },
    })
    return response.json()
  }, { timeout: 20_000 }).toMatchObject({ id, revision: 4, text: phoneText })
  // A device looks at the cloud when the person comes back to it.
  await pcPage.evaluate(() => document.dispatchEvent(new Event("visibilitychange")))
  await pcPage.getByRole("button", { name: "Open update", exact: true }).click()
  await expect(pcPage.getByRole("textbox", { name: "Text" })).toHaveValue(phoneText, { timeout: 20_000 })
  expect(await readStoredDocumentTexts(phonePage)).toEqual([phoneText])
  // This browser also has its welcome document.
  expect((await readStoredDocumentTexts(pcPage)).filter(text => !WELCOME_PATTERN.test(text)))
    .toEqual([phoneText])
})

test("switching accounts hides retained replicas and isolates guessed identities", async () => {
  const context = await openProfile("account-switch")
  const primary = await signIn(context, "primary", { reset: true })
  const page = context.pages()[0] ?? await context.newPage()
  const firstId = await createSynced(page, "# Private A\n")
  const editor = page.getByRole("textbox", { name: "Text" })
  await openDocuments(page)

  const secondary = await signIn(context, "secondary", { reset: true })
  expect(secondary.id).not.toBe(primary.id)
  const pendingA = "# Private A\nPending while account changes\n"
  await editor.fill(pendingA)
  await expect(page.getByRole("button", { name: "Private A", exact: true })).toHaveCount(0)
  const guessed = await page.request.get(`${ORIGIN}/api/documents/${firstId}`, {
    headers: { "X-Loomark-Account": secondary.id },
  })
  expect(guessed.status()).toBe(404)
  const guessedMutation = await page.request.put(`${ORIGIN}/api/documents/${firstId}`, {
    headers: {
      "X-Loomark-Account": secondary.id,
      "Content-Type": "application/json",
      Origin: ORIGIN,
    },
    data: { id: crypto.randomUUID(), change: ["Delete", 1] },
  })
  expect(guessedMutation.status()).toBe(409)

  await page.locator("#loomark-editor").getByRole("button", { name: "New document" }).click()
  // The text was empty before, too, so it does not show that the new one is here.
  await nextRender(page)
  await editor.fill("# Private B\n")
  await openActions(page)
  // Private A's pending edit keeps retrying, so match Private B's own write.
  const mutation = page.waitForRequest(request =>
    request.method() === "PUT" &&
    request.url().startsWith(`${ORIGIN}/api/documents/`) &&
    (request.postDataJSON() as { change: unknown[] }).change[1] === "# Private B\n")
  await page.locator("#loomark-more-actions-content").getByRole("button", { name: "Sync", exact: true }).click()
  const otherId = (await mutation).url().slice(`${ORIGIN}/api/documents/`.length)
  await expectSynced(page, otherId)

  const resumed = await signIn(context, "primary")
  expect(resumed.id).toBe(primary.id)
  await page.reload()
  await openDocuments(page)
  const privateA = page.getByRole("button", { name: "Private A", exact: true })
  await expect(privateA).toBeVisible()
  await expect(page.getByRole("button", { name: "Private B", exact: true })).toHaveCount(0)
  await privateA.click()
  await expect(editor).toHaveValue(pendingA)
  await expectSynced(page, firstId)
  const unchanged = await page.request.get(`${ORIGIN}/api/documents/${firstId}`, {
    headers: { "X-Loomark-Account": primary.id },
  })
  expect(await unchanged.json()).toMatchObject({ revision: 2, text: pendingA })
})

registerSyncModelTests()
registerSyncChaosTests(harness)
registerCliTokenTests(harness)
registerCliTests(harness)
