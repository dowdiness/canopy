import { expect, test, type BrowserContext, type Page } from "@playwright/test"
import { decodeDocumentRecord, scanStoreRecords } from "./document-store.ts"

// Two tabs of one browser that have the same document open.

const TEXT = "# Shared\n\nmiddle\nend\n"

function textOf(page: Page) {
  return page.getByRole("textbox", { name: "Text", exact: true })
}

/** The texts of all documents in storage that are not deleted. */
async function storedTexts(page: Page): Promise<string[]> {
  return (await scanStoreRecords(page))
    .map(record => decodeDocumentRecord(record.value))
    .filter(record => record !== null && !record.deleting)
    .map(record => record!.text)
}

/** The second tab hears nothing of the first if `deaf`. */
async function twoTabs(context: BrowserContext, { deaf = false } = {}): Promise<[Page, Page]> {
  const a = await context.newPage()
  await a.goto("/")
  await a.locator("#loomark-index .card").first().press("Enter")
  await textOf(a).fill(TEXT)
  await expect.poll(() => storedTexts(a)).toEqual([TEXT])
  const b = await context.newPage()
  if (deaf) {
    await b.addInitScript(() => {
      BroadcastChannel.prototype.addEventListener = () => {}
    })
  }
  await b.goto(a.url())
  await expect(textOf(b)).toHaveValue(TEXT)
  return [a, b]
}

async function placeCaret(page: Page, after: string): Promise<void> {
  await page.bringToFront()
  await textOf(page).evaluate((element, after) => {
    const area = element as HTMLTextAreaElement
    const place = area.value.indexOf(after) + after.length
    area.focus()
    area.setSelectionRange(place, place)
  }, after)
}

async function type(page: Page, after: string, words: string): Promise<void> {
  await placeCaret(page, after)
  await page.keyboard.type(words)
}

test("tabs that take turns show the same document", async ({ context }) => {
  const [a, b] = await twoTabs(context)
  await type(a, "end", " one")
  await expect(textOf(b)).toHaveValue(/end one/)
  await type(b, "one", " two")
  await expect(textOf(a)).toHaveValue(/end one two/)
  await type(a, "two", " three")
  const text = TEXT.replace("end", "end one two three")
  await expect(textOf(b)).toHaveValue(text)
  await expect.poll(() => storedTexts(a)).toEqual([text])
})

test("a tab that heard nothing keeps what the other stored", async ({ context }) => {
  const [a, b] = await twoTabs(context, { deaf: true })
  await type(a, "end", " one")
  await expect.poll(() => storedTexts(a)).toEqual([TEXT.replace("end", "end one")])
  await expect(textOf(b)).toHaveValue(TEXT)
  await type(b, "middle", " two")
  const text = TEXT.replace("middle", "middle two").replace("end", "end one")
  await expect(textOf(b)).toHaveValue(text)
  await expect.poll(() => storedTexts(b)).toEqual([text])
})

test("the line that is typed last counts, and no document is added", async ({ context }) => {
  const [a, b] = await twoTabs(context, { deaf: true })
  await type(a, "end", " one")
  await expect.poll(() => storedTexts(a)).toEqual([TEXT.replace("end", "end one")])
  await type(b, "end", " two")
  const text = TEXT.replace("end", "end two")
  await expect.poll(() => storedTexts(b)).toEqual([text])
  await expect(textOf(a)).toHaveValue(text)
})

test("a tab that heard nothing catches up when the person comes back", async ({ context }) => {
  const [a, b] = await twoTabs(context, { deaf: true })
  await type(a, "end", " one")
  await expect.poll(() => storedTexts(a)).toEqual([TEXT.replace("end", "end one")])
  // A headless page is never hidden, so the event stands for switching tabs.
  await b.evaluate(() => document.dispatchEvent(new Event("visibilitychange")))
  await expect(textOf(b)).toHaveValue(/end one/)
})

test("typing goes on in its place while the other tab stores", async ({ context }) => {
  const [a, b] = await twoTabs(context)
  await placeCaret(b, "middle")
  for (const [index, key] of [..."abcdefgh"].entries()) {
    await b.keyboard.type(key)
    // Longer than the autosave waits, so the text of the other tab arrives between.
    await b.waitForTimeout(350)
    if (index === 2) {
      await textOf(a).evaluate(element => {
        const area = element as HTMLTextAreaElement
        area.setSelectionRange(0, 0)
        area.focus()
        document.execCommand("insertText", false, "above\n")
      })
    }
  }
  const text = `above\n${TEXT.replace("middle", "middleabcdefgh")}`
  await expect(textOf(b)).toHaveValue(text)
  await expect(textOf(a)).toHaveValue(text)
  await expect.poll(() => storedTexts(a)).toEqual([text])
})

test("the text of the other tab waits for an IME composition", async ({ context }) => {
  const [a, b] = await twoTabs(context)
  await placeCaret(b, "middle")
  const input = await context.newCDPSession(b)
  const compose = (text: string) => input.send("Input.imeSetComposition", {
    text, selectionStart: text.length, selectionEnd: text.length,
  })
  await compose("に")
  await textOf(a).evaluate(element => {
    const area = element as HTMLTextAreaElement
    area.setSelectionRange(0, 0)
    area.focus()
    document.execCommand("insertText", false, "above\n")
  })
  await expect.poll(async () => (await storedTexts(a))[0]).toContain("above\n")
  await b.waitForTimeout(700)
  await expect(textOf(b)).toHaveValue(TEXT.replace("middle", "middleに"))
  await compose("にほん")
  await expect(textOf(b)).toHaveValue(TEXT.replace("middle", "middleにほん"))
  await input.send("Input.insertText", { text: "日本" })
  const text = `above\n${TEXT.replace("middle", "middle日本")}`
  await expect(textOf(b)).toHaveValue(text)
  await expect.poll(() => storedTexts(b)).toEqual([text])
})

async function deleteShared(page: Page): Promise<void> {
  await page.bringToFront()
  await page.getByRole("button", { name: "Toggle documents" }).press("Enter")
  await page.getByRole("button", { name: 'Delete "Shared"', exact: true }).click()
  await page.getByRole("alertdialog").getByRole("button", { name: "Delete document", exact: true }).click()
}

test("a document that is deleted in one tab leaves the other", async ({ context }) => {
  const [a, b] = await twoTabs(context)
  await deleteShared(a)
  await expect(textOf(b)).not.toHaveValue(TEXT)
  await expect.poll(() => storedTexts(b)).toEqual([])
})

test("a document that is deleted in one tab stays when the other writes into it", async ({ context }) => {
  const [a, b] = await twoTabs(context, { deaf: true })
  await deleteShared(a)
  await expect.poll(() => storedTexts(a)).toEqual([])
  await type(b, "end", " one")
  await expect.poll(() => storedTexts(b)).toEqual([TEXT.replace("end", "end one")])
})

test("a text that arrives before the editor is drawn is shown", async ({ context }) => {
  const [a, b] = await twoTabs(context)
  await b.bringToFront()
  const toggle = b.getByRole("button", { name: "Toggle documents" })
  if (await toggle.getAttribute("aria-expanded") !== "true") await toggle.click()
  await b.getByRole("button", { name: "New document", exact: true }).first().click()
  await expect(textOf(b)).not.toHaveValue(TEXT)
  const former = await textOf(b).elementHandle()
  // A tab in the background draws nothing until it is shown.
  await b.getByRole("button", { name: "Shared", exact: true }).evaluate(async button => {
    const page = globalThis as typeof globalThis & { __draw?: () => Promise<void> }
    const draw = window.requestAnimationFrame.bind(window)
    const waiting: FrameRequestCallback[] = []
    window.requestAnimationFrame = callback => waiting.push(callback)
    page.__draw = () => {
      window.requestAnimationFrame = draw
      waiting.forEach(callback => draw(callback))
      return new Promise(resolve => draw(() => draw(() => resolve())))
    }
    // What was to be drawn before is drawn.
    await new Promise(resolve => draw(() => draw(resolve)))
    ;(button as HTMLElement).click()
  })
  await type(a, "end", " more")
  const text = TEXT.replace("end", "end more")
  await expect.poll(() => storedTexts(a)).toContain(text)
  await b.waitForTimeout(500)
  expect(await former!.evaluate(element => element.isConnected)).toBe(true)
  await b.evaluate(() =>
    (globalThis as typeof globalThis & { __draw?: () => Promise<void> }).__draw!())
  expect(await former!.evaluate(element => element.isConnected)).toBe(false)
  await expect(textOf(b)).toHaveValue(text)
})
