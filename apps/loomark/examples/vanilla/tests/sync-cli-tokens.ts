import { expect, test, type Page, type Request } from "@playwright/test"
import { ORIGIN, openActions, openWelcome, type SyncHarness } from "./sync-harness"

const panel = (page: Page) => page.getByRole("dialog", { name: "CLI tokens" })
const secretField = (page: Page) => panel(page).getByLabel(/^Copy the token for/)

async function openTokens(page: Page): Promise<void> {
  await openActions(page)
  await page.getByRole("button", { name: "CLI tokens" }).click()
  await expect(panel(page)).toBeVisible()
  await expect(panel(page).getByText("Loading tokens…")).toHaveCount(0)
}

async function askToCreate(page: Page, name: string, access = "Read only"): Promise<void> {
  await panel(page).getByLabel("Name").fill(name)
  await panel(page).getByLabel("Access").selectOption(access)
  await panel(page).getByRole("button", { name: "Create token" }).click()
}

/** Let the server create the token, but hold its answer until `release`. */
async function holdCreation(page: Page): Promise<{ created: Promise<string>; release(): void }> {
  let release = () => {}
  const released = new Promise<void>(resolve => { release = resolve })
  let report = (_secret: string) => {}
  const created = new Promise<string>(resolve => { report = resolve })
  await page.route(`${ORIGIN}/api/cli-tokens`, async route => {
    if (route.request().method() !== "POST") return route.fallback()
    const response = await route.fetch()
    report((await response.json() as { secret: string }).secret)
    await released
    await route.fulfill({ response })
  })
  return { created, release: () => release() }
}

/**
 * Release the answer and wait until the page has read it and drawn the result.
 * A panel that heard an answer of another visit could only ask about the tokens
 * again or show the secret, so neither may happen.
 */
async function releaseUnseen(page: Page, creation: { created: Promise<string>; release(): void }): Promise<void> {
  const secret = await creation.created
  const aboutTokens = (request: Request) => request.url().startsWith(`${ORIGIN}/api/cli-tokens`)
  const isCreation = (request: Request) => aboutTokens(request) && request.method() === "POST"
  // The HTTP library cancels a request it has finished reading, so either
  // event means that the page has the whole answer.
  const read = Promise.race([
    page.waitForEvent("requestfinished", isCreation),
    page.waitForEvent("requestfailed", isCreation),
  ])
  const asked: string[] = []
  const note = (request: Request) => { if (aboutTokens(request)) asked.push(request.method()) }
  page.on("request", note)
  creation.release()
  await read
  await page.evaluate(() => new Promise<void>(resolve =>
    requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
  page.off("request", note)
  expect(asked).toEqual([])
  expect(await showsSecret(page, secret)).toBe(false)
}

async function showsSecret(page: Page, secret: string): Promise<boolean> {
  return page.evaluate(text =>
    document.documentElement.outerHTML.includes(text) ||
    [...document.querySelectorAll("input, textarea")]
      .some(field => (field as HTMLInputElement).value.includes(text)), secret)
}

export function registerCliTokenTests(harness: SyncHarness): void {
  test("a CLI token is created, copied once, used and revoked", async () => {
    const context = await harness.openProfile("cli-tokens")
    await context.grantPermissions(["clipboard-read", "clipboard-write"], { origin: ORIGIN })
    const account = await harness.signIn(context, "primary", { reset: true })
    const page = context.pages()[0] ?? await context.newPage()
    await openWelcome(page)
    await openTokens(page)
    await expect(panel(page).getByText("No tokens yet")).toBeVisible()
    await expect(panel(page).getByLabel("Name")).toBeFocused()

    await askToCreate(page, "Laptop", "Read, change and delete")
    await expect(secretField(page)).toBeFocused()
    const secret = await secretField(page).inputValue()
    await panel(page).getByRole("button", { name: "Copy token" }).click()
    await expect(panel(page).getByRole("status")).toHaveText("Copied")
    expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(secret)
    await panel(page).getByRole("button", { name: "Done" }).click()
    await expect.poll(() => showsSecret(page, secret)).toBe(false)

    const useToken = () => fetch(`${ORIGIN}/api/account`, { headers: { Authorization: `Bearer ${secret}` } })
    expect(await (await useToken()).json())
      .toMatchObject({ id: account.id, token: { name: "Laptop", scope: "read_write" } })

    await panel(page).getByRole("button", { name: "Revoke Laptop" }).click()
    await expect(panel(page).getByRole("button", { name: "Cancel" })).toBeFocused()
    await panel(page).getByRole("button", { name: "Revoke token" }).click()
    await expect(panel(page).getByText("No tokens yet")).toBeVisible()
    expect((await useToken()).status).toBe(401)

    await page.keyboard.press("Escape")
    await expect(panel(page)).toHaveCount(0)
    await expect(page.getByRole("button", { name: "More actions" })).toBeFocused()
  })

  test("a late secret does not appear after the panel closes", async () => {
    const context = await harness.openProfile("cli-tokens-closed")
    await harness.signIn(context, "primary", { reset: true })
    const page = context.pages()[0] ?? await context.newPage()
    await openWelcome(page)
    await openTokens(page)
    const creation = await holdCreation(page)
    await askToCreate(page, "Closed early")
    const secret = await creation.created
    await page.keyboard.press("Escape")
    await openTokens(page)
    // The answer went unseen, but the token is there to revoke.
    await expect(panel(page).getByText("Closed early")).toBeVisible()
    await releaseUnseen(page, creation)
    await panel(page).getByLabel("Name").fill("Still here")
    expect(await showsSecret(page, secret)).toBe(false)
    await expect(secretField(page)).toHaveCount(0)
  })

  test("a CLI token list that fails to load can be tried again", async () => {
    const context = await harness.openProfile("cli-tokens-unavailable")
    await harness.signIn(context, "primary", { reset: true })
    const page = context.pages()[0] ?? await context.newPage()
    await openWelcome(page)
    await page.route(`${ORIGIN}/api/cli-tokens`, route => route.abort(), { times: 1 })
    await openTokens(page)
    await expect(panel(page).getByRole("alert").getByText("Couldn’t load your tokens.")).toBeVisible()
    await panel(page).getByRole("button", { name: "Try again" }).click()
    await expect(panel(page).getByText("No tokens yet")).toBeVisible()
    await expect(panel(page).getByRole("region", { name: "Your tokens" })).toBeFocused()
  })

  test("a sign-in that already ended closes the CLI token panel at once", async () => {
    const context = await harness.openProfile("cli-tokens-ended")
    await harness.signIn(context, "primary", { reset: true })
    const page = context.pages()[0] ?? await context.newPage()
    const errors: Error[] = []
    page.on("pageerror", error => errors.push(error))
    await openWelcome(page)
    await page.route(`${ORIGIN}/api/cli-tokens`, route =>
      route.fulfill({ status: 401, json: { error: "sign_in_required" } }))
    await openActions(page)
    await page.getByRole("button", { name: "CLI tokens" }).click()
    await expect(page.getByText("CLI tokens closed because your sign-in changed.")).toBeVisible()
    await expect(panel(page)).toHaveCount(0)
    await expect(page.getByRole("button", { name: "More actions" })).toBeFocused()
    expect(errors).toEqual([])
  })

  test("the CLI token panel closes when the page is restored", async () => {
    const context = await harness.openProfile("cli-tokens-restored")
    await harness.signIn(context, "primary", { reset: true })
    const page = context.pages()[0] ?? await context.newPage()
    await openWelcome(page)
    await openTokens(page)
    await askToCreate(page, "Laptop")
    const secret = await secretField(page).inputValue()
    await page.evaluate(() =>
      window.dispatchEvent(new PageTransitionEvent("pageshow", { persisted: true })))
    await expect(panel(page)).toHaveCount(0)
    expect(await showsSecret(page, secret)).toBe(false)
    await expect(page.getByRole("button", { name: "More actions" })).toBeFocused()
  })

  test("one account's late secret does not appear for another", async () => {
    const context = await harness.openProfile("cli-tokens-switch")
    await harness.signIn(context, "primary", { reset: true })
    const page = context.pages()[0] ?? await context.newPage()
    await openWelcome(page)
    await openTokens(page)
    const creation = await holdCreation(page)
    await askToCreate(page, "Primary only")
    const secret = await creation.created

    await harness.signIn(context, "secondary", { reset: true })
    // Returning to the tab checks the account again.
    await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")))
    await expect(panel(page)).toHaveCount(0)
    await openTokens(page)
    await expect(panel(page).getByText("No tokens yet")).toBeVisible()
    await releaseUnseen(page, creation)
    await panel(page).getByLabel("Name").fill("Still here")
    expect(await showsSecret(page, secret)).toBe(false)
    await expect(panel(page).getByText("Primary only")).toHaveCount(0)
  })
}
