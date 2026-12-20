import { expect, type BrowserContext, type Page } from "@playwright/test"
import {
  notBlank,
  prototypePollution,
  renderedGarbage,
  watchUnhandledRejections,
  type Invariant,
} from "chaosbringer"

export const ORIGIN = "http://127.0.0.1:4327"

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

// A fresh profile starts on the Document index; open its Welcome card and wait for hydration.
export async function openWelcome(page: Page): Promise<void> {
  await page.goto("/")
  await page.getByRole("link", { name: /^Welcome to Loomark/ }).click()
  const editor = page.getByRole("textbox", { name: "Text" })
  await expect(editor).toBeVisible()
  await expect(editor).toHaveValue(/Welcome to Loomark/)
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
