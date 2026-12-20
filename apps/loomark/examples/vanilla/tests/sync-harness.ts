import { expect, type BrowserContext, type Page } from "@playwright/test"
import {
  notBlank,
  prototypePollution,
  renderedGarbage,
  watchUnhandledRejections,
  type Invariant,
} from "chaosbringer"
import { SOURCE_KEY_PREFIX, scanStoreRecords } from "./document-store"

export const ORIGIN = "http://127.0.0.1:4327"
const WELCOME_PATTERN = /^# Welcome to Loomark\n/
const REPLICA_KEY_PREFIX = "replica/"

export type SyncAccount = "primary" | "secondary"

export const BASE_SAFETY_INVARIANTS: readonly Invariant[] = [
  notBlank({ minText: 5 }),
  renderedGarbage(),
  prototypePollution(),
]

export interface SyncHarness {
  openProfile(name: string, mobile?: boolean): Promise<BrowserContext>
  closeProfile(context: BrowserContext): Promise<void>
  signIn(
    context: BrowserContext,
    account: SyncAccount,
    options?: { reset?: boolean },
  ): Promise<{ id: string; name: string }>
}

export async function checkInvariants(page: Page, checks: readonly Invariant[]): Promise<string[]> {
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

export async function watchChaosPage(page: Page) {
  const rejections = await watchUnhandledRejections(page)
  const pageErrors: string[] = []
  page.on("pageerror", error => pageErrors.push(error.message))
  return {
    async assertClean(extraInvariants: readonly Invariant[] = []): Promise<void> {
      expect(await rejections.drain()).toEqual([])
      expect(pageErrors).toEqual([])
      const failures = await checkInvariants(page, [...BASE_SAFETY_INVARIANTS, ...extraInvariants])
      expect(failures).toEqual([])
    },
  }
}

export function captureMutationOperationIds(
  page: Page,
  operationIds: string[],
  options?: { method?: "PUT" | "DELETE"; documentId?: string },
): void {
  page.on("request", request => {
    const method = request.method()
    if (options?.method ? method !== options.method : method !== "PUT" && method !== "DELETE") return
    const matchesUrl = options?.documentId
      ? request.url().endsWith(`/api/documents/${options.documentId}`)
      : request.url().startsWith(`${ORIGIN}/api/documents/`)
    if (!matchesUrl) return
    const body = JSON.parse(request.postData() ?? "{}") as { operationId?: string }
    if (body.operationId) operationIds.push(body.operationId)
  })
}

function decodeReplicaCurrentText(value: unknown): string | null {
  if (typeof value !== "string" || !value.startsWith("loomark-replica\n")) return null
  const lengthStart = "loomark-replica\n".length
  const lengthEnd = value.indexOf("\n", lengthStart)
  if (lengthEnd < 0) return null
  const headerLength = Number(value.slice(lengthStart, lengthEnd))
  if (!Number.isSafeInteger(headerLength) || headerLength < 0) return null
  const headerStart = lengthEnd + 1
  const header = JSON.parse(value.slice(headerStart, headerStart + headerLength)) as {
    state?: { kind?: unknown; current?: unknown }
    text_lengths?: unknown
  }
  if (
    header.state?.kind !== "live"
    || !Number.isSafeInteger(header.state.current)
    || !Array.isArray(header.text_lengths)
    || !header.text_lengths.every(length => Number.isSafeInteger(length) && length >= 0)
  ) return null
  const current = header.state.current as number
  const lengths = header.text_lengths as number[]
  if (current < 0 || current >= lengths.length) return null
  const start = headerStart + headerLength
    + lengths.slice(0, current).reduce((sum, length) => sum + length, 0)
  return value.slice(start, start + lengths[current])
}

export async function readStoredDocumentTexts(page: Page): Promise<string[]> {
  const records = await scanStoreRecords(page)
  const texts: string[] = []
  for (const record of records) {
    if (typeof record.key !== "string" || typeof record.value !== "string") continue
    if (record.key.startsWith(SOURCE_KEY_PREFIX)) {
      const parsed = JSON.parse(record.value) as { text?: unknown }
      if (typeof parsed.text === "string") texts.push(parsed.text)
    } else if (record.key.startsWith(REPLICA_KEY_PREFIX)) {
      const text = decodeReplicaCurrentText(record.value)
      if (text !== null) texts.push(text)
    }
  }
  return texts
}

export async function openActions(page: Page): Promise<void> {
  const toggle = page.getByRole("button", { name: "More actions" })
  if (await toggle.getAttribute("aria-expanded") !== "true") await toggle.click()
  await expect(page.locator("#loomark-more-actions-content")).toBeVisible()
}

export async function openDocuments(page: Page): Promise<void> {
  const toggle = page.getByRole("button", { name: "Toggle documents" })
  await expect(toggle).toBeVisible()
  if (await toggle.getAttribute("aria-expanded") === "false") await toggle.click()
  await expect(toggle).toHaveAttribute("aria-expanded", "true")
}

// Wait for the Welcome card transition and initial IndexedDB repository seed to complete
// before typing, so startup initialization cannot race with user edits.
export async function openWelcomeFromIndex(page: Page): Promise<void> {
  await page.getByRole("link", { name: /^Welcome to Loomark/ }).click()
  await expect(page.locator("#loomark-index")).toBeHidden()
  const editor = page.locator("#loomark-editor:not([inert]) #loomark-text")
  await expect(editor).toBeVisible()
  await expect(editor).toHaveValue(WELCOME_PATTERN)
  await expect.poll(async () =>
    (await readStoredDocumentTexts(page)).some(text => WELCOME_PATTERN.test(text)),
  ).toBe(true)
}

export async function openWelcome(page: Page): Promise<void> {
  await page.goto("/")
  await openWelcomeFromIndex(page)
}

export async function expectSynced(page: Page, documentId: string): Promise<void> {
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

export async function createSynced(page: Page, text: string): Promise<string> {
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

export async function openRemote(page: Page, name: string, text: string): Promise<void> {
  await page.goto("/")
  await openDocuments(page)
  const row = page.getByRole("button", { name, exact: true })
  await expect(row).toBeAttached({ timeout: 20_000 })
  await expect(row).toBeVisible({ timeout: 20_000 })
  await row.click()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(text)
}
