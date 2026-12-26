import { expect, test, type Locator, type Page } from "@playwright/test"
import {
  DOCUMENT_DATABASE_NAME,
  DOCUMENT_DATABASE_VERSION,
  DOCUMENT_STORE_NAME,
  decodeDocumentRecord,
  encodeStoredDocument,
  readStoredDocumentRaw,
  replaceStoreRecords,
  scanStoreRecords,
  type StoreRecord,
  type StoredDocument,
} from "./document-store.ts"

test("mobile landing page keeps navigation in view and opens an editable demo on touch", async ({ browser, baseURL }) => {
  const context = await browser.newContext({
    baseURL,
    viewport: { width: 360, height: 712 },
    isMobile: true,
    hasTouch: true,
  })
  try {
    const page = await context.newPage()
    await page.goto("/about/index.html")
    await expect(page.getByRole("heading", { level: 1 })).toBeVisible()
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(360)
    const link = page.getByRole("banner").getByRole("link", { name: "Try", exact: true })
    const box = await link.boundingBox()
    expect(box).not.toBeNull()
    expect(box!.x).toBeGreaterThanOrEqual(0)
    expect(box!.x + box!.width).toBeLessThanOrEqual(360)
    await page.getByRole("button", { name: "Try it here" }).tap()
    const text = page.frameLocator('iframe[title="Loomark"]').getByRole("textbox", { name: "Text", exact: true })
    await expect(text).toBeVisible()
    await text.tap()
    await page.keyboard.type("Hello from my phone.")
    await expect(text).toHaveValue("Hello from my phone.")
  } finally {
    await context.close()
  }
})

for (const reducedMotion of ["no-preference", "reduce"] as const) {
  test(`mobile sync illustration delivers the phone's sentence to the computer (${reducedMotion})`, async ({ browser, baseURL }) => {
    const context = await browser.newContext({
      baseURL,
      viewport: { width: 360, height: 800 },
      isMobile: true,
      hasTouch: true,
      reducedMotion,
    })
    try {
      const page = await context.newPage()
      await page.goto("/about/index.html")
      await page.locator("#yours").evaluate(element => {
        window.scrollTo({ top: element.getBoundingClientRect().top + window.scrollY, behavior: "instant" })
      })
      const phone = page.locator(".sync-handset .sync-after")
      const computer = page.locator(".sync-computer .sync-after")
      if (reducedMotion === "no-preference") {
        await expect(phone).toHaveCSS("opacity", "1", { timeout: 10_000 })
        await expect(computer).toHaveCSS("opacity", "0")
      }
      await expect(phone).toHaveCSS("opacity", "1")
      await expect(computer).toHaveCSS("opacity", "1")
      for (const capture of [phone.locator("img"), computer.locator("img")]) {
        await expect.poll(() => capture.evaluate(image => (image as HTMLImageElement).naturalWidth)).toBeGreaterThan(0)
        const dimensions = await capture.evaluate(image => {
          const img = image as HTMLImageElement
          const box = img.getBoundingClientRect()
          return { actual: box.width / box.height, original: img.naturalWidth / img.naturalHeight }
        })
        expect(dimensions.actual).toBeCloseTo(dimensions.original, 2)
      }
    } finally {
      await context.close()
    }
  })
}

const LEGACY_ACTIVE_KEY = "active"
const EDITING_DOCUMENT_KEY = "loomark:editing-document"

async function readEditingHint(page: Page): Promise<string | null> {
  return page.evaluate(key => localStorage.getItem(key), EDITING_DOCUMENT_KEY)
}

async function writeEditingHint(page: Page, value: string): Promise<void> {
  await page.evaluate(([key, v]) => localStorage.setItem(key, v), [EDITING_DOCUMENT_KEY, value])
}
const CATALOG_KEY = "catalog/v1"
const WELCOME_PATTERN = /^# Welcome to Loomark\n/

// Startup/reload is closed at either side of the 720 px presentation boundary;
// opening is a deliberate page-local choice, never a persisted preference.
for (const width of [390, 720, 721, 1280]) {
  test(`Documents starts closed and reload resets an open sidebar at ${width} px`, async ({ page }) => {
    await page.setViewportSize({ width, height: 844 })
    await openApp(page)
    const toggle = page.getByRole("button", { name: "Toggle documents" })
    const sidebar = page.locator("#loomark-document-sidebar")
    const text = page.getByRole("textbox", { name: "Text" })
    await expect(text).toHaveValue(WELCOME_PATTERN)
    await expect(toggle).toHaveAttribute("aria-expanded", "false")
    await expect(sidebar).toHaveAttribute("aria-hidden", "true")
    const content = `# Startup at ${width}\n`
    await text.fill(content)
    await expect.poll(() => readStoredDocument(page)).toMatchObject({ text: content })
    await toggle.focus()
    await toggle.press("Enter")
    await expect(toggle).toHaveAttribute("aria-expanded", "true")
    await expect(sidebar).toHaveAttribute("aria-hidden", "false")
    await expect(sidebar.getByRole("button", { name: `Startup at ${width}`, exact: true })).toBeVisible()
    await page.reload()
    await expect(text).toHaveValue(content)
    await expect(toggle).toHaveAttribute("aria-expanded", "false")
    await expect(sidebar).toHaveAttribute("aria-hidden", "true")
    await expect(text).toBeFocused()
  })
}

// Seeds two stored documents and reloads onto the Document index.
async function openIndexWithAB(page: Page): Promise<{ a: string, b: string }> {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const a = fixtureDocumentId("index-a"), b = fixtureDocumentId("index-b")
  await replaceStoreRecords(page, [
    { key: a, value: encodeStoredDocument({ document_id: a, text: "# A\n" }) },
    { key: b, value: encodeStoredDocument({ document_id: b, text: "# B\n" }) },
  ])
  await page.reload()
  await expect(page.locator("#loomark-index")).toBeVisible()
  return { a, b }
}

test("Document index opens at startup; Notes, Back, and Forward move between it and the Editor", async ({ page }) => {
  const { b } = await openIndexWithAB(page)
  const index = page.locator("#loomark-index")
  const text = page.getByRole("textbox", { name: "Text" })
  const cardB = index.locator(`a.card[id$="${b}"]`)
  await expect(index.getByRole("heading", { name: "Notes" })).toBeVisible()
  await expect(index.locator("a.card")).toHaveCount(2)

  await cardB.click()
  await expect(index).toBeHidden()
  await expect(text).toHaveValue("# B\n")
  await expect(text).toBeFocused()
  await expect(page).toHaveURL(new RegExp(`#/d/.*${b}$`))

  await page.getByRole("button", { name: "Notes" }).click()
  await expect(index).toBeVisible()
  await expect(cardB).toBeFocused()
  await page.goForward()
  await expect(index).toBeHidden()
  await expect(text).toHaveValue("# B\n")
  await page.goBack()
  await expect(index).toBeVisible()
  await expect(cardB).toBeFocused()
})

test("a document URL opens that document at startup, and an unknown one the Document index", async ({ page }) => {
  const { a, b } = await openIndexWithAB(page)
  const index = page.locator("#loomark-index")
  const text = page.getByRole("textbox", { name: "Text" })
  const href = await index.locator(`a.card[id$="${b}"]`).getAttribute("href")
  // Loomark last edited A, so the startup URL chooses B over the document
  // the Editor opens with. Storage is written while Loomark is not running.
  await page.goto("/about/index.html")
  await replaceStoreRecords(page, [
    { key: a, value: encodeStoredDocument({ document_id: a, text: "# A\n" }) },
    { key: b, value: encodeStoredDocument({ document_id: b, text: "# B\n" }) },
  ])
  await writeEditingHint(page, a)
  await page.goto("/" + href)
  await expect(index).toBeHidden()
  await expect(text).toHaveValue("# B\n")
  // Nothing is behind the startup document, so Notes adds the index's entry.
  await page.getByRole("button", { name: "Notes" }).click()
  await expect(index).toBeVisible()
  await expect(index.locator(`a.card[id$="${b}"]`)).toBeFocused()
  await page.goBack()
  await expect(text).toHaveValue("# B\n")
  await page.getByRole("button", { name: "Notes" }).click()
  await expect(index).toBeVisible()

  await page.evaluate(() => { location.hash = "#/d/00000000-0000-4000-8000-000000000000" })
  await page.reload()
  await expect(index).toBeVisible()
  await expect(index.locator("a.card")).toHaveCount(2)
})

test("New changes history only once and only after allocation succeeds", async ({ page }) => {
  await openIndexWithAB(page)
  const link = page.locator('#loomark-index a[href="#/new"]').first()
  const start = page.url()
  await page.evaluate(() => {
    Object.defineProperty(crypto, "randomUUID", { configurable: true, value: undefined })
    const writes: string[] = []
    Reflect.set(window, "historyWrites", writes)
    for (const method of ["pushState", "replaceState"] as const) {
      const write = history[method].bind(history)
      history[method] = (...args) => { writes.push(method); write(...args) }
    }
  })
  await link.click()
  await expect(page.getByText("A new document could not be created.")).toBeVisible()
  await expect(page).toHaveURL(start)
  expect(await page.evaluate(() => Reflect.get(window, "historyWrites"))).toEqual([])
  await page.evaluate(() => Reflect.deleteProperty(crypto, "randomUUID"))
  await link.click()
  await expect(page).toHaveURL(/#\/d\/[0-9a-f-]+$/)
  expect(await page.evaluate(() => Reflect.get(window, "historyWrites"))).toEqual(["pushState"])
  await page.goBack()
  await expect(link).toBeVisible()
})

test("Back before Retry creating after final deletion keeps the index entry visible", async ({ page }) => {
  await page.goto("/")
  const notes = page.url()
  await openFirstCard(page)
  await waitForWelcome(page)
  const length = await page.evaluate(() => history.length)
  await openDeleteConfirmation(page, "Welcome to Loomark")
  await page.evaluate(() => Object.defineProperty(crypto, "randomUUID", { configurable: true, value: undefined }))
  await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
  const retry = page.getByRole("button", { name: "Retry creating" })
  await expect(retry).toBeVisible()
  await page.evaluate(() => Reflect.deleteProperty(crypto, "randomUUID"))
  await page.goBack()
  await expect(page).toHaveURL(notes)
  await retry.click()
  await expect(retry).toBeHidden()
  await expect(page).toHaveURL(notes)
  expect(await page.evaluate(() => history.length)).toBe(length)
  await expect(page.locator("#loomark-index").getByText("No documents yet")).toBeVisible()
})

test("Notes after reload keeps the index entry and Forward", async ({ page }) => {
  const { b } = await openIndexWithAB(page)
  await page.locator(`#loomark-index a.card[id$="${b}"]`).click()
  const text = page.getByRole("textbox", { name: "Text", exact: true })
  await expect(text).toHaveValue("# B\n")
  const length = await page.evaluate(() => history.length)
  await page.reload()
  await page.getByRole("button", { name: "Back to Notes" }).click()
  await expect(page.locator("#loomark-index")).toBeVisible()
  expect(await page.evaluate(() => history.length)).toBe(length)
  await page.goForward()
  await expect(text).toHaveValue("# B\n")
})

test("Documents opens over the Document index and a choice there opens the Editor", async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 800 })
  await openIndexWithAB(page)
  const index = page.locator("#loomark-index")
  const documents = page.getByRole("complementary", { name: "Documents" })
  await page.getByRole("button", { name: "Toggle documents" }).click()
  await expect(documents.getByRole("button", { name: "B", exact: true })).toBeVisible()
  await expect(index.getByRole("heading", { name: "Notes" })).toBeVisible()
  await documents.getByRole("button", { name: "B", exact: true }).click()
  await expect(index).toBeHidden()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue("# B\n")
  await page.goBack()
  await expect(index).toBeVisible()
})

test("an empty repository opens the Welcome document and stores it once", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 600 })
  await openApp(page)
  await waitForWelcome(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await expect(text).toBeFocused()
  await expect.poll(() => readingPosition(text)).toEqual({ caret: 0, scrollTop: 0, scrollable: true })
  await openDocuments(page)
  await expect(page.getByRole("button", { name: "Welcome to Loomark", exact: true })).toHaveAttribute("data-state", "active")
  await page.reload()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(WELCOME_PATTERN)
  await expect.poll(() => readStoredDocuments(page)).toHaveLength(1)
})

// CSS can still fetch fonts on demand. Observe only explicit loads and let the
// browser resolve each request against the bundled faces and unicode ranges.
async function observeWritingFonts(page: Page, saveData: boolean) {
  await page.addInitScript(saveData => {
    Object.defineProperty(navigator, "connection", { value: { saveData } })
    const loads: Promise<string[]>[] = []
    const load = document.fonts.load.bind(document.fonts)
    document.fonts.load = (font, text) => {
      const result = load(font, text)
      loads.push(result.then(faces => faces.map(face => face.family).sort()))
      return result
    }
    Object.assign(window, { writingFontLoads: loads })
  }, saveData)
}

async function writingFontLoads(element: Locator) {
  return element.evaluate(async () => {
    const state = window as typeof window & { writingFontLoads: Promise<string[]>[] }
    const loads = await Promise.all(state.writingFontLoads)
    return loads.filter(batch => batch.some(name => name === "iA Writer Quattro" || name === "IBM Plex Sans JP"))
  })
}

for (const saveData of [false, true]) {
  test(`startup ${saveData ? "leaves writing fonts on demand under Save-Data" : "loads both writing fonts together"}`, async ({ page }) => {
    await observeWritingFonts(page, saveData)
    await page.goto("/")
    const search = page.locator("#document-index-search")
    await expect(search).toBeVisible()
    expect(await writingFontLoads(search)).toEqual(saveData ? [] : [["IBM Plex Sans JP", "iA Writer Quattro"]])
  })
}

test("an embedded empty repository opens a New document instead of Welcome", async ({ page }) => {
  await observeWritingFonts(page, false)
  await page.route("**/embedding-host", route => route.fulfill({
    contentType: "text/html", body: '<iframe src="/" style="width:800px;height:600px"></iframe>',
  }))
  await page.goto("/embedding-host")
  const text = page.frameLocator("iframe").getByRole("textbox", { name: "Text" })
  await expect(text).toBeEditable()
  await expect(text).toHaveValue("")
  expect(await writingFontLoads(text)).toEqual([])
  await page.waitForTimeout(300)
  expect(await readStoredDocuments(page)).toEqual([])
})

async function readingPosition(text: Locator) {
  return text.evaluate((area: HTMLTextAreaElement) => ({
    caret: area.selectionEnd, scrollTop: area.scrollTop, scrollable: area.scrollHeight > area.clientHeight,
  }))
}

test("document activation lets keyboard users continue writing immediately", async ({ page }) => {
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# First document\n")
  await expect.poll(() => readStoredDocument(page)).toMatchObject({ text: "# First document\n" })
  const create = page.getByRole("button", { name: "New document", exact: true }).first()
  await create.focus()
  await create.press("Enter")
  await expect(text).toHaveValue("")
  await expect(text).toBeFocused()
  await page.keyboard.type("# Second document\n")
  await expect(text).toHaveValue("# Second document\n")
  await expect.poll(() => readStoredDocuments(page)).toHaveLength(2)
  await openDocuments(page)
  const first = page.getByRole("button", { name: "First document", exact: true })
  await first.focus()
  await first.press("Enter")
  await expect(text).toHaveValue("# First document\n")
  await expect(text).toBeFocused()
  await page.keyboard.press("Control+End")
  await page.keyboard.type("Continued")
  await expect(text).toHaveValue("# First document\nContinued")
})

test("a reopened document has Preview's Japanese face ready before Preview opens", async ({ page }) => {
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  // A few Japanese words in English text still draw in Preview's Mincho.
  const content = "# 京都 notes\n\nWe drank 抹茶 at 清水寺.\n"
  await text.fill(content)
  await expect.poll(() => readStoredDocument(page)).toMatchObject({ text: content })
  await page.reload()
  await expect(text).toHaveValue(content)
  await expect.poll(() => page.evaluate(() =>
    document.fonts.check('1em "BIZ UDMincho"', "京都抹茶清水寺") &&
    document.fonts.check('bold 1em "BIZ UDMincho"', "京都")
  )).toBe(true)
})

test("responsive reflow preserves native text selection and undo", async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 900 })
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await expect(page.getByRole("button", { name: "Toggle documents" })).toHaveAttribute("aria-expanded", "false")
  await text.fill("# Writing\n\n日本語 and English\n")
  await text.press("Control+End")
  await text.pressSequentially("continued")
  await text.evaluate(element => {
    const area = element as HTMLTextAreaElement
    area.setSelectionRange(2, 7, "backward")
  })
  for (const width of [390, 1280, 390, 1280]) {
    await page.setViewportSize({ width, height: 844 })
    await expect(text).toHaveValue("# Writing\n\n日本語 and English\ncontinued")
    expect(await text.evaluate(element => ({
      start: (element as HTMLTextAreaElement).selectionStart,
      end: (element as HTMLTextAreaElement).selectionEnd,
      direction: (element as HTMLTextAreaElement).selectionDirection,
    }))).toEqual({ start: 2, end: 7, direction: "backward" })
  }
  await text.focus()
  await page.keyboard.press("Control+Z")
  await expect(text).toHaveValue("# Writing\n\n日本語 and English\n")
})

test("Escape from More actions returns keyboard focus to its trigger", async ({ page }) => {
  await openApp(page)
  await expect(page.getByRole("textbox", { name: "Text" })).toBeVisible()
  const more = page.getByRole("button", { name: "More actions", exact: true })
  await more.focus()
  await more.press("Enter")
  await expect(more).toHaveAttribute("aria-expanded", "true")
  const exportAction = page.locator(".loomark-menu").getByRole("button", { name: "Export Markdown" })
  await exportAction.focus()
  await page.keyboard.press("Escape")
  await expect(more).toHaveAttribute("aria-expanded", "false")
  await expect(more).toBeFocused()
  await page.keyboard.press("Enter")
  await expect(exportAction).toBeVisible()
})

test("compact document activation closes navigation and Preview retains a keyboard destination", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 })
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# Mobile document\n")
  await expect.poll(() => readStoredDocument(page)).toMatchObject({ text: "# Mobile document\n" })
  await page.getByRole("button", { name: "New document", exact: true }).press("Enter")
  await expect(text).toHaveValue("")
  await expect(text).toBeFocused()
  const toggle = page.getByRole("button", { name: "Toggle documents" })
  await toggle.click()
  await page.getByRole("button", { name: "Mobile document", exact: true }).press("Enter")
  await expect(toggle).toHaveAttribute("aria-expanded", "false")
  await expect(text).toBeFocused()
  await expect(text).toHaveValue("# Mobile document\n")

  const preview = page.getByRole("tab", { name: "Preview", exact: true })
  await preview.click()
  await page.getByRole("button", { name: "New document", exact: true }).press("Enter")
  await expect(preview).toBeFocused()
  await expect(preview).toHaveAttribute("aria-selected", "true")
  await expect(text).toBeHidden()
  await preview.press("ArrowLeft")
  await expect(page.getByRole("tab", { name: "Split", exact: true })).toBeFocused()
  await expect(text).toBeVisible()
  await expect(text).toHaveValue("")
})

test("compact sidebar preserves keyboard traversal and toggle recovery", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 })
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# Keyboard navigation\n")
  const toggle = page.getByRole("button", { name: "Toggle documents" })
  await toggle.click()
  const sidebar = page.locator("#loomark-document-sidebar")
  await expect(sidebar).toHaveAttribute("aria-hidden", "false")
  const controls = sidebar.locator('button:visible:not([disabled]):not([tabindex="-1"]), a[href]:visible:not([tabindex="-1"]), input:visible:not([disabled]):not([tabindex="-1"])')
  await expect.poll(() => controls.count()).toBeGreaterThan(1)
  await expect(controls.first()).toBeFocused()
  await page.keyboard.press("Tab")
  await expect(controls.nth(1)).toBeFocused()
  await page.keyboard.press("Shift+Tab")
  await expect(controls.first()).toBeFocused()
  await toggle.focus()
  await page.keyboard.press("Enter")
  await expect(sidebar).toHaveAttribute("aria-hidden", "true")
  await expect(toggle).toBeFocused()
  await expect(text).toHaveValue("# Keyboard navigation\n")
})

test("keyboard focus remains visible on sidebar and delete confirmation controls", async ({ page }) => {
  await openApp(page)
  await page.getByRole("textbox", { name: "Text" }).fill("# Focus review\n")
  const toggle = page.getByRole("button", { name: "Toggle documents" })
  await toggle.focus()
  // Enter keyboard modality before inspecting the actual rendered focus ring.
  await page.keyboard.press("Shift")
  const visibleOutline = async (control: Locator) => control.evaluate(element => {
    const style = getComputedStyle(element)
    return element.matches(":focus-visible") && style.outlineStyle !== "none" && parseFloat(style.outlineWidth) > 0
  })
  expect(await visibleOutline(toggle)).toBe(true)
  await toggle.press("Enter")
  await expect(toggle).toHaveAttribute("aria-expanded", "true")
  const remove = page.getByRole("button", { name: 'Delete "Focus review"', exact: true })
  await remove.focus()
  expect(await visibleOutline(remove)).toBe(true)
  await page.keyboard.press("Enter")
  const dialog = page.getByRole("alertdialog")
  const cancel = dialog.getByRole("button", { name: "Cancel", exact: true })
  await expect(cancel).toBeFocused()
  expect(await visibleOutline(cancel)).toBe(true)
  await page.keyboard.press("Tab")
  const confirm = dialog.getByRole("button", { name: "Delete document", exact: true })
  await expect(confirm).toBeFocused()
  expect(await visibleOutline(confirm)).toBe(true)
  await page.keyboard.press("Shift+Tab")
  await expect(cancel).toBeFocused()
  await page.keyboard.press("Escape")
  await expect(remove).toBeFocused()
})

test("deletion closes More actions and Escape returns to the deletion trigger", async ({ page }) => {
  await openApp(page)
  await page.getByRole("textbox", { name: "Text" }).fill("# Keep this document\n")
  await openDocuments(page)
  const more = page.getByRole("button", { name: "More actions" })
  await more.click()
  const remove = page.getByRole("button", { name: 'Delete "Keep this document"', exact: true })
  await remove.focus()
  await page.keyboard.press("Enter")
  const dialog = page.getByRole("alertdialog")
  await expect(dialog.getByRole("button", { name: "Cancel", exact: true })).toBeFocused()
  await expect(more).toHaveAttribute("aria-expanded", "false")
  await page.keyboard.press("Escape")
  await expect(dialog).toHaveCount(0)
  await expect(remove).toBeFocused()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue("# Keep this document\n")
})

test("More actions remains reachable above the mode controls in short viewports", async ({ page }) => {
  await page.setViewportSize({ width: 568, height: 240 })
  await openApp(page)
  await expect(page.getByRole("textbox", { name: "Text" })).toBeVisible()
  const more = page.getByRole("button", { name: "More actions" })
  await more.focus()
  await page.keyboard.press("Enter")
  await expect(more).toHaveAttribute("aria-expanded", "true")
  const menu = page.locator(".loomark-menu")
  const exportAction = menu.getByRole("button", { name: "Export Markdown" })
  // Reach the action through the real Tab order, which must scroll the panel.
  for (let i = 0; i < 5 && !(await exportAction.evaluate(e => e === document.activeElement)); i++) {
    await page.keyboard.press("Tab")
  }
  await expect(exportAction).toBeFocused()
  expect(await exportAction.evaluate(element => {
    const box = element.getBoundingClientRect()
    const hit = document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2)
    return box.top >= 0 && box.bottom <= innerHeight && (hit === element || element.contains(hit))
  })).toBe(true)
  const download = page.waitForEvent("download")
  await page.keyboard.press("Enter")
  expect((await download).suggestedFilename()).toBe("Welcome to Loomark.md")
  await page.keyboard.press("Escape")
  await expect(more).toBeFocused()
})

test("large native clipboard paste preserves exact text through Undo, reload, and Export", async ({ page, browserName }) => {
  test.skip(browserName !== "chromium", "Chromium only: grants clipboard-read")
  await page.context().grantPermissions(["clipboard-read", "clipboard-write"])
  await openEmptyNew(page)
  const text = page.getByRole("textbox", { name: "Text", exact: true })
  const source = "# Paste continuity\n\n" + "日本語と English. Keep the writing flowing.\n".repeat(4000)
  await expect(text).toBeVisible()
  await page.evaluate(value => navigator.clipboard.writeText(value), source)
  await text.press("Control+V")
  await expect(text).toHaveValue(source)
  await text.press("Control+Z")
  await expect(text).toHaveValue("")
  await text.press("Control+Shift+Z")
  await expect(text).toHaveValue(source)
  await expect.poll(async () => (await readStoredDocument(page))?.text).toBe(source)
  await page.reload()
  await expect(text).toHaveValue(source)
  await page.getByRole("button", { name: "More actions" }).click()
  const downloadPromise = page.waitForEvent("download")
  await page.locator(".loomark-menu").getByRole("button", { name: "Export Markdown" }).click()
  const stream = await (await downloadPromise).createReadStream()
  stream.setEncoding("utf8")
  let downloaded = ""
  for await (const chunk of stream) downloaded += chunk
  expect(downloaded).toBe(source)
})

test("sign-in preparation disables creation and Import until cancelled", async ({ page }) => {
  let finishPreparation: (() => void) | undefined
  await page.route("**/api/auth/sign-in/social", async route => {
    await new Promise<void>(resolve => { finishPreparation = resolve })
    await route.fulfill({ status: 503 })
  })
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text", exact: true })
  await text.fill("# Keep writing after cancellation\n")
  const create = page.locator("header").getByRole("button", { name: "New document", exact: true })
  await page.getByRole("button", { name: "More actions" }).click()
  const importLabel = page.locator('label[for="loomark-menu-import"]')
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect(text).toBeDisabled()
  await expect(create).toBeDisabled()
  await expect(importLabel.locator("input")).toBeDisabled()
  await page.getByRole("button", { name: "Cancel sign-in" }).click()
  await expect(text).toBeEnabled()
  await expect(text).toBeFocused()
  await expect(create).toBeEnabled()
  await expect(importLabel.locator("input")).toBeEnabled()
  finishPreparation?.()
  await expect(text).toHaveValue("# Keep writing after cancellation\n")
})

test("a new document has an empty accessible save status", async ({ page }) => {
  await openEmptyNew(page)
  const status = page.locator(".loomark-footer").getByRole("status")
  await expect(status).toMatchAriaSnapshot("- status")
  await expect(status).toHaveText("")
})

test("the first save status preserves native typing Undo and Redo", async ({ page }) => {
  const finishTyping = async (text: Locator) => {
    await text.pressSequentially("irst revised", { delay: 10 })
    await expect(text).toHaveValue("First revised")
    await text.press("Control+Z")
    const undone = await text.inputValue()
    await text.press("Control+Shift+Z")
    await expect(text).toHaveValue("First revised")
    return undone
  }

  await page.setContent('<textarea aria-label="Text"></textarea>')
  const nativeText = page.getByRole("textbox", { name: "Text", exact: true })
  await nativeText.pressSequentially("F")
  await page.evaluate(() => new Promise<void>(resolve =>
    requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
  const nativeUndo = await finishTyping(nativeText)

  await openApp(page)
  await waitForWelcome(page)
  await page.getByRole("button", { name: "New document", exact: true }).first().click()
  const text = page.getByRole("textbox", { name: "Text", exact: true })
  await expect(text).toHaveValue("")
  await text.pressSequentially("F")
  await expect(page.getByRole("status").filter({
    hasText: /Saving on this device|Saved on this device/,
  })).toBeVisible()
  expect(await finishTyping(text)).toBe(nativeUndo)
})

test("save failure and recovery preserve native typing Undo and Redo", async ({ page }) => {
  const editAcrossSaving = async (
    text: Locator,
    afterFailure: () => Promise<void>,
    afterRecovery: () => Promise<void>,
  ) => {
    await text.pressSequentially(" re", { delay: 10 })
    await afterFailure()
    await text.pressSequentially("vised", { delay: 10 })
    await afterRecovery()
    await text.pressSequentially("!", { delay: 10 })
    await text.press("Control+Z")
    const undone = await text.inputValue()
    await text.press("Control+Shift+Z")
    await expect(text).toHaveValue("First revised!")
    return undone
  }
  const nextRender = () => page.evaluate(() => new Promise<void>(resolve =>
    requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))

  await page.setContent('<textarea aria-label="Text"></textarea>')
  const nativeText = page.getByRole("textbox", { name: "Text", exact: true })
  await nativeText.fill("First")
  const nativeUndo = await editAcrossSaving(nativeText, nextRender, nextRender)

  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text", exact: true })
  const status = page.locator(".loomark-save-status")
  await text.fill("First")
  await expect(status).toHaveText("Saved on this device")
  await page.evaluate(installDocumentPutFailure, undefined)
  const undone = await editAcrossSaving(text, async () => {
    await expect(page.getByRole("button", { name: "Retry saving", exact: true })).toHaveCount(0)
    await expect(status).toHaveText("Not saved")
    await expect(page.getByRole("alert")).toHaveCount(0)
    await page.evaluate(removeDocumentPutFailure)
  }, async () => {
    await expect(status).toHaveText("Saved on this device")
    await expect(page.getByRole("alert")).toBeHidden()
    await expect(page.getByRole("button", { name: "Retry saving", exact: true })).toBeHidden()
  })
  expect(undone).toBe(nativeUndo)
})

test("replica save retries preserve native typing history and persist the current text", async ({ page }) => {
  await page.setContent('<textarea aria-label="Text"></textarea>')
  const nativeText = page.getByRole("textbox", { name: "Text", exact: true })
  await nativeText.fill("First")
  await nativeText.pressSequentially(" re", { delay: 10 })
  await page.evaluate(() => new Promise<void>(resolve =>
    requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
  await nativeText.pressSequentially("vised", { delay: 10 })
  await nativeText.press("Control+Z")
  const nativeUndo = await nativeText.inputValue()

  const accountId = "account-a"
  const document = { document_id: fixtureDocumentId("undo-retry"), text: "First" }
  const key = document.document_id
  await page.route("**/api/account", route => route.fulfill({
    contentType: "application/json",
    body: JSON.stringify({ id: accountId, name: "Account A" }),
  }))
  await page.route("**/api/documents**", route => route.fulfill({ status: 503 }))
  await openApp(page)
  await replaceStoreRecords(page, [{ key, value: encodeStoredDocument(document, { account: accountId }) }])
  const finishRemoteRequests: Array<() => Promise<void>> = []
  await page.unroute("**/api/documents**")
  await page.route("**/api/documents**", route => {
    finishRemoteRequests.push(() => route.fulfill({ status: 503 }))
  })
  await page.reload()
  await openDocuments(page)
  await page.getByRole("complementary", { name: "Documents" })
    .getByRole("button", { name: "First", exact: true }).click()
  await page.getByRole("button", { name: "Toggle documents" }).click()
  await page.setViewportSize({ width: 390, height: 844 })
  const text = page.getByRole("textbox", { name: "Text", exact: true })
  await expect(text).toHaveValue("First")
  await text.press("Control+End")
  const footer = page.locator(".loomark-footer")
  const retry = footer.getByRole("button", { name: "Retry saving", exact: true })
  await expect(footer.getByRole("button", { name: "Retry sync", exact: true })).toBeHidden()
  await page.evaluate(installDocumentPutFailure, key)
  await text.pressSequentially(" re", { delay: 10 })
  await expect(retry).toHaveCount(0)
  await expect(page.locator(".loomark-save-caption")).toMatchAriaSnapshot("- text: Not saved")
  await text.pressSequentially("vised", { delay: 10 })
  await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Not saved")
  await text.press("Control+Z")
  await expect(text).toHaveValue(nativeUndo)
  await text.press("Control+Shift+Z")
  await expect(text).toHaveValue("First revised")
  await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Not saved")
  await page.evaluate(removeDocumentPutFailure)
  await text.pressSequentially("!")
  await expect(page.locator(".loomark-save-status")).toHaveText("Saved on this device")
  await expect(retry).toBeHidden()
  await Promise.all(finishRemoteRequests.map(finish => finish()))
  await page.unroute("**/api/documents**")
  await page.route("**/api/documents**", route => route.fulfill({ status: 503 }))
  await page.reload()
  await openDocuments(page)
  await page.getByRole("complementary", { name: "Documents" })
    .getByRole("button", { name: "First revised!", exact: true }).click()
  await expect(text).toHaveValue("First revised!")
})

test("native Undo saves an empty document without exporting hint text", async ({ page }) => {
  await openEmptyNew(page)
  const text = page.getByRole("textbox", { name: "Text" })
  const hasVisibleHint = () => text.evaluate(element =>
    element.matches(":placeholder-shown") &&
    Number(getComputedStyle(element, "::placeholder").opacity) > 0)
  await expect(text).toHaveValue("")
  expect(await readStoredDocuments(page)).toEqual([])
  await expect.poll(hasVisibleHint).toBe(true)
  await text.focus()
  await text.pressSequentially("First words")
  await expect.poll(() => readStoredDocuments(page).then(documents => documents[0]?.text)).toBe("First words")
  // Native typing may create several undo groups; every group must remain undoable.
  for (let remaining = 11; remaining > 0 && await text.inputValue() !== ""; remaining--) {
    await text.press("Control+Z")
  }
  await expect(text).toHaveValue("")
  await expect.poll(() => readStoredDocuments(page).then(documents => documents[0]?.text)).toBe("")
  await expect.poll(hasVisibleHint).toBe(false)
  await page.reload()
  await expect(text).toHaveValue("")
  await expect.poll(hasVisibleHint).toBe(false)

  await page.getByRole("button", { name: "New document", exact: true }).first().click()
  await page.getByRole("button", { name: "More actions" }).click()
  const downloadPromise = page.waitForEvent("download")
  await page.locator(".loomark-menu").getByRole("button", { name: "Export Markdown" }).click()
  const download = await downloadPromise
  const stream = await download.createReadStream()
  stream.setEncoding("utf8")
  let downloaded = ""
  for await (const chunk of stream) downloaded += chunk
  expect(downloaded).toBe("")
  expect(await readStoredDocuments(page)).toHaveLength(1)
})

test("visible save caption waits for durable acknowledgement without moving the editor", async ({ page }) => {
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  const status = page.locator(".loomark-save-status")
  await expect(text).toBeVisible()
  await text.pressSequentially("Draft")
  await expect(status).toHaveAccessibleName("Saved on this device")
  await expect(status).toHaveText("Saved on this device")
  const storedDocument = await readStoredDocument(page)
  if (!storedDocument) throw new Error("saved document missing")
  await page.evaluate(installDelayedDocumentCommit, storedDocument.document_id)
  await page.evaluate(() => {
    ;(globalThis as typeof globalThis & { __loomarkDelayedCommitHeld?: boolean })
      .__loomarkDelayedCommitHeld = true
  })
  const before = await text.boundingBox()
  await text.pressSequentially(" revised")
  await expect(status).toHaveText("Saving on this device")
  await expect(status).toHaveAccessibleName("Saving on this device")
  expect(await text.boundingBox()).toEqual(before)
  await page.evaluate(() => {
    ;(globalThis as typeof globalThis & { __loomarkDelayedCommitHeld?: boolean })
      .__loomarkDelayedCommitHeld = false
  })
  await expect(status).toHaveText("Saved on this device")
  expect(await text.boundingBox()).toEqual(before)
  // Inspect the writing workspace, with navigation closed before compact reflow.
  await expect(page.getByRole("button", { name: "Toggle documents" })).toHaveAttribute("aria-expanded", "false")
  for (const width of [320, 390, 1280]) {
    await page.setViewportSize({ width, height: 844 })
    await expect(status.locator(".loomark-save-caption")).toBeVisible()
    await expect.poll(() => status.evaluate(element => {
      const right = element.getBoundingClientRect().right
      const modesLeft = document.querySelector(".loomark-bottom-actions")!.getBoundingClientRect().left
      return right <= modesLeft && document.body.scrollWidth <= innerWidth
    })).toBe(true)
  }
})

async function openDocuments(page: Page): Promise<void> {
  const toggle = page.getByRole("button", { name: "Toggle documents" })
  await expect(toggle).toBeVisible()
  if (await toggle.getAttribute("aria-expanded") === "false") await toggle.click()
  await expect(toggle).toHaveAttribute("aria-expanded", "true")
}

async function openDeleteConfirmation(page: Page, label: string): Promise<void> {
  await openDocuments(page)
  const row = page.getByRole("button", { name: label, exact: true }).locator("..")
  await row.getByRole("button", { name: `Delete "${label}"`, exact: true }).click()
}

function fixtureDocumentId(value: string): string {
  const bytes = new TextEncoder().encode(value)
  let hash = 0
  for (const byte of bytes) hash = (hash * 131 + byte) & 0xffff
  const identity = Array.from({ length: 16 }, (_, index) => (
    index < 14 ? bytes[index] ?? 0 : index === 14 ? hash >>> 8 : hash & 0xff
  ))
  const digits = identity
    .map(byte => byte.toString(16).padStart(2, "0"))
    .join("")
    .split("")
  digits[12] = "4"
  digits[16] = "8"
  const hex = digits.join("")
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`
}

/** A document that is only on this device. */
function decodeStoredDocument(value: unknown): StoredDocument | null {
  const record = decodeDocumentRecord(value)
  return record && !record.replica ? { document_id: record.id, text: record.text } : null
}

async function readStoredDocuments(page: Page): Promise<StoredDocument[]> {
  return (await scanStoreRecords(page))
    .map(record => decodeStoredDocument(record.value))
    .filter((document): document is StoredDocument => document !== null)
    .sort((left, right) => left.document_id < right.document_id ? -1 : left.document_id > right.document_id ? 1 : 0)
}

async function readStoredDocument(page: Page): Promise<StoredDocument | null> {
  return (await readStoredDocuments(page))[0] ?? null
}

async function writeStoredDocumentRaw(
  page: Page,
  key: string | number,
  value: string,
): Promise<void> {
  await page.evaluate(({ databaseName, databaseVersion, storeName, key, value }) => (
    new Promise<void>((resolve, reject) => {
      const open = indexedDB.open(databaseName, databaseVersion)
      open.onupgradeneeded = () => {
        if (!open.result.objectStoreNames.contains(storeName)) {
          open.result.createObjectStore(storeName)
        }
      }
      open.onerror = () => reject(open.error ?? new Error("document database open failed"))
      open.onsuccess = () => {
        const database = open.result
        const transaction = database.transaction(storeName, "readwrite")
        const fail = (error: unknown) => {
          database.close()
          reject(error)
        }
        transaction.onerror = () => fail(transaction.error ?? new Error("document write failed"))
        transaction.onabort = () => fail(transaction.error ?? new Error("document write aborted"))
        transaction.oncomplete = () => {
          database.close()
          resolve()
        }
        transaction.objectStore(storeName).put(value, key)
      }
    })
  ), {
    databaseName: DOCUMENT_DATABASE_NAME,
    databaseVersion: DOCUMENT_DATABASE_VERSION,
    storeName: DOCUMENT_STORE_NAME,
    key,
    value,
  })
}

/** The text of a document of an account. */
function syncedText(value: unknown): string | null {
  const record = decodeDocumentRecord(value)
  return record?.replica && !record.deleting ? record.text : null
}

async function openStoredDocuments(page: Page, documents: StoredDocument[]): Promise<void> {
  await openApp(page)
  await expect(page.getByRole("textbox", { name: "Text" })).toBeVisible()
  // Replace storage from a page of the same origin without Loomark running,
  // so the app cannot write its current document back before it reloads.
  await page.goto("/about/index.html")
  await replaceStoreRecords(page, documents.map(document => ({
    key: document.document_id,
    value: encodeStoredDocument(document),
  })))
  await page.goto("/")
  await openFirstCard(page)
}

async function expectStoredDocument(
  page: Page,
  document: StoredDocument,
): Promise<void> {
  await expect.poll(async () => (
    decodeStoredDocument(await readStoredDocumentRaw(page, document.document_id))
  )).toEqual(document)
}

declare global {
  interface Window {
    scrollFraction(element: Element): number
    scrollToFraction(element: Element, fraction: number): void
  }
}

// How far a pane has scrolled through its text. Text can scroll past its last
// line, where Preview has nothing more to show, so its fraction ends there.
function installScrollFractions(): void {
  const textRange = (element: Element) => {
    const style = getComputedStyle(element)
    const blankBelow = element instanceof HTMLTextAreaElement
      ? Number.parseFloat(style.paddingBottom) - Number.parseFloat(style.scrollPaddingBottom)
      : 0
    return element.scrollHeight - element.clientHeight - blankBelow
  }
  window.scrollFraction = element => Math.min(1, element.scrollTop / textRange(element))
  window.scrollToFraction = (element, fraction) => { element.scrollTop = textRange(element) * fraction }
}

/** Fails every write, or only those of one document. */
function installDocumentPutFailure(target?: string): void {
  const state = globalThis as typeof globalThis & {
    __loomarkDocumentPutFailure?: boolean
    __loomarkDocumentPutFailureCalls?: number
    __loomarkDocumentPutOriginal?: typeof IDBObjectStore.prototype.put
  }
  if (state.__loomarkDocumentPutFailure) return
  const prototype = IDBObjectStore.prototype as any
  const originalPut = prototype.put
  state.__loomarkDocumentPutOriginal = originalPut
  state.__loomarkDocumentPutFailureCalls = 0
  prototype.put = function(this: IDBObjectStore, value: unknown, recordKey?: IDBValidKey) {
    if (target === undefined || recordKey === target) {
      state.__loomarkDocumentPutFailureCalls = (state.__loomarkDocumentPutFailureCalls ?? 0) + 1
      throw new DOMException("full", "QuotaExceededError")
    }
    return originalPut.call(this, value, recordKey)
  }
  state.__loomarkDocumentPutFailure = true
}

// Startup shows the Document index once the repository holds documents that
// the URL does not name; the first card is the most recently changed one.
async function openFirstCard(page: Page): Promise<void> {
  // By keyboard, so later focus rings show as they would without the index.
  const card = page.locator("#loomark-index .grid.cards > .slot:not([hidden]) .card").first()
  await card.press("Enter")
  await expect(page.locator("#loomark-index")).toBeHidden()
}

// Loads Loomark and continues into the Editor, from the Document index when
// startup shows it.
async function openApp(page: Page): Promise<void> {
  await page.goto("/")
  await openEditor(page)
}

// Startup opens the Document index, or the Editor when the URL names a
// document; either way, end up in the Editor.
async function openEditor(page: Page): Promise<void> {
  const card = page.locator("#loomark-index:not(.covered) .grid.cards > .slot:not([hidden]) .card").first()
  const editor = page.locator("#loomark-editor:not([inert]) #loomark-text")
  await expect(card.or(editor)).toBeVisible()
  if (await card.isVisible()) await openFirstCard(page)
}

// Stored documents replaced under the page are read again by a reload, which
// opens the Document index because the URL names a document no longer stored.
async function reloadIntoFirstCard(page: Page): Promise<void> {
  await page.reload()
  await openFirstCard(page)
}

async function waitForRepositoryOpen(page: Page): Promise<void> {
  await waitForWelcome(page)
  await page.getByRole("textbox", { name: "Text" }).fill("# Untitled\n")
  await expect.poll(() => readStoredDocument(page)).toMatchObject({ text: "# Untitled\n" })
}

// Deleting the Welcome document leaves the untouched New document over an
// empty repository, the state a first visit started from before Welcome.
async function openEmptyNew(page: Page): Promise<void> {
  await openApp(page)
  await waitForWelcome(page)
  await openDocuments(page)
  await page.getByRole("button", { name: 'Delete "Welcome to Loomark"', exact: true }).click()
  await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
  const text = page.getByRole("textbox", { name: "Text" })
  await expect(text).toHaveValue("")
  await expect.poll(() => readStoredDocuments(page)).toEqual([])
  const toggle = page.getByRole("button", { name: "Toggle documents" })
  if (await toggle.getAttribute("aria-expanded") === "true") await toggle.click()
  // The toggle reports closed only after the next render; a caller reading
  // it before then would see the sidebar still open.
  await expect(toggle).toHaveAttribute("aria-expanded", "false")
  await text.focus()
}

// An empty repository stores Welcome and opens the Document index with it as
// the only card; choosing the card brings Welcome to the Editor.
async function waitForWelcome(page: Page): Promise<void> {
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(WELCOME_PATTERN)
  await expect.poll(() => readStoredDocument(page)).toMatchObject({ text: expect.stringMatching(WELCOME_PATTERN) })
  await openEditor(page)
}

function installDelayedDocumentAbort(targetKey: string): void {
  const state = globalThis as typeof globalThis & {
    __loomarkDelayedAbortStarted?: boolean
    __loomarkDelayedAbortFinished?: boolean
    __loomarkDelayedAbortOriginal?: typeof IDBObjectStore.prototype.put
  }
  const prototype = IDBObjectStore.prototype as any
  const originalPut = prototype.put
  state.__loomarkDelayedAbortOriginal = originalPut
  state.__loomarkDelayedAbortStarted = false
  state.__loomarkDelayedAbortFinished = false
  prototype.put = function(
    this: IDBObjectStore,
    value: unknown,
    recordKey?: IDBValidKey,
  ) {
    const request = originalPut.call(this, value, recordKey)
    if (recordKey === targetKey) {
      state.__loomarkDelayedAbortStarted = true
      const store = this
      const transaction = this.transaction
      const started = performance.now()
      const keepAlive = () => {
        if (performance.now() - started >= 500) {
          transaction.abort()
          state.__loomarkDelayedAbortFinished = true
          return
        }
        const keepAliveRequest = store.get(recordKey)
        keepAliveRequest.addEventListener("success", keepAlive)
        keepAliveRequest.addEventListener("error", keepAlive)
      }
      keepAlive()
    }
    return request
  }
}

function installDelayedDocumentCommit(targetKey: string): void {
  const state = globalThis as typeof globalThis & {
    __loomarkDelayedCommitActive?: boolean
    __loomarkDelayedCommitHeld?: boolean
    __loomarkDelayedCommitCompletions?: number
    __loomarkDelayedCommitInputs?: number
    __loomarkDelayedCommitPuts?: PutObservation[]
  }
  const prototype = IDBObjectStore.prototype as any
  const originalPut = prototype.put
  state.__loomarkDelayedCommitActive = false
  state.__loomarkDelayedCommitHeld = false
  state.__loomarkDelayedCommitCompletions = 0
  state.__loomarkDelayedCommitInputs = 0
  state.__loomarkDelayedCommitPuts = []
  document.addEventListener("input", () => {
    if (state.__loomarkDelayedCommitActive) {
      state.__loomarkDelayedCommitInputs =
        (state.__loomarkDelayedCommitInputs ?? 0) + 1
    }
  })
  prototype.put = function(
    this: IDBObjectStore,
    value: unknown,
    recordKey?: IDBValidKey,
  ) {
    const request = originalPut.call(this, value, recordKey)
    if (recordKey === targetKey && typeof value === "string") {
      state.__loomarkDelayedCommitPuts?.push({
        at: performance.now(),
        value,
      })
      state.__loomarkDelayedCommitActive = true
      const store = this
      const transaction = this.transaction
      transaction.addEventListener("complete", () => {
        state.__loomarkDelayedCommitActive = false
        state.__loomarkDelayedCommitCompletions =
          (state.__loomarkDelayedCommitCompletions ?? 0) + 1
      })
      transaction.addEventListener("abort", () => {
        state.__loomarkDelayedCommitActive = false
      })
      const started = performance.now()
      const keepAlive = () => {
        if (!state.__loomarkDelayedCommitHeld && performance.now() - started >= 500) return
        const keepAliveRequest = store.get(recordKey)
        keepAliveRequest.addEventListener("success", keepAlive)
      }
      keepAlive()
    }
    return request
  }
}

function removeDocumentPutFailure(): void {
  const state = globalThis as typeof globalThis & {
    __loomarkDocumentPutFailure?: boolean
    __loomarkDocumentPutOriginal?: typeof IDBObjectStore.prototype.put
  }
  if (!state.__loomarkDocumentPutFailure || !state.__loomarkDocumentPutOriginal) return
  IDBObjectStore.prototype.put = state.__loomarkDocumentPutOriginal
  delete state.__loomarkDocumentPutFailure
  delete state.__loomarkDocumentPutOriginal
}

type PutObservation = {
  at: number
  value: string
}

function installDocumentPutLog(targetKey: string): void {
  const state = globalThis as typeof globalThis & {
    __loomarkDocumentPutLog?: PutObservation[]
  }
  const originalPut = IDBObjectStore.prototype.put
  state.__loomarkDocumentPutLog = []
  IDBObjectStore.prototype.put = function(
    this: IDBObjectStore,
    value: unknown,
    recordKey?: IDBValidKey,
  ) {
    if (recordKey === targetKey && typeof value === "string") {
      state.__loomarkDocumentPutLog?.push({ at: performance.now(), value })
    }
    return originalPut.call(this, value, recordKey)
  }
}

async function readDocumentPutLog(page: Page): Promise<PutObservation[]> {
  return page.evaluate(() => (
    (globalThis as typeof globalThis & {
      __loomarkDocumentPutLog?: PutObservation[]
    }).__loomarkDocumentPutLog ?? []
  ))
}

type StoreMutationObservation = {
  method: "put" | "delete"
  key?: IDBValidKey
}

function installStoreMutationLog(): void {
  const state = globalThis as typeof globalThis & {
    __loomarkStoreMutationLog?: StoreMutationObservation[]
  }
  const prototype = IDBObjectStore.prototype as any
  const originalPut = prototype.put
  const originalDelete = prototype.delete
  state.__loomarkStoreMutationLog = []
  prototype.put = function(
    this: IDBObjectStore,
    value: unknown,
    recordKey?: IDBValidKey,
  ) {
    state.__loomarkStoreMutationLog?.push({ method: "put", key: recordKey })
    return originalPut.call(this, value, recordKey)
  }
  prototype.delete = function(this: IDBObjectStore, recordKey: IDBValidKey) {
    state.__loomarkStoreMutationLog?.push({ method: "delete", key: recordKey })
    return originalDelete.call(this, recordKey)
  }
}

async function readStoreMutationLog(page: Page): Promise<StoreMutationObservation[]> {
  return page.evaluate(() => (
    (globalThis as typeof globalThis & {
      __loomarkStoreMutationLog?: StoreMutationObservation[]
    }).__loomarkStoreMutationLog ?? []
  ))
}

test.beforeEach(async ({ page }) => {
  // Static assets have no account endpoint; tests override this signed-out baseline.
  await page.route("**/api/account", route => route.fulfill({ status: 401 }))
})

test("save indicator distinguishes an empty new document from a stored empty document", async ({ page }) => {
  await openEmptyNew(page)
  const indicator = page.locator(".loomark-save-status")
  const text = page.getByRole("textbox", { name: "Text" })
  await expect(text).toHaveValue("")
  await openDocuments(page)
  await expect(page.getByRole("complementary", { name: "Documents" }).getByText("No documents yet")).toBeVisible()

  await text.fill("# Written here\n")
  await expect(indicator).toHaveAttribute("title", "Saving on this device")
  await expect(indicator).toHaveAttribute("title", "Saved on this device")
  await expect.poll(() => readStoredDocuments(page)).toHaveLength(1)

  await text.fill("")
  await expect(indicator).toHaveAttribute("title", "Saving on this device")
  await expect(indicator).toHaveAttribute("title", "Saved on this device")
  await expect.poll(async () => (await readStoredDocuments(page))[0]?.text).toBe("")
  await page.reload()
  await expect(text).toHaveValue("")
  await expect(indicator).toHaveAttribute("title", "Saved on this device")
})

test("Export downloads the current Document text with its Derived name", async ({ page }) => {
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  const source = "## Export name\n\nCurrent text\n"
  await text.fill(source)

  const downloadPromise = page.waitForEvent("download")
  await page.getByRole("button", { name: "More actions" }).click()
  const menu = page.locator(".loomark-menu")
  const exportAction = menu.getByRole("button", { name: "Export Markdown" })
  await exportAction.click()
  const download = await downloadPromise

  expect(download.suggestedFilename()).toBe("Export name.md")
  const stream = await download.createReadStream()
  stream.setEncoding("utf8")
  let downloaded = ""
  for await (const chunk of stream) downloaded += chunk
  expect(downloaded).toBe(source)
})

async function downloadCurrentMarkdown(page: Page): Promise<{ filename: string; text: string }> {
  await page.getByRole("button", { name: "More actions" }).click()
  const pending = page.waitForEvent("download")
  await page.locator(".loomark-menu").getByRole("button", { name: "Export Markdown" }).click()
  const download = await pending
  const stream = await download.createReadStream()
  stream.setEncoding("utf8")
  let text = ""
  for await (const chunk of stream) text += chunk
  return { filename: download.suggestedFilename(), text }
}

for (const persistence of ["failed", "held"] as const) {
  test(`Export rescues latest selection replacement while local save is ${persistence}`, async ({ page }) => {
    await openApp(page)
    const editor = page.getByRole("textbox", { name: "Text" })
    const original = "# Rescue\n\nOriginal paragraph\n"
    await editor.fill(original)
    await expect.poll(async () => (await readStoredDocument(page))?.text).toBe(original)
    const stored = await readStoredDocument(page)
    if (!stored) throw new Error("saved baseline missing")
    if (persistence === "failed") {
      await page.evaluate(installDocumentPutFailure, stored.document_id)
    } else {
      await page.evaluate(installDelayedDocumentCommit, stored.document_id)
      await page.evaluate(() => {
        ;(globalThis as typeof globalThis & { __loomarkDelayedCommitHeld?: boolean })
          .__loomarkDelayedCommitHeld = true
      })
    }
    await editor.evaluate(element => {
      const area = element as HTMLTextAreaElement
      area.focus()
      const start = area.value.indexOf("Original")
      area.setSelectionRange(start, start + "Original".length)
    })
    await page.keyboard.insertText("最新の本文")
    await editor.press("Control+End")
    await editor.pressSequentially("Last edit")
    const latest = "# Rescue\n\n最新の本文 paragraph\nLast edit"
    await expect(editor).toHaveValue(latest)
    const status = page.locator(".loomark-save-status")
    await expect(status).toHaveAccessibleName(persistence === "failed" ? "Not saved" : "Saving on this device")
    if (persistence === "held") {
      await expect.poll(() => page.evaluate(() => (
        globalThis as typeof globalThis & { __loomarkDelayedCommitActive?: boolean }
      ).__loomarkDelayedCommitActive)).toBe(true)
    }
    try {
      expect(await downloadCurrentMarkdown(page)).toEqual({ filename: "Rescue.md", text: latest })
      await expect(editor).toHaveValue(latest)
      await expect(status).not.toHaveAccessibleName("Saved on this device")
      if (persistence === "failed") {
        await expect(status).toHaveAccessibleName("Not saved")
        await expect(page.getByRole("alert")).toHaveCount(0)
        expect((await readStoredDocument(page))?.text).toBe(original)
      } else {
        expect(await page.evaluate(() => (
          globalThis as typeof globalThis & { __loomarkDelayedCommitCompletions?: number }
        ).__loomarkDelayedCommitCompletions)).toBe(0)
      }
    } finally {
      // Release the test transaction only after rescue assertions; export must not depend on it.
      if (persistence === "held") await page.evaluate(() => {
        ;(globalThis as typeof globalThis & { __loomarkDelayedCommitHeld?: boolean })
          .__loomarkDelayedCommitHeld = false
      })
    }
  })
}

test("a loaded offline editor saves and exports locally before reconnecting", async ({ page, context }) => {
  await openApp(page)
  const editor = page.getByRole("textbox", { name: "Text" })
  await editor.fill("# Offline\n")
  await expect.poll(async () => (await readStoredDocument(page))?.text).toBe("# Offline\n")
  const latest = "# Offline\nWritten without a network connection."
  await context.setOffline(true)
  try {
    await editor.press("Control+End")
    await editor.pressSequentially("Written without a network connection.")
    await expect(page.locator(".loomark-save-status")).toHaveAccessibleName("Saved on this device")
    await expect.poll(async () => (await readStoredDocument(page))?.text).toBe(latest)
    expect(await downloadCurrentMarkdown(page)).toEqual({ filename: "Offline.md", text: latest })
  } finally {
    await context.setOffline(false)
  }
  await page.reload()
  await expect(editor).toHaveValue(latest)
})

test("Import creates a new Document without changing the existing Document", async ({ page }) => {
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  const existingText = "# Existing document\n\nKeep this text.\n"
  const normalized = "Imported\ntext\n"
  await text.fill(existingText)
  // The welcome text is stored first.
  await expect.poll(() => readStoredDocuments(page))
    .toEqual([{ document_id: expect.any(String), text: existingText }])
  const [existing] = await readStoredDocuments(page)

  await page.getByLabel("Import Markdown")
    .setInputFiles("tests/fixtures/import-bom-crlf.bin")

  await expect(text).toHaveValue(normalized)
  await expect.poll(() => readStoredDocuments(page)).toHaveLength(2)
  const documents = await readStoredDocuments(page)
  expect(documents).toContainEqual(existing)
  expect(documents).toContainEqual({
    document_id: expect.not.stringMatching(existing.document_id),
    text: normalized,
  })
})

test("menu Import uses the same Markdown file action as the sidebar", async ({ page }) => {
  await openApp(page)
  await page.getByRole("button", { name: "More actions" }).click()
  await page.locator(".loomark-menu").getByLabel("Import Markdown")
    .setInputFiles("tests/fixtures/import-bom-crlf.bin")
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue("Imported\ntext\n")
})

test("importing the same file twice creates two Documents", async ({ page }) => {
  await openEmptyNew(page)
  const file = page.getByLabel("Import Markdown")
  const selected = "tests/fixtures/import-bom-crlf.bin"

  await file.setInputFiles(selected)
  await expect.poll(() => readStoredDocuments(page)).toHaveLength(1)
  await file.setInputFiles(selected)
  await expect.poll(() => readStoredDocuments(page)).toHaveLength(2)
})

async function delayImports(page: Page) {
  await page.evaluate(() => {
    const original = Blob.prototype.arrayBuffer
    const scope = window as typeof window & { releaseImports?: (() => void)[] }
    scope.releaseImports = []
    Blob.prototype.arrayBuffer = async function () {
      const bytes = await original.call(this)
      await new Promise<void>(resolve => scope.releaseImports!.push(resolve))
      return bytes
    }
  })
}

async function holdImport(page: Page) {
  await delayImports(page)
  await page.getByLabel("Import Markdown").setInputFiles("tests/fixtures/import-bom-crlf.bin")
  await page.waitForFunction(() => Reflect.get(window, "releaseImports").length === 1)
  return () => page.evaluate(() => Reflect.get(window, "releaseImports")[0]())
}

for (const forward of [false, true]) {
  test(`an import finishing after Back${forward ? " and Forward" : ""} preserves navigation`, async ({ page }) => {
    const { b } = await openIndexWithAB(page)
    await page.locator(`#loomark-index a.card[id$="${b}"]`).click()
    const text = page.getByRole("textbox", { name: "Text", exact: true })
    await expect(text).toHaveValue("# B\n")
    const release = await holdImport(page)
    await page.goBack()
    await expect(page.locator("#loomark-index")).toBeVisible()
    if (forward) {
      await page.goForward()
      await expect(text).toHaveValue("# B\n")
    }
    await release()
    await expect.poll(() => readStoredDocuments(page).then(ds => ds.map(d => d.text))).toContain("Imported\ntext\n")
    if (!forward) {
      await expect(page.getByRole("link", { name: /Imported/ })).toBeVisible()
      await page.goForward()
    }
    await expect(text).toHaveValue("# B\n")
    await expect(page).toHaveURL(new RegExp(`${b}$`))
  })
}

for (const failNew of [false, true]) {
  test(`deleting the last document keeps pending Import during ${failNew ? "creation retry" : "sign-in"}`, async ({ page }) => {
    await page.route("**/api/account", route => route.fulfill({ status: 401 }))
    await openApp(page)
    await waitForWelcome(page)
    const release = await holdImport(page)
    if (failNew) await page.evaluate(() => Object.defineProperty(crypto, "randomUUID", { configurable: true, value: undefined }))
    await openDeleteConfirmation(page, "Welcome to Loomark")
    await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
    if (failNew) {
      await expect(page.getByRole("button", { name: "Retry creating" })).toBeVisible()
      await page.evaluate(() => Reflect.deleteProperty(crypto, "randomUUID"))
    } else {
      await expect(page.getByRole("textbox", { name: "Text", exact: true })).toHaveValue("")
      const toggle = page.getByRole("button", { name: "Toggle documents" })
      if (await toggle.getAttribute("aria-expanded") === "true") await toggle.click()
      await page.getByRole("button", { name: "More actions" }).click()
      await expect(page.getByRole("button", { name: "Login with Google" })).toBeDisabled()
    }
    await release()
    await expect.poll(() => readStoredDocuments(page).then(ds => ds.map(d => d.text))).toEqual(["Imported\ntext\n"])
    await page.reload()
    await expect.poll(() => readStoredDocuments(page).then(ds => ds.map(d => d.text))).toEqual(["Imported\ntext\n"])
  })
}

test("parallel imports keep completion order across their own URL updates", async ({ page }) => {
  await openApp(page)
  await delayImports(page)
  for (const name of ["first", "second"]) {
    await page.getByLabel("Import Markdown").setInputFiles({ name, mimeType: "text/markdown", buffer: Buffer.from(name) })
    await page.waitForFunction(n => Reflect.get(window, "releaseImports").length === n, name === "first" ? 1 : 2)
  }
  for (const i of [1, 0]) {
    await page.evaluate(i => Reflect.get(window, "releaseImports")[i](), i)
    await expect(page.getByRole("textbox", { name: "Text", exact: true })).toHaveValue(i ? "second" : "first")
  }
})

test("delayed imports preserve composition and remain available after later navigation", async ({ page }) => {
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# Document A\n")
  await expect.poll(() => readStoredDocuments(page)).toHaveLength(1)
  await delayImports(page)
  for (const name of ["Imported B", "Imported C"]) {
    await page.getByLabel("Import Markdown").setInputFiles({
      name: `${name}.md`, mimeType: "text/markdown", buffer: Buffer.from(`# ${name}\n`),
    })
  }
  await expect.poll(() => page.evaluate(() => (
    window as typeof window & { releaseImports?: (() => void)[] }
  ).releaseImports?.length)).toBe(2)
  await text.evaluate(element => {
    const area = element as HTMLTextAreaElement
    ;(window as typeof window & { composingArea?: HTMLTextAreaElement }).composingArea = area
    area.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true }))
    area.value = "# Composing A\n"
    area.dispatchEvent(new InputEvent("input", {
      bubbles: true, composed: true, data: area.value, inputType: "insertCompositionText",
    }))
  })
  // Resolve in reverse order: each import survives; neither may replace the composing textarea.
  await page.evaluate(() => {
    const releases = (window as typeof window & { releaseImports: (() => void)[] }).releaseImports
    for (const release of releases.reverse()) release()
  })
  await expect.poll(() => readStoredDocuments(page)).toHaveLength(3)
  await expect(text).toHaveValue("# Composing A\n")
  expect(await text.evaluate(element => element === (
    window as typeof window & { composingArea?: HTMLTextAreaElement }
  ).composingArea)).toBe(true)
  await text.evaluate(element => element.dispatchEvent(new CompositionEvent("compositionend", {
    bubbles: true, data: "# Composing A\n",
  })))
  await expect.poll(() => readStoredDocuments(page).then(documents => documents.map(document => document.text).sort()))
    .toEqual(["# Composing A\n", "# Imported B\n", "# Imported C\n"])
  await expect(text).toHaveValue("# Composing A\n")
  await openDeleteConfirmation(page, "Composing A")
  await page.getByRole("alertdialog").getByRole("button", { name: "Cancel" }).click()
  await expect(text).toHaveValue("# Composing A\n")
  await page.getByRole("button", { name: "New document", exact: true }).first().click()
  await expect(text).toHaveValue("")
  for (const name of ["Imported B", "Imported C", "Composing A"]) {
    await page.getByRole("button", { name, exact: true }).click()
    await expect(text).toHaveValue(`# ${name}\n`)
  }
  await page.reload()
  await expect(text).toHaveValue("# Composing A\n")
})

test("Sonner import notifications preserve the current writing surface", async ({ page }) => {
  await openApp(page)
  const text = page.locator("#loomark-text")
  await text.fill("# Keep my writing\n")
  await text.evaluate(element => (element as HTMLTextAreaElement).setSelectionRange(2, 6, "backward"))
  for (const mode of ["Text", "Split", "Preview"] as const) {
    await page.setViewportSize({ width: 1280, height: 800 })
    await page.getByRole("tab", { name: mode, exact: true }).click()
    const bounds = await page.locator("#loomark-editor-panels").boundingBox()
    await page.getByLabel("Import Markdown")
      .setInputFiles("tests/fixtures/import-malformed-utf8.md")
    const toast = page.locator('[data-slot="sonner"]').getByRole("alert")
    await expect(toast).toContainText("The Markdown file could not be imported.")
    await expect(toast.getByRole("button")).toHaveCount(1)
    expect(await page.locator("#loomark-editor-panels").boundingBox()).toEqual(bounds)
    const dismiss = toast.getByRole("button", { name: "Close notification" })
    await dismiss.focus()
    await dismiss.press("Enter")
    await expect(page.getByRole("alert")).toHaveCount(0)
    await expect(mode === "Preview" ? page.getByRole("tab", { name: mode, exact: true }) : text).toBeFocused()
    await expect(text).toHaveValue("# Keep my writing\n")
    expect(await text.evaluate(element => {
      const area = element as HTMLTextAreaElement
      return [area.selectionStart, area.selectionEnd, area.selectionDirection]
    })).toEqual([2, 6, "backward"])
  }
  await page.getByLabel("Import Markdown").setInputFiles("tests/fixtures/import-malformed-utf8.md")
  const toggle = page.locator("#loomark-focus-toggle")
  await toggle.click()
  const dismiss = page.getByRole("alert").getByRole("button", { name: "Close notification" })
  await dismiss.focus()
  await dismiss.press("Enter")
  await expect(page.getByRole("alert")).toHaveCount(0)
  await expect(toggle).toBeFocused()
  await expect(toggle).toHaveAttribute("aria-pressed", "true")
})

for (const colorScheme of ["light", "dark"] as const) {
  test(`Sonner respects ${colorScheme} appearance and keyboard focus`, async ({ page }) => {
    await page.emulateMedia({ colorScheme })
    await openApp(page)
    await page.getByLabel("Import Markdown").setInputFiles("tests/fixtures/import-malformed-utf8.md")
    const toast = page.getByRole("alert")
    await expect(toast).toBeVisible()
    const palette = await page.evaluate(() => {
      const host = getComputedStyle(document.querySelector(".loomark-notifications")!)
      const editor = getComputedStyle(document.querySelector(".loomark-viewport")!)
      return ["--rui-background", "--rui-destructive"].map(token => [host.getPropertyValue(token), editor.getPropertyValue(token)])
    })
    for (const [actual, expected] of palette) expect(actual).toBe(expected)
    const close = toast.getByRole("button", { name: "Close notification" })
    await close.focus()
    await expect(close).toBeFocused()
    await expect(close).toHaveCSS("outline-style", "solid")
    await expect(close).toHaveCSS("outline-width", "2px")
  })
}

test("Sonner respects reduced motion and stays out of printed Preview", async ({ page }) => {
  await page.emulateMedia({ reducedMotion: "reduce" })
  await openApp(page)
  await page.getByRole("textbox", { name: "Text" }).fill("# Printed writing\n")
  await page.getByRole("tab", { name: "Preview", exact: true }).click()
  await page.getByLabel("Import Markdown").setInputFiles("tests/fixtures/import-malformed-utf8.md")
  const toast = page.getByRole("alert")
  await expect(toast).toBeVisible()
  await expect.soft(toast).toHaveCSS("transition-duration", "0s")
  for (const focused of [false, true]) {
    if (focused) await page.locator("#loomark-focus-toggle").click()
    await page.emulateMedia({ media: "print", reducedMotion: "no-preference" })
    await expect(page.getByRole("heading", { name: "Printed writing" })).toBeVisible()
    await expect.soft(page.locator("#loomark-focus-toggle")).toBeHidden()
    await expect(page.locator(".loomark-notifications")).toBeHidden()
    await expect(page.locator(".loomark-topbar")).toBeHidden()
    await expect(page.locator(".loomark-footer")).toBeHidden()
    await page.emulateMedia({ media: "screen", reducedMotion: "reduce" })
  }
})

test("a replaced Sonner notification does not inherit the previous swipe", async ({ page }) => {
  await openApp(page)
  const input = page.getByLabel("Import Markdown")
  await input.setInputFiles("tests/fixtures/import-malformed-utf8.md")
  const toast = page.getByRole("alert")
  await expect(toast).toBeVisible()
  const firstId = await toast.getAttribute("data-toast-id")
  const bounds = (await toast.boundingBox())!
  await page.mouse.move(bounds.x + 30, bounds.y + 20)
  await page.mouse.down()
  await page.mouse.move(bounds.x + 70, bounds.y + 20, { steps: 5 })
  await input.setInputFiles("tests/fixtures/import-malformed-utf8.md")
  await expect(toast).not.toHaveAttribute("data-toast-id", firstId!)
  await page.mouse.move(bounds.x + 240, bounds.y + 20, { steps: 5 })
  await page.mouse.up()
  await expect(toast).toHaveAttribute("data-state", "open")
  // The replacement still expires normally; it does not retain the old hover.
  await page.mouse.move(600, 100)
  await expect(toast).toBeHidden({ timeout: 10_000 })
})

test("separately completed concurrent import failures each notify", async ({ page }) => {
  await openEmptyNew(page)
  await expect(page.getByRole("textbox", { name: "Text" })).toBeVisible()
  await page.evaluate(() => {
    const failures: Array<() => void> = []
    Object.assign(window, { failNextImport: () => failures.shift()!(), pendingImportReads: () => failures.length })
    File.prototype.arrayBuffer = function () {
      return new Promise<ArrayBuffer>((_, reject) => {
        failures.push(() => reject(new Error("Import read failed")))
      })
    }
  })
  const input = page.getByLabel("Import Markdown")
  await input.setInputFiles("tests/fixtures/import-malformed-utf8.md")
  await input.setInputFiles("tests/fixtures/import-malformed-utf8.md")
  await expect.poll(() => page.evaluate(() =>
    (window as unknown as { pendingImportReads(): number }).pendingImportReads(),
  )).toBe(2)
  const failNext = () => page.evaluate(() =>
    (window as unknown as { failNextImport(): void }).failNextImport(),
  )
  await failNext()
  const toast = page.getByRole("alert")
  await expect(toast).toContainText("The Markdown file could not be imported.")
  await expect(toast).toHaveAttribute("data-variant", "destructive")
  const firstId = await toast.getAttribute("data-toast-id")
  await toast.getByRole("button", { name: "Close notification" }).click()
  await expect(toast).toBeHidden()
  await failNext()
  await expect(toast).toContainText("The Markdown file could not be imported.")
  await expect(toast).toHaveAttribute("data-variant", "destructive")
  await expect(toast).not.toHaveAttribute("data-toast-id", firstId!)
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue("")
})

test("Import rejects malformed UTF-8 without creating a Source", async ({ page }) => {
  await openEmptyNew(page)
  await page.getByLabel("Import Markdown")
    .setInputFiles("tests/fixtures/import-malformed-utf8.md")

  await expect(page.getByRole("alert")).toBeVisible()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue("")
  expect(await readStoredDocuments(page)).toEqual([])
  await page.setViewportSize({ width: 390, height: 844 })
  await page.evaluate(() => {
    Object.defineProperty(window.visualViewport!, "height", { configurable: true, get: () => 360 })
    window.visualViewport!.dispatchEvent(new Event("resize"))
  })
  for (const focused of [false, true]) {
    if (focused) {
      // The simulated keyboard can hide the toggle; enter Focus Mode directly.
      await page.locator("#loomark-focus-toggle").evaluate(element => (element as HTMLButtonElement).click())
      await page.getByLabel("Import Markdown")
        .setInputFiles("tests/fixtures/import-malformed-utf8.md")
    }
    const dismiss = page.getByRole("alert").getByRole("button", { name: "Close notification" })
    await expect.poll(() => dismiss.evaluate(element => {
      const bounds = element.getBoundingClientRect()
      return bounds.top >= 0 && bounds.bottom <= 360 &&
        element.contains(document.elementFromPoint(bounds.x + bounds.width / 2, bounds.y + bounds.height / 2))
    })).toBe(true)
    await dismiss.click()
    await expect(page.getByRole("alert")).toHaveCount(0)
    await expect(page.locator("#loomark-focus-toggle")).toHaveAttribute("aria-pressed", String(focused))
  }
})

test("mode changes preserve native text selection and Undo", async ({ page }) => {
  await openApp(page)
  await page.waitForLoadState("networkidle")
  await expect(page.getByRole("textbox", { name: "Text" }))
    .toHaveAttribute("autocomplete", "off")
  await expect(page.getByRole("textbox", { name: "Text" }))
    .toHaveAttribute("autocorrect", "off")

  const text = page.getByRole("textbox", { name: "Text" })
  const textTab = page.getByRole("tab", { name: "Text" })
  const previewTab = page.getByRole("tab", { name: "Preview" })
  const splitTab = page.getByRole("tab", { name: "Split" })
  const preview = page.getByRole("region", { name: "Markdown preview" })

  await expect(text).toBeVisible()
  await expect(text).toBeFocused()
  await waitForRepositoryOpen(page)
  await expect(textTab).toHaveAttribute("aria-selected", "true")
  await expect(previewTab).toHaveAttribute("aria-selected", "false")
  await expect(splitTab).toHaveAttribute("aria-selected", "false")
  await expect.poll(() => readStoredDocument(page)).toEqual({
    document_id: expect.any(String),
    text: "# Untitled\n",
  })
  await text.pressSequentially("abc")
  await text.evaluate(element => (element as HTMLTextAreaElement).setSelectionRange(1, 2, "backward"))

  await previewTab.click()
  await expect(text).toBeHidden()
  await expect(preview).toBeVisible()

  await splitTab.click()
  await expect(text).toBeVisible()
  await expect(preview).toBeVisible()
  await expect(page.getByRole("slider", { name: "Resize editor and preview" })).toBeVisible()

  await textTab.click()
  await expect(text).toBeVisible()
  await expect(preview).toBeHidden()
  expect(await text.evaluate(element => ({
    start: (element as HTMLTextAreaElement).selectionStart,
    end: (element as HTMLTextAreaElement).selectionEnd,
    direction: (element as HTMLTextAreaElement).selectionDirection,
  }))).toEqual({ start: 1, end: 2, direction: "backward" })
  await text.focus()
  await page.keyboard.press("Control+Z")
  if (await text.inputValue() !== "# Untitled\n") {
    await page.keyboard.press("Control+Z")
  }
  await expect(text).toHaveValue("# Untitled\n")
})

test("forced colors keep writing controls and the selected mode distinguishable", async ({ page }) => {
  await page.emulateMedia({ forcedColors: "active" })
  await page.setViewportSize({ width: 320, height: 360 })
  await openApp(page)
  await page.getByRole("textbox", { name: "Text" }).fill("Contrast check")
  await expect(page.getByRole("status", { name: "Saved on this device", exact: true })).toBeVisible()
  const hasVisibleGraphic = async (control: Locator) => {
    const image = await control.screenshot()
    return page.evaluate(async encoded => {
      const bytes = Uint8Array.from(atob(encoded), value => value.charCodeAt(0))
      const bitmap = await createImageBitmap(new Blob([bytes], { type: "image/png" }))
      const canvas = new OffscreenCanvas(bitmap.width, bitmap.height)
      const context = canvas.getContext("2d")!
      context.drawImage(bitmap, 0, 0)
      // Ignore the border/focus ring: a blank button still has those.
      const pixels = context.getImageData(
        Math.floor(bitmap.width / 4), Math.floor(bitmap.height / 4),
        Math.floor(bitmap.width / 2), Math.floor(bitmap.height / 2),
      ).data
      bitmap.close()
      return pixels.some((value, index) => value !== pixels[index % 4])
    }, image.toString("base64"))
  }
  for (const mode of ["Text", "Split", "Preview"]) {
    await page.getByRole("tab", { name: mode, exact: true }).click()
    for (const name of ["Toggle documents", "New document", "More actions"]) {
      expect(await hasVisibleGraphic(page.getByRole("button", { name, exact: true })), name).toBe(true)
    }
    for (const name of ["Text", "Split", "Preview"]) {
      expect(await hasVisibleGraphic(page.getByRole("tab", { name, exact: true })), name).toBe(true)
    }
    await expect.poll(() => page.getByRole("tab", { selected: true }).evaluate(element => (
      getComputedStyle(element).backgroundColor !== getComputedStyle(
        document.querySelector('[role="tab"][aria-selected="false"]')!,
      ).backgroundColor
    ))).toBe(true)
  }
  const more = page.getByRole("button", { name: "More actions" })
  await more.focus()
  await more.press("Enter")
  const exportAction = page.locator(".loomark-menu").getByRole("button", { name: "Export Markdown" })
  await exportAction.focus()
  expect(await exportAction.evaluate(element => Number.parseFloat(getComputedStyle(element).outlineWidth))).toBeGreaterThan(0)
  await page.keyboard.press("Escape")
  await expect(more).toBeFocused()
})

test("native zoom does not freeze editor height when the viewport grows", async ({ browser, baseURL, browserName }) => {
  test.skip(browserName !== "chromium", "Chromium only: zooms through CDP")
  const context = await browser.newContext({
    baseURL, viewport: { width: 390, height: 380 }, isMobile: true, hasTouch: true,
  })
  try {
    const page = await context.newPage()
    await openApp(page)
    const root = page.locator("#loomark-root")
    await expect.poll(() => root.evaluate(element => element.getBoundingClientRect().height)).toBe(380)
    const cdp = await context.newCDPSession(page)
    await cdp.send("Emulation.setPageScaleFactor", { pageScaleFactor: 2 })
    await expect.poll(() => page.evaluate(() => window.visualViewport!.scale)).toBe(2)
    expect(await root.evaluate(element => element.getBoundingClientRect().height)).toBe(380)

    // Native viewport metrics, not overridden getters or synthetic resize events.
    await page.setViewportSize({ width: 390, height: 844 })
    await expect.poll(() => page.evaluate(() => window.visualViewport!.height)).toBe(422)
    await expect.poll(() => root.evaluate(element => element.getBoundingClientRect().height)).toBe(844)
    expect(await page.evaluate(() => {
      const viewport = window.visualViewport!
      return document.querySelector("#loomark-root")!.getBoundingClientRect().bottom
        >= viewport.offsetTop + viewport.height
    })).toBe(true)
  } finally {
    await context.close()
  }
})

for (const mode of ["Text", "Split"] as const) {
  test(`visual keyboard viewport keeps the current line and native editing state in ${mode}`, async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 })
    await openApp(page)
    const editor = page.getByRole("textbox", { name: "Text" })
    await page.getByRole("tab", { name: mode, exact: true }).click()
    const footer = page.locator(".loomark-footer")
    await expect(footer).toBeVisible()
    const content = Array.from({ length: 80 }, (_, i) => `Line ${i}`).join("\n")
    await editor.fill(content)
    await editor.press("Control+End")
    // One native edit avoids assuming how the browser groups a typed sequence.
    await editor.press("x")

    // Desktop automation cannot open an OS keyboard. Change only the visual
    // viewport: shrinking the entire Playwright viewport would miss this bug.
    const viewport = async (height: number, offsetTop: number, scale = 1, event = "resize") => {
      await page.evaluate(({ height, offsetTop, scale, event }) => {
        for (const [key, value] of Object.entries({ height, offsetTop, scale })) {
          Object.defineProperty(window.visualViewport!, key, { configurable: true, get: () => value })
        }
        window.visualViewport!.dispatchEvent(new Event(event))
      }, { height, offsetTop, scale, event })
      await page.evaluate(() => new Promise<void>(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
    }
    const lineIsVisible = () => editor.evaluate(element => {
      const area = element as HTMLTextAreaElement
      const rect = area.getBoundingClientRect(), style = getComputedStyle(area)
      const endpoint = area.selectionDirection === "backward" ? area.selectionStart : area.selectionEnd
      const line = area.value.slice(0, endpoint).split("\n").length - 1
      const lineHeight = Number.parseFloat(style.lineHeight)
      const lineTop = rect.top + Number.parseFloat(style.paddingTop)
        + line * lineHeight - area.scrollTop
      const lineBottom = lineTop + lineHeight
      const y = lineTop + lineHeight / 2
      const viewport = window.visualViewport!
      const footer = document.querySelector(".loomark-footer")!
      const footerTop = footer.getClientRects().length
        ? footer.getBoundingClientRect().top
        : Number.POSITIVE_INFINITY
      const headerBottom = document.querySelector(".loomark-topbar")!.getBoundingClientRect().bottom
      return lineTop >= Math.max(rect.top, viewport.offsetTop, headerBottom) - 1
        && lineBottom <= Math.min(rect.bottom, footerTop, viewport.offsetTop + viewport.height) + 1
        && document.elementFromPoint(rect.left + Number.parseFloat(style.paddingLeft) + 8, y) === area
    })
    // Pinch zoom alone must not remove the controls or reflow the editor.
    await viewport(422, 0, 2)
    await expect(footer).toBeVisible()
    await viewport(380, 32)
    await expect(footer).toBeHidden()
    const bottomPane = mode === "Text" ? editor : page.locator("#loomark-preview-scroll")
    expect(await bottomPane.evaluate(element => element.getBoundingClientRect().bottom))
      .toBeCloseTo(380 + 32, 0)
    await expect.poll(lineIsVisible).toBe(true)
    await expect(editor).toBeFocused()
    await expect(editor).toHaveValue(content + "x")
    expect(await editor.evaluate(element => (element as HTMLTextAreaElement).selectionStart)).toBe(content.length + 1)

    await viewport(380, 64, 1, "scroll")
    const root = page.locator("#loomark-root")
    expect(await root.evaluate(element => element.getBoundingClientRect().top)).toBe(64)
    await expect.poll(lineIsVisible).toBe(true)
    await expect(footer).toBeHidden()
    const toggle = await page.getByRole("button", { name: "Toggle documents" }).boundingBox()
    expect(toggle!.y).toBeGreaterThanOrEqual(64)
    // Panning to the layout bottom does not restore the space taken by the keyboard.
    await viewport(380, 844 - 380, 1, "scroll")
    await expect(footer).toBeHidden()
    await expect.poll(lineIsVisible).toBe(true)
    const beforeZoom = await root.boundingBox()
    await viewport(190, 120, 2)
    expect(await root.boundingBox()).toEqual(beforeZoom)
    await expect(footer).toBeHidden()

    // A recovered height must not stay frozen while zoomed, or retain the old pan.
    await viewport(422, 120, 2)
    expect(await root.evaluate(element => element.getBoundingClientRect().height)).toBe(844)
    expect(await root.evaluate(element => element.getBoundingClientRect().top)).toBe(0)
    await expect(footer).toBeVisible()
    await viewport(160, 100, 2)
    expect(await root.evaluate(element => element.getBoundingClientRect().height)).toBe(320)
    await expect(footer).toBeHidden()

    // Keyboard dismissal restores space without resetting native undo.
    await viewport(844, 0)
    await expect(footer).toBeVisible()
    expect(await root.evaluate(element => element.getBoundingClientRect().height)).toBe(844)
    await editor.press("Control+z")
    await expect(editor).toHaveValue(content)
    // A backward selection keeps its active endpoint, not just the document end.
    await editor.press("Control+End")
    await editor.press("Control+Shift+Home")
    const selection = await editor.evaluate(element => {
      const area = element as HTMLTextAreaElement
      return [area.selectionStart, area.selectionEnd, area.selectionDirection]
    })
    await viewport(320, 0)
    await expect.poll(lineIsVisible).toBe(true)
    expect(await editor.evaluate(element => {
      const area = element as HTMLTextAreaElement
      return [area.selectionStart, area.selectionEnd, area.selectionDirection]
    })).toEqual(selection)

    // Save failure does not add a floating notification over the writing surface.
    await page.evaluate(installDocumentPutFailure, undefined)
    await editor.press("Control+End")
    await editor.pressSequentially(" unsaved")
    await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Not saved")
    await expect(page.getByRole("alert")).toHaveCount(0)
    await expect(footer).toBeVisible()
    await expect(page.locator(".loomark-save-status")).toBeInViewport()
    await expect(page.locator(".loomark-save-status")).toHaveAccessibleName("Not saved")
    await expect(page.locator(".loomark-bottom-actions")).toBeHidden()
    await expect(page.locator("#loomark-focus-toggle")).toBeHidden()
    // The footer that stays above the keyboard must not cover the writing line.
    await editor.press("Enter")
    await editor.press("y")
    await expect.poll(lineIsVisible).toBe(true)
  })
}

test("increased text spacing preserves readable status and native caret navigation", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 360 })
  await openApp(page)
  await page.addStyleTag({ content: "* { line-height:1.5 !important; letter-spacing:.12em !important; word-spacing:.16em !important; } p { margin-bottom:2em !important; }" })
  const editor = page.getByRole("textbox", { name: "Text" })
  const text = Array.from({ length: 100 }, (_, i) => `Line ${i}`).join("\n")
  await editor.fill(text)
  const status = page.getByRole("status", { name: "Saved on this device", exact: true })
  await expect(status).toBeVisible()
  const layout = await status.evaluate(element => {
    const rect = element.getBoundingClientRect()
    const caption = element.querySelector(".loomark-save-caption")!.getBoundingClientRect()
    return { contained: caption.right <= rect.right && caption.top >= rect.top && caption.bottom <= rect.bottom }
  })
  expect(layout.contained).toBe(true)
  for (const mode of ["Text", "Split"]) {
    await page.getByRole("tab", { name: mode, exact: true }).click()
    if (mode === "Split") await expect(page.getByRole("region", { name: "Markdown preview" })).toBeVisible()
    for (const key of ["Control+End", "PageUp", "Control+Home", "PageDown", "Shift+PageDown", "Control+Shift+End"]) {
      await editor.press(key)
      await expect.poll(() => editor.evaluate(element => {
        const area = element as HTMLTextAreaElement, rect = area.getBoundingClientRect(), style = getComputedStyle(area)
        const endpoint = area.selectionDirection === "backward" ? area.selectionStart : area.selectionEnd
        // Short lines remain unwrapped with these spacing overrides.
        const line = area.value.slice(0, endpoint).split("\n").length - 1
        const y = rect.top + Number.parseFloat(style.paddingTop) + (line + 0.5) * Number.parseFloat(style.lineHeight) - area.scrollTop
        return document.elementFromPoint(rect.left + Number.parseFloat(style.paddingLeft) + 8, y) === area
      })).toBe(true)
      await expect(editor).toHaveValue(text)
    }
  }
})

type PaintedTextArea = {
  height: number
  lineHeight: number
  firstLineTop: number
  dotRows: number[]
  textLines: { top: number; bottom: number }[]
}

// Reads painted pixels rather than computed styles: the grid has drifted from
// the text while every computed value looked right.
async function readPaintedTextArea(page: Page): Promise<PaintedTextArea> {
  const layout = await page.getByRole("textbox", { name: "Text" }).evaluate(element => {
    const bounds = element.getBoundingClientRect(), style = getComputedStyle(element)
    const top = document.querySelector(".loomark-topbar")!.getBoundingClientRect().bottom
    const bottom = document.querySelector(".loomark-footer")!.getBoundingClientRect().top
    return {
      clip: { x: bounds.left, y: top, width: bounds.width, height: bottom - top },
      contentLeft: Number.parseFloat(style.paddingLeft),
      lineHeight: Number.parseFloat(style.lineHeight),
      firstLineTop: bounds.top + Number.parseFloat(style.paddingTop) - element.scrollTop - top,
    }
  })
  const image = await page.screenshot({ clip: layout.clip, scale: "css" })
  const painted = await page.evaluate(async ({ encoded, contentLeft }) => {
    const bytes = Uint8Array.from(atob(encoded), value => value.charCodeAt(0))
    const bitmap = await createImageBitmap(new Blob([bytes], { type: "image/png" }))
    const canvas = new OffscreenCanvas(bitmap.width, bitmap.height)
    const context = canvas.getContext("2d")!
    context.drawImage(bitmap, 0, 0)
    const { data, width, height } = context.getImageData(0, 0, bitmap.width, bitmap.height)
    bitmap.close()
    const brightness = (x: number, y: number) => data[(y * width + x) * 4 + 1]
    let paper = 0
    for (let y = 0; y < height; y++) paper = Math.max(paper, brightness(8, y))
    const markedRuns = (left: number, right: number, contrast: number) => {
      const runs: number[][] = []
      for (let y = 0; y < height; y++) {
        let marked = false
        for (let x = left; x < right && !marked; x++) marked = brightness(x, y) < paper - contrast
        if (!marked) continue
        const run = runs.at(-1)
        if (run && y - run.at(-1)! <= 1) run.push(y)
        else runs.push([y])
      }
      return runs
    }
    // Dots are read in the empty margin and glyphs at the start of the measure,
    // so neither is mistaken for the other.
    return {
      height,
      dotRows: markedRuns(8, contentLeft - 8, 8).map(run => (run[0] + run.at(-1)!) / 2),
      textLines: markedRuns(contentLeft, contentLeft + 60, 80).map(run => ({ top: run[0], bottom: run.at(-1)! })),
    }
  }, { encoded: image.toString("base64"), contentLeft: layout.contentLeft })
  return { ...painted, lineHeight: layout.lineHeight, firstLineTop: layout.firstLineTop }
}

function expectDotGridOnTextLines(painted: PaintedTextArea, label: string) {
  const { height, lineHeight, firstLineTop, dotRows, textLines } = painted
  for (const row of dotRows) {
    const offset = (((row - firstLineTop) % lineHeight) + lineHeight) % lineHeight
    expect(Math.min(offset, lineHeight - offset), `${label}: dot row ${row} on a line boundary`).toBeLessThanOrEqual(1)
  }
  // Lines near the bars may have their dot rows hidden beneath them.
  const visibleLines = textLines.filter(line => line.top > lineHeight && line.bottom < height - lineHeight)
  expect(visibleLines.length, label).toBeGreaterThan(10)
  const gapsToDotsAbove = visibleLines.map(line => {
    const above = Math.max(...dotRows.filter(row => row < line.top))
    const below = Math.min(...dotRows.filter(row => row > line.bottom))
    expect(Math.abs(below - above - lineHeight), `${label}: line ${line.top} between adjacent dot rows`).toBeLessThanOrEqual(1)
    return line.top - above
  })
  // Drift shows as this gap changing down the page.
  expect(Math.max(...gapsToDotsAbove) - Math.min(...gapsToDotsAbove), `${label}: drift`).toBeLessThanOrEqual(1.5)
}

for (const spacing of ["default", "increased"] as const) {
  test(`dot grid stays between Text lines through a long document with ${spacing} line spacing`, async ({ page }) => {
    await page.emulateMedia({ colorScheme: "light" })
    await page.setViewportSize({ width: 1280, height: 800 })
    await page.addInitScript(installScrollFractions)
    await openApp(page)
    if (spacing === "increased") await page.addStyleTag({ content: "* { line-height:1.5 !important }" })
    const area = page.getByRole("textbox", { name: "Text" })
    await area.fill(Array.from({ length: 400 }, (_, i) => `Line ${i + 1}`).join("\n"))
    await area.blur()
    // Halfway through a line, a grid that ignores scrolling cannot line up by chance.
    for (const position of ["top", "halfway through a line", "end"] as const) {
      await area.evaluate((element, position) => {
        const lineHeight = Number.parseFloat(getComputedStyle(element).lineHeight)
        // The end shows the last line above the controls, not the space below it.
        if (position === "end") window.scrollToFraction(element, 1)
        else element.scrollTop = position === "top" ? 0 : Math.round(160.5 * lineHeight)
      }, position)
      await page.evaluate(() => new Promise(resolve =>
        requestAnimationFrame(() => requestAnimationFrame(resolve))))
      expectDotGridOnTextLines(await readPaintedTextArea(page), `scrolled to ${position}`)
    }
  })
}

test("writing scrolls past the end until the last line reaches the first line's height in Text and Split", async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 800 })
  await openApp(page)
  const area = page.getByRole("textbox", { name: "Text" })
  await area.fill(Array.from({ length: 80 }, (_, i) => `Line ${i + 1}`).join("\n"))
  const lastLineTop = () => area.evaluate(element => {
    const textarea = element as HTMLTextAreaElement
    const style = getComputedStyle(textarea)
    textarea.scrollTop = textarea.scrollHeight
    return Number.parseFloat(style.paddingTop) + 79 * Number.parseFloat(style.lineHeight) - textarea.scrollTop
  })
  expect(await lastLineTop()).toBeCloseTo(70, 0)
  // The frame masks the text, so a frame that ignores its content prints nothing.
  await page.emulateMedia({ media: "print" })
  const printed = await page.evaluate(() => [".loomark-source-frame", "#loomark-text"]
    .map(selector => document.querySelector(selector)!.getBoundingClientRect().height))
  expect(printed[0]).toBeGreaterThanOrEqual(printed[1])
  await page.emulateMedia({ media: "screen" })
  await page.getByRole("tab", { name: "Split" }).click()
  expect(await lastLineTop()).toBeCloseTo(70, 0)
})

for (const mode of ["Text", "Split"] as const) {
  test(`current native writing line stays visible outside chrome in ${mode}`, async ({ page }) => {
    for (const [scenario, { width, height, failure, minimumSplit = false }] of [
      { width: 1280, height: 900, failure: false },
      { width: 390, height: 844, failure: false },
      { width: 320, height: 640, failure: false },
      { width: 320, height: 360, failure: false },
      { width: 320, height: 360, failure: true },
      { width: 320, height: 360, failure: true, minimumSplit: true },
    ].entries()) {
      await page.setViewportSize({ width, height })
      await openApp(page)
      await openEditor(page)
      const editor = page.getByRole("textbox", { name: "Text" })
      const toggle = page.getByRole("button", { name: "Toggle documents" })
      if (await toggle.getAttribute("aria-expanded") === "true") await toggle.click()
      await expect(toggle).toHaveAttribute("aria-expanded", "false")
      await page.getByRole("tab", { name: mode, exact: true }).click()
      if (mode === "Split" && minimumSplit) {
        await page.getByRole("slider", { name: "Resize editor and preview" }).fill("25")
      }
      if (failure) await page.evaluate(installDocumentPutFailure, undefined)
      // Returning to the preceding scenario's saved text clears its save error.
      // Keep each fixture distinct so typing still leaves an unsaved document.
      await editor.fill(`# Writing ${scenario}\n\n` + "Short line.\n".repeat(80))
      if (failure) await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Not saved")
      await editor.press("Control+End")
      await editor.pressSequentially("Current line")
      if (failure) await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Not saved")
      await expect.poll(() => editor.evaluate(element => {
        const area = element as HTMLTextAreaElement
        const style = getComputedStyle(area), rect = area.getBoundingClientRect()
        // Every fixture line fits without wrapping. Check the actual selected line,
        // not scrollHeight or the amount of padding after the document.
        const endpoint = area.selectionDirection === "backward" ? area.selectionStart : area.selectionEnd
        const line = area.value.slice(0, endpoint).split("\n").length - 1
        const lineHeight = Number.parseFloat(style.lineHeight)
        const top = rect.top + Number.parseFloat(style.paddingTop) + line * lineHeight - area.scrollTop
        const bottom = top + lineHeight
        const y = (top + bottom) / 2
        const x = rect.left + Number.parseFloat(style.paddingLeft) + 8
        const footer = document.querySelector(".loomark-footer")!.getBoundingClientRect()
        const header = document.querySelector(".loomark-topbar")!.getBoundingClientRect()
        return {
          atEnd: area.selectionStart === area.value.length,
          lineOutsideChrome: top >= header.bottom - 1 && bottom <= footer.top + 1,
          lineInsideInput: top >= rect.top - 1 && bottom <= rect.bottom + 1,
          unobscured: document.elementFromPoint(x, y) === area,
        }
      })).toEqual({ atEnd: true, lineOutsideChrome: true, lineInsideInput: true, unobscured: true })
      if (mode === "Split" && minimumSplit) {
        const panes = await page.locator("#loomark-editor-panels").evaluate(group => {
          const text = group.querySelector<HTMLElement>("#loomark-text-pane")!
          const preview = group.querySelector<HTMLElement>('[data-side="second"]')!
          return {
            writingHeight: text.getBoundingClientRect().height,
            previewContained: preview.getBoundingClientRect().bottom <= group.getBoundingClientRect().bottom + 1,
          }
        })
        expect(panes.writingHeight).toBeGreaterThanOrEqual(112)
        expect(panes.previewContained).toBe(true)
      }
    }
  })
}

test("scrollable text extends behind both bars without a separate blank frame", async ({ page }) => {
  for (const [visit, size] of [{ width: 1280, height: 900 }, { width: 390, height: 844 }].entries()) {
    await page.setViewportSize(size)
    await openApp(page)
    await openEditor(page)
    const source = page.getByRole("textbox", { name: "Text" })
    const content = Array.from({ length: 90 }, (_, i) => `Line ${i + 1}`).join("\n")
    await source.fill(content)
    const bounds = async (selector: string) => page.locator(selector).evaluate(element => {
      const { top, bottom } = element.getBoundingClientRect()
      return { top, bottom }
    })
    const shell = await bounds("#loomark-editor")
    await expect.poll(() => bounds("#loomark-text")).toEqual(shell)
    // A manual reading scroll must not be pulled back to the selection endpoint.
    await source.press("Control+End")
    // Firefox may scroll to the caret a frame later; a reader scrolls after it.
    await page.evaluate(() => new Promise(resolve =>
      requestAnimationFrame(() => requestAnimationFrame(resolve))))
    await source.evaluate(element => { element.scrollTop = 300 })
    await page.evaluate(() => new Promise(resolve =>
      requestAnimationFrame(() => requestAnimationFrame(resolve))))
    expect(await source.evaluate(element => element.scrollTop)).toBe(300)

    await page.getByRole("tab", { name: "Preview", exact: true }).click()
    await expect.poll(() => bounds("#loomark-preview-scroll")).toEqual(shell)
    const preview = page.locator("#loomark-preview-scroll")
    await preview.evaluate(element => { element.scrollTop = element.scrollHeight })
    const lastLine = await bounds("#loomark-preview-scroll .rmd-preview-content > :last-child")
    expect(lastLine.bottom).toBeLessThan((await bounds(".loomark-footer")).top)
    await page.getByRole("tab", { name: "Text", exact: true }).click()
    await expect(source).toHaveValue(content)
  }
})

test("first edit with full storage stays unsaved without a duplicate toast", async ({ page }) => {
  await page.addInitScript(installDocumentPutFailure, undefined)
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await expect(text).toHaveValue(WELCOME_PATTERN)
  expect(await readStoredDocuments(page)).toEqual([])
  await text.fill("# Full\n")
  await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Not saved")
  await expect(page.getByRole("alert")).toHaveCount(0)
  await expect(page.getByRole("button", { name: "Retry saving" })).toHaveCount(0)
  await expect(page.getByRole("heading", { name: "Document recovery" })).toHaveCount(0)
  expect(await readStoredDocuments(page)).toEqual([])
  await page.getByRole("button", { name: "More actions" }).click()
  await expect(page.locator(".loomark-menu")).toContainText("Not saved")
  await expect(page.locator(".loomark-menu")).not.toContainText("Write to save")
})

test("opening and saving persist only authoritative Source records", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const text = page.getByRole("textbox", { name: "Text" })
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")

  await text.fill("# Source only\n")
  await expect.poll(() => readStoredDocument(page)).toEqual({
    document_id: baseline.document_id,
    text: "# Source only\n",
  })
  await page.reload()
  await expect(text).toHaveValue("# Source only\n")
  const savedRaw = await readStoredDocumentRaw(page, baseline.document_id)
  expect(JSON.parse(savedRaw as string)).toEqual({
    id: baseline.document_id,
    text: "# Source only\n",
    changed_at: expect.any(Number),
    deleting: false,
  })
})

test("Sync transfers the current document while preserving native selection and Undo", async ({ page }) => {
  const accountId = "account-a"
  await page.route("**/api/account", route => route.fulfill({
    status: 200,
    contentType: "application/json",
    body: JSON.stringify({ id: accountId, name: "Account A" }),
  }))
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# Local\n")
  await expect.poll(() => readStoredDocument(page)).not.toBeNull()
  await text.press("Control+End")
  await text.press("x")
  await expect.poll(() => readStoredDocument(page).then(document => document?.text)).toBe("# Local\nx")
  const document = await readStoredDocument(page)
  if (!document) throw new Error("baseline Source missing")
  const key = document.document_id
  await text.evaluate(element => {
    const area = element as HTMLTextAreaElement
    area.setSelectionRange(1, 3)
  })

  await page.getByRole("button", { name: "More actions" }).click()
  await page.getByRole("button", { name: "Sync", exact: true }).click()
  await expect.poll(async () => syncedText(
    await readStoredDocumentRaw(page, key),
  )).toBe("# Local\nx")
  expect(await text.evaluate(element => ({
    start: (element as HTMLTextAreaElement).selectionStart,
    end: (element as HTMLTextAreaElement).selectionEnd,
  }))).toEqual({ start: 1, end: 3 })
  await text.focus()
  await text.press("Control+Z")
  await expect(text).toHaveValue("# Local\n")
  await expect.poll(async () => syncedText(await readStoredDocumentRaw(page, key))).toBe("# Local\n")
})

test("account retry remains available in the narrow layout", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 })
  let available = false
  await page.route("**/api/account", route => route.fulfill({
    status: available ? 401 : 503,
  }))
  await openApp(page)
  await page.getByRole("button", { name: "More actions" }).click()
  const retry = page.getByRole("button", { name: "Check account connection" })
  await expect(retry).toBeInViewport()
  await expect(page.getByRole("button", { name: "Login with Google" })).toHaveCount(0)
  await expect(page.getByRole("button", { name: "Retry account" })).toHaveCount(0)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# Kept while account lookup recovers\n")
  available = true
  await retry.click()
  await expect(page.getByRole("button", { name: "Login with Google" })).toBeEnabled()
  await expect(text).toHaveValue("# Kept while account lookup recovers\n")
})

test("an absent account endpoint does not imply signed out or interrupt local editing", async ({ page }) => {
  let lookups = 0
  await page.route("**/api/account", route => {
    lookups += 1
    return route.fulfill({ status: 404 })
  })
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# Local document\n")
  await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Saved on this device")
  await page.getByRole("button", { name: "More actions" }).click()
  await expect(page.getByRole("button", { name: "Login with Google" })).toHaveCount(0)
  await page.getByRole("button", { name: "Check account connection" }).click()
  await expect.poll(() => lookups).toBe(2)
  await expect(text).toHaveValue("# Local document\n")
  await expect(page.getByRole("button", { name: "Check account connection" })).toHaveCount(1)
})

test("failed document discovery can be retried without reloading or signing out", async ({ page }) => {
  let available = false
  let discoveries = 0
  await page.route("**/api/account", route => route.fulfill({
    contentType: "application/json",
    body: JSON.stringify({ id: "account-a", name: "Account A" }),
  }))
  await page.route("**/api/documents", route => {
    discoveries += 1
    return route.fulfill(available ? {
      contentType: "application/json",
      body: JSON.stringify({
        documents: [{
          id: fixtureDocumentId("recovered"), revision: 1,
          deleted: false, preview: "Recovered remote", changedAt: 1, path: null,
        }],
        next: null,
      }),
    } : { status: 503 })
  })
  await openApp(page)
  await expect.poll(() => discoveries).toBe(1)
  await page.getByRole("button", { name: "More actions" }).click()
  const retry = page.locator(".loomark-menu").getByRole("button", { name: "Retry document connection" })
  await expect(retry).toBeVisible()
  available = true
  await retry.click()
  await expect.poll(() => discoveries).toBe(2)
  await openDocuments(page)
  await expect(page.getByRole("complementary", { name: "Documents" })
    .getByRole("button", { name: "Recovered remote", exact: true })).toBeVisible()
})

async function remoteCard(page: Page) {
  const id = fixtureDocumentId("pending")
  await page.route("**/api/account", route => route.fulfill({ json: { id: "account-a", name: "Account A" } }))
  await page.route("**/api/documents", route => route.fulfill({ json: {
    documents: [{ id, revision: 1, deleted: false, preview: "Remote A", changedAt: 1, path: null }], next: null,
  } }))
  await page.route(`**/api/documents/${id}`, route => route.fulfill({ json: {
    id, revision: 1, deleted: false, text: "Remote A", changedAt: 1, path: null,
  } }))
  return { id, card: page.getByRole("link", { name: "Remote A" }) }
}

async function holdRequest(page: Page, pattern: string) {
  let release!: () => void
  const gate = new Promise<void>(resolve => { release = resolve })
  await page.route(pattern, async route => {
    await gate
    await route.fallback()
  })
  return { requested: page.waitForRequest(pattern), release }
}

test("reload opens the saved Replica before discovery and preserves Back to Notes", async ({ page }) => {
  const { id, card } = await remoteCard(page)
  await page.goto("/")
  const notes = page.url()
  await card.click()
  const text = page.getByRole("textbox", { name: "Text", exact: true })
  await expect(text).toHaveValue("Remote A")
  await expect.poll(async () => syncedText(await readStoredDocumentRaw(page, id))).toBe("Remote A")
  const remote = page.url()
  const length = await page.evaluate(() => history.length)
  const discovery = await holdRequest(page, "**/api/documents")
  try {
    await page.reload()
    await discovery.requested
    await expect(text).toHaveValue("Remote A")
    await expect(page.locator("#loomark-index")).toBeHidden()
    await expect(page).toHaveURL(remote)
  } finally {
    discovery.release()
  }
  await page.getByRole("button", { name: "Back to Notes" }).click()
  await expect(page).toHaveURL(notes)
  await expect(card).toBeVisible()
  expect(await page.evaluate(() => history.length)).toBe(length)
  await page.goForward()
  await expect(page).toHaveURL(remote)
  await expect(text).toHaveValue("Remote A")
})

test("a cold remote link survives delayed account lookup and opens after discovery", async ({ page }) => {
  const { id } = await remoteCard(page)
  const account = await holdRequest(page, "**/api/account")
  const remote = `/#/d/${id}`
  try {
    await page.goto(remote)
    await account.requested
    await expect.poll(() => readStoredDocument(page)).toMatchObject({ text: expect.stringMatching(WELCOME_PATTERN) })
    await expect(page).toHaveURL(remote)
  } finally {
    account.release()
  }
  await expect(page.getByRole("textbox", { name: "Text", exact: true })).toHaveValue("Remote A")
  await expect(page.locator("#loomark-index")).toBeHidden()
  await expect(page).toHaveURL(remote)
})

for (const sameAccount of [true, false]) {
  test(`remote link during account recheck: ${sameAccount ? "goes on" : "different account"}`, async ({ page }) => {
    const { id } = await remoteCard(page)
    const remote = `/#/d/${id}`
    const read = await holdRequest(page, `**/api/documents/${id}`)
    const text = page.getByRole("textbox", { name: "Text", exact: true })
    const answered = page.waitForResponse(`**/api/documents/${id}`)
    let reads = 0
    page.on("request", request => {
      if (request.url().endsWith(`/api/documents/${id}`)) reads++
    })
    try {
      await page.goto(remote)
      await read.requested
      if (!sameAccount) {
        await page.route("**/api/account", route => route.fulfill({ json: { id: "account-b", name: "Account B" } }))
        await page.route("**/api/documents", route => route.fulfill({ json: { documents: [], next: null } }))
      }
      const listed = page.waitForResponse("**/api/documents")
      await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")))
      await listed
      await expect(page).toHaveURL(sameAccount ? remote : "/#/")
      await expect(page.locator("#loomark-index")).toBeVisible()
    } finally {
      read.release()
    }
    await (await answered).finished()
    if (sameAccount) {
      await expect(text).toHaveValue("Remote A")
      await expect(text).toBeFocused()
      await expect(page).toHaveURL(remote)
    } else {
      await expect(page).toHaveURL("/#/")
      await expect(page.locator("#loomark-index")).toBeVisible()
    }
    expect(reads).toBe(1)
  })
}

test("the editor leaves a document of the account before when somebody else signs in", async ({ page }) => {
  const { id } = await remoteCard(page)
  const text = page.getByRole("textbox", { name: "Text", exact: true })
  await page.goto(`/#/d/${id}`)
  await expect(text).toHaveValue("Remote A")
  await page.route("**/api/account", route => route.fulfill({ json: { id: "account-b", name: "Account B" } }))
  await page.route("**/api/documents", route => route.fulfill({ json: { documents: [], next: null } }))
  await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")))
  await expect(text).toHaveValue(WELCOME_PATTERN)
  await expect(page).not.toHaveURL(new RegExp(`${id}$`))
  await expect(page.getByRole("button", { name: "Remote A" })).toHaveCount(0)
})

test("a tombstone returned by a remote link replaces the URL with Notes", async ({ page }) => {
  const { id, card } = await remoteCard(page)
  await page.route(`**/api/documents/${id}`, route => route.fulfill({ json: {
    id, revision: 2, deleted: true, text: null,
  } }))
  await page.goto(`/#/d/${id}`)
  await expect(page).toHaveURL("/#/")
  await expect(page.locator("#loomark-index")).toBeVisible()
  await expect(card).toHaveCount(0)
})

async function unavailableCard(page: Page) {
  const { id, card } = await remoteCard(page)
  const requests: string[] = []
  await page.route("**/api/documents/*", route => {
    requests.push(new URL(route.request().url()).pathname)
    return route.fulfill({ status: 503 })
  })
  return { id, requests, card }
}

for (const choice of ["card", "sidebar", "new", "import"] as const) {
  test(`one history entry after a failed open followed by ${choice}`, async ({ page }) => {
    const { id, requests, card } = await unavailableCard(page)
    const { b } = await openIndexWithAB(page)
    const index = page.locator("#loomark-index")
    const length = await page.evaluate(() => history.length)
    await card.click()
    await expect(card).toHaveAccessibleDescription("Retry opening")
    if (choice === "sidebar" || choice === "import") {
      await page.getByRole("button", { name: "Toggle documents" }).click()
      if (choice === "import") {
        await page.getByLabel("Import Markdown").setInputFiles("tests/fixtures/import-bom-crlf.bin")
      } else {
        await page.getByRole("button", { name: "B", exact: true }).click()
      }
    } else if (choice === "new") {
      await page.keyboard.press("n")
    } else {
      await index.locator(`a.card[id$="${b}"]`).click()
    }
    const text = page.getByRole("textbox", { name: "Text", exact: true })
    const expected = choice === "import" ? "Imported\ntext\n" : "# B\n"
    await expect(text).toHaveValue(choice === "new" ? "" : expected)
    if (choice === "new") await text.fill("New note")
    expect(await page.evaluate(() => history.length)).toBe(length + 1)
    await page.getByRole("button", { name: "Back to Notes" }).click()
    await expect(index).toBeVisible()
    await page.goForward()
    await expect(text).toHaveValue(choice === "new" ? "New note" : expected)
    expect(requests).toEqual([`/api/documents/${id}`])
  })
}

test("Back from a failed open keeps Forward even if a sidebar import finishes", async ({ page }) => {
  const { card, requests } = await unavailableCard(page)
  await openIndexWithAB(page)
  const home = page.url()
  await card.click()
  await expect(card).toHaveAccessibleDescription("Retry opening")
  const remote = page.url()
  await page.getByRole("button", { name: "Toggle documents" }).click()
  const release = await holdImport(page)
  await page.goBack()
  await expect(page).toHaveURL(home)
  await release()
  await expect.poll(() => readStoredDocuments(page).then(ds => ds.map(d => d.text))).toContain("Imported\ntext\n")
  await expect(page.locator("#loomark-index")).toBeVisible()
  await expect(page).toHaveURL(home)
  await page.goForward()
  await expect(page).toHaveURL(remote)
  await expect.poll(() => requests.length).toBe(2)
})

test("deleting the mounted document after a failed open keeps the index visible", async ({ page }) => {
  const { card } = await unavailableCard(page)
  await page.goto("/")
  await card.click()
  await expect(card).toHaveAccessibleDescription("Retry opening")
  const welcome = page.getByRole("link", { name: /Welcome to Loomark/ })
  await welcome.hover()
  await welcome.locator("..").locator(".card-delete").click()
  await page.getByRole("alertdialog").getByRole("button", { name: /Delete/ }).click()
  await expect(page.locator("#loomark-index .card").filter({ hasText: "Welcome to Loomark" })).toHaveCount(0)
  await expect(card).toBeVisible()
})

test("a missing document URL cancels an in-flight sidebar selection", async ({ page }) => {
  const { id, card } = await unavailableCard(page)
  let release!: () => void
  const gate = new Promise<void>(resolve => { release = resolve })
  await page.route(`**/api/documents/${id}`, async route => {
    await gate
    await route.fulfill({ json: { id, revision: 1, deleted: false, text: "Remote A", changedAt: 1, path: null } })
  })
  await page.goto("/")
  await page.getByRole("button", { name: "Toggle documents" }).click()
  try {
    await page.getByRole("button", { name: "Remote A", exact: true }).click()
    await expect(page.getByText("Loading document", { exact: true })).toBeVisible()
    await expect(page).toHaveURL(new RegExp(`${id}$`))
    await page.evaluate(() => { location.hash = "#/d/00000000-0000-4000-8000-000000000000" })
    await expect(page).toHaveURL(/#\/$/)
    await expect(page.getByText("Loading document", { exact: true })).toHaveCount(0)
    await expect(card).toBeVisible()
  } finally {
    release()
  }
  await expect(page.locator("#loomark-index")).toBeVisible()
})

test("the document list shows that a document chosen beside the text is loading", async ({ page }) => {
  const { id } = await unavailableCard(page)
  let release!: () => void
  const gate = new Promise<void>(resolve => { release = resolve })
  let reads = 0
  await page.route(`**/api/documents/${id}`, async route => {
    if (++reads === 1) return route.fulfill({ status: 503 })
    await gate
    await route.fulfill({ json: { id, revision: 1, deleted: false, text: "Remote A", changedAt: 1, path: null } })
  })
  await page.goto("/")
  await page.getByRole("link", { name: /Welcome to Loomark/ }).click()
  const url = page.url()
  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  const row = documents.getByRole("button", { name: "Remote A", exact: true })
  const loading = documents.getByRole("status", { name: "Loading document" })
  // It stops when the document cannot be read.
  await row.click()
  await expect.poll(() => reads).toBe(1)
  await expect(loading).toHaveCount(0)
  try {
    await row.click()
    await expect(loading).toBeVisible()
    const mark = await loading.boundingBox()
    expect(Math.min(mark?.width ?? 0, mark?.height ?? 0)).toBeGreaterThan(8)
    expect(page.url()).toBe(url)
  } finally {
    release()
  }
  await expect(page.getByRole("textbox", { name: "Text", exact: true })).toHaveValue("Remote A")
  await expect(loading).toHaveCount(0)
})

test("Back during a delete confirmation takes effect when it is answered", async ({ page }) => {
  await openIndexWithAB(page)
  const index = page.locator("#loomark-index")
  await index.getByRole("link", { name: "A", exact: true }).click()
  await expect(index).toBeHidden()
  await openDeleteConfirmation(page, "B")
  await page.goBack()
  const dialog = page.getByRole("alertdialog")
  await expect(dialog).toBeVisible()
  await expect(index).toBeHidden()
  await dialog.getByRole("button", { name: "Cancel", exact: true }).click()
  await expect(index).toBeVisible()
  await expect(page).toHaveURL(/#\/$/)
})

test("deleting from the list beside the index moves the focus to the next card", async ({ page }) => {
  await openIndexWithAB(page)
  const index = page.locator("#loomark-index")
  await openDeleteConfirmation(page, "B")
  await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
  await expect(index.getByRole("link", { name: "B", exact: true })).toHaveCount(0)
  await expect(index.locator("[aria-live=polite]")).toContainText("Document deleted")
  await expect(index.locator("a.card:focus")).toHaveCount(1)
})

test("a failed download retries from the same card and opens only the newer text", async ({ page }) => {
  const account = "account-a"
  const id = fixtureDocumentId("refresh")
  let discoveries = 0
  let reads = 0
  let publish!: () => void
  const update = new Promise<void>(resolve => { publish = resolve })
  let release!: () => void
  const retry = new Promise<void>(resolve => { release = resolve })
  let answerFirst!: () => void
  const first = new Promise<void>(resolve => { answerFirst = resolve })
  await page.route("**/api/account", route => route.fulfill({ json: { id: account, name: "Account A" } }))
  await page.route("**/api/documents", async route => {
    const revision = ++discoveries
    if (revision === 2) await update
    await route.fulfill({ json: {
      documents: [{ id, revision, deleted: false, preview: `Journal ${revision}`, changedAt: revision, path: null }],
      next: null,
    } })
  })
  await page.route(`**/api/documents/${id}`, async route => {
    const read = ++reads
    if (read === 2) return route.fulfill({ status: 503 })
    await (read === 1 ? first : retry)
    const revision = read === 1 ? 1 : 2
    return route.fulfill({ json: { id, revision, deleted: false, text: `Journal ${revision}`, changedAt: revision, path: null } })
  })
  await page.goto("/")
  const card = page.getByRole("link", { name: /^Journal/ })
  await expect(card).toBeVisible()
  // Restore the same account: the old catalog remains usable during discovery.
  await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")))
  await expect.poll(() => discoveries).toBe(2)
  await card.click()
  await expect.poll(() => reads).toBe(1)
  // The list shows a newer text while the older one is being read.
  publish()
  await expect(card).toHaveText("Journal 2")
  await expect(card).toHaveAccessibleDescription("Retry opening")
  const late = page.waitForResponse(`**/api/documents/${id}`)
  answerFirst()
  await (await late).finished()
  await expect(card).toHaveAccessibleDescription("Retry opening")
  await expect(page.getByText("Retry opening", { exact: true })).toBeVisible()
  const length = await page.evaluate(() => history.length)
  try {
    await card.press("Enter")
    await expect.poll(() => reads).toBe(3)
    await card.click()
    await expect(page.getByText("Loading document", { exact: true })).toBeVisible()
    const search = page.locator("#document-index-search")
    await search.fill("no matching journal")
    await expect(card).toBeHidden()
    await search.clear()
    await expect(card.locator("..").getByRole("status")).toHaveText("Loading document")
    expect(await page.evaluate(() => history.length)).toBe(length)
  } finally {
    release()
  }
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue("Journal 2")
  expect(reads).toBe(3)
  await page.goBack()
  await expect(card).toBeVisible()
  await expect(card).toHaveAccessibleDescription("")
})

test("Google sign-in waits for committed local text before preparing the redirect", async ({ page }) => {
  await page.route("**/api/account", route => route.fulfill({ status: 401 }))
  const provider = "https://accounts.google.com/o/oauth2/v2/auth?state=departure-test"
  await page.route("https://accounts.google.com/**", route => route.fulfill({
    contentType: "text/html",
    body: "<title>Authorization destination</title>",
  }))
  let preparedText: string | undefined
  await page.route("**/api/auth/sign-in/social", async route => {
    preparedText = (await readStoredDocument(page))?.text
    await route.fulfill({
      contentType: "application/json",
      body: JSON.stringify({ url: provider }),
    })
  })
  await openApp(page)
  await waitForRepositoryOpen(page)
  const document = await readStoredDocument(page)
  if (!document) throw new Error("baseline Source missing")
  await page.evaluate(installDelayedDocumentCommit, document.document_id)
  await page.getByRole("textbox", { name: "Text" }).fill("# Depart with this text\n")
  await page.getByRole("button", { name: "More actions" }).click()
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect(page.getByRole("textbox", { name: "Text" })).toBeDisabled()
  await expect(page).toHaveURL(provider)
  expect(preparedText).toBe("# Depart with this text\n")
})

// Exercise Chromium's real BFCache rather than a reload or synthetic pageshow.
const historyTest = test.extend({
  channel: "chromium",
  launchOptions: { ignoreDefaultArgs: ["--disable-back-forward-cache"] },
})
// Chromium only: launches Chromium with its back-forward cache enabled.
historyTest.describe("back-forward cache", () => {
  historyTest.skip(({ browserName }) => browserName !== "chromium")

  historyTest("ordinary Back and Forward preserve locally saved writing across repeated visits", async ({ page }) => {
    const away = "https://loomark-history.test/away"
    await page.route("https://loomark-history.test/**", route => route.fulfill({
      contentType: "text/html", body: "<title>Local history fixture</title><p>Another page</p>",
    }))
    await openApp(page)
    const editor = page.getByRole("textbox", { name: "Text" })
    const source = "# Return here\nKeep this writing."
    await editor.fill(source)
    await expect.poll(async () => (await readStoredDocument(page))?.text).toBe(source)
    await page.goto(away)
    for (let visit = 0; visit < 2; visit++) {
      await page.goBack({ waitUntil: "commit" })
      await expect(editor).toHaveValue(source)
      await expect(editor).toBeEditable()
      await expect(page.locator(".loomark-save-status")).toHaveAccessibleName("Saved on this device")
      await page.goForward({ waitUntil: "commit" })
      await expect(page).toHaveURL(away)
    }
    await page.goBack({ waitUntil: "commit" })
    await expect(editor).toHaveValue(source)
    await editor.press("Control+End")
    await editor.pressSequentially(" Continued.")
    await expect.poll(async () => (await readStoredDocument(page))?.text).toBe(source + " Continued.")
  })

  historyTest("Back from Google restores editing and refreshes the account from BFCache", async ({ page }) => {
    // The test server uses no-store; make this document eligible for BFCache.
    await page.route("/", async route => {
      const response = await route.fetch()
      await route.fulfill({
        response,
        headers: { ...response.headers(), "cache-control": "no-cache" },
      })
    })
    await page.addInitScript(() => {
      window.addEventListener("pageshow", event => {
        ;(globalThis as typeof globalThis & { __restoredFromBFCache?: boolean })
          .__restoredFromBFCache = event.persisted
      })
    })
    let signedIn = false
    await page.route("**/api/account", route => route.fulfill({
      status: signedIn ? 200 : 401,
      contentType: "application/json",
      body: signedIn ? JSON.stringify({ id: "account-a", name: "Account A" }) : "",
    }))
    const provider = "https://accounts.google.com/o/oauth2/v2/auth?state=history-test"
    await page.route("https://accounts.google.com/**", route => route.fulfill({
      contentType: "text/html",
      body: "<title>Authorization destination</title>",
    }))
    await page.route("**/api/auth/sign-in/social", route => route.fulfill({
      contentType: "application/json",
      body: JSON.stringify({ url: provider }),
    }))
    await openApp(page)
    await waitForRepositoryOpen(page)
    const document = await readStoredDocument(page)
    if (!document) throw new Error("baseline Source missing")
    const text = page.getByRole("textbox", { name: "Text" })
    const source = "# Keep this when returning from Google\n"
    await text.fill(source)
    await page.getByRole("button", { name: "More actions" }).click()
    await page.getByRole("button", { name: "Login with Google" }).click()
    await expect(page).toHaveURL(provider)
    signedIn = true
    await page.goBack({ waitUntil: "commit" })

    await expect.poll(() => page.evaluate(() => (
      globalThis as typeof globalThis & { __restoredFromBFCache?: boolean }
    ).__restoredFromBFCache)).toBe(true)
    await expect(text).toBeEnabled()
    await expect(text).toHaveValue(source)
    await expect(page.getByRole("button", { name: "Sign out", exact: true })).toBeEnabled()
    await expectStoredDocument(page, { document_id: document.document_id, text: source })

    const edited = `${source}Edited after Back\n`
    await text.fill(edited)
    await expectStoredDocument(page, { document_id: document.document_id, text: edited })
  })
})

test("failed departure save unlocks editing and retries persistence before OAuth", async ({ page }) => {
  await page.route("**/api/account", route => route.fulfill({ status: 401 }))
  let loginRequests = 0
  await page.route("**/api/auth/sign-in/social", async route => {
    loginRequests += 1
    await route.fulfill({ status: 503 })
  })
  await openApp(page)
  await waitForRepositoryOpen(page)
  const document = await readStoredDocument(page)
  if (!document) throw new Error("baseline Source missing")
  await page.evaluate(installDocumentPutFailure, document.document_id)
  const editor = page.getByRole("textbox", { name: "Text" })
  await editor.fill("# Keep this despite failure\n")
  await page.getByRole("button", { name: "More actions" }).click()
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect(page.getByRole("button", { name: "Retry sign-in" })).toBeVisible()
  await expect(editor).toBeEnabled()
  expect(loginRequests).toBe(0)
  await page.evaluate(() => {
    const state = globalThis as typeof globalThis & {
      __loomarkDocumentPutOriginal?: typeof IDBObjectStore.prototype.put
    }
    if (!state.__loomarkDocumentPutOriginal) throw new Error("failure hook missing")
    IDBObjectStore.prototype.put = state.__loomarkDocumentPutOriginal
  })
  await page.getByRole("button", { name: "Retry sign-in" }).click()
  await expectStoredDocument(page, {
    document_id: document.document_id,
    text: "# Keep this despite failure\n",
  })
  await expect.poll(() => loginRequests).toBe(1)
  await expect(editor).toBeEnabled()
})

test("returning a failed Replica edit to saved text cannot replay obsolete text at sign-in", async ({ page }) => {
  const accountId = "account-a"
  const document = { document_id: fixtureDocumentId("departure-aba"), text: "A" }
  const key = document.document_id
  await page.route("**/api/account", route => route.fulfill({
    contentType: "application/json",
    body: JSON.stringify({ id: accountId, name: "Account A" }),
  }))
  await page.route("**/api/documents**", route => route.fulfill({ status: 503 }))
  await page.route("**/api/auth/sign-out", route => route.fulfill({
    contentType: "application/json",
    body: JSON.stringify({ success: true }),
  }))
  let textAtPreparation: string | null = null
  await page.route("**/api/auth/sign-in/social", async route => {
    textAtPreparation = syncedText(await readStoredDocumentRaw(page, key))
    await route.fulfill({ status: 503 })
  })
  await openApp(page)
  await replaceStoreRecords(page, [
    { key, value: encodeStoredDocument(document, { account: accountId }) },
  ])
  await page.reload()
  await openDocuments(page)
  await page.getByRole("complementary", { name: "Documents" })
    .getByRole("button", { name: "A", exact: true }).click()
  const editor = page.getByRole("textbox", { name: "Text" })
  await expect(editor).toHaveValue("A")
  await expect(page.getByRole("button", { name: "Retry sync", exact: true }).first()).toBeVisible()
  await page.evaluate(installDocumentPutFailure, key)
  await editor.press("ControlOrMeta+A")
  await editor.pressSequentially("B")
  await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Not saved")
  await editor.press("ControlOrMeta+A")
  await editor.pressSequentially("A")
  await page.evaluate(removeDocumentPutFailure)
  await page.getByRole("button", { name: "More actions" }).click()
  await page.getByRole("button", { name: "Sign out", exact: true }).click()
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect(page.getByRole("button", { name: "Retry sign-in" })).toBeVisible()
  expect(textAtPreparation).toBe("A")
  expect(syncedText(await readStoredDocumentRaw(page, key))).toBe("A")
  await expect(editor).toHaveValue("A")
  await expect(editor).toBeEnabled()
})

test("a new sign-in joins the physical OAuth request after a racing edit", async ({ page, context }) => {
  await page.route("**/api/account", route => route.fulfill({ status: 401 }))
  await page.route("https://accounts.google.com/**", route => route.fulfill({
    contentType: "text/html",
    body: "<title>Authorization destination</title>",
  }))
  let releaseFirst!: () => void
  const firstResponse = new Promise<void>(resolve => { releaseFirst = resolve })
  let loginRequests = 0
  await page.route("**/api/auth/sign-in/social", async route => {
    const attempt = ++loginRequests
    if (attempt === 1) await firstResponse
    await route.fulfill({
      contentType: "application/json",
      headers: { "Set-Cookie": `loomark-test-state=attempt-${attempt}; Path=/; SameSite=Lax` },
      body: JSON.stringify({
        url: `https://accounts.google.com/o/oauth2/v2/auth?state=attempt-${attempt}`,
      }),
    })
  })
  await openApp(page)
  await waitForRepositoryOpen(page)
  const editor = page.getByRole("textbox", { name: "Text" })
  await page.getByRole("button", { name: "More actions" }).click()
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect.poll(() => loginRequests).toBe(1)
  // Deliver an input accepted before the departure lock, but queued behind it.
  await editor.evaluate(element => {
    const area = element as HTMLTextAreaElement
    const value = "# Newest text\n"
    area.setSelectionRange(0, area.value.length)
    area.dispatchEvent(new InputEvent("beforeinput", {
      bubbles: true, cancelable: true, composed: true, inputType: "insertText", data: value,
    }))
    area.value = value
    area.setSelectionRange(value.length, value.length)
    area.dispatchEvent(new InputEvent("input", {
      bubbles: true, composed: true, inputType: "insertText", data: value,
    }))
  })
  await expect(editor).toBeEnabled()
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect(editor).toBeDisabled()
  expect((await readStoredDocument(page))?.text).toBe("# Newest text\n")
  expect(loginRequests).toBe(1)
  releaseFirst()
  await expect(page).toHaveURL("https://accounts.google.com/o/oauth2/v2/auth?state=attempt-1")
  const cookies = await context.cookies()
  expect(cookies.find(cookie => cookie.name === "loomark-test-state")?.value).toBe("attempt-1")
})

test("account refresh holds an OAuth result until signed-out status is confirmed", async ({ page }) => {
  let releaseLookup!: () => void
  const lookupResponse = new Promise<void>(resolve => { releaseLookup = resolve })
  let accountRequests = 0
  await page.route("**/api/account", async route => {
    if (++accountRequests > 1) await lookupResponse
    await route.fulfill({ status: 401 })
  })
  let releasePrepare!: () => void
  const prepareResponse = new Promise<void>(resolve => { releasePrepare = resolve })
  const provider = "https://accounts.google.com/o/oauth2/v2/auth?state=refresh"
  await page.route("**/api/auth/sign-in/social", async route => {
    await prepareResponse
    await route.fulfill({
      contentType: "application/json",
      body: JSON.stringify({ url: provider }),
    })
  })
  await page.route("https://accounts.google.com/**", route => route.fulfill({
    contentType: "text/html",
    body: "<title>Authorization destination</title>",
  }))
  await openApp(page)
  await page.getByRole("button", { name: "More actions" }).click()
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect(page.getByRole("textbox", { name: "Text" })).toBeDisabled()
  await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")))
  await expect.poll(() => accountRequests).toBe(2)
  const prepared = page.waitForResponse("**/api/auth/sign-in/social")
  releasePrepare()
  await (await prepared).finished()
  await expect(page.getByRole("textbox", { name: "Text" })).toBeDisabled()
  releaseLookup()
  await expect(page).toHaveURL(provider)
})

test("an old successful OAuth response cannot bypass a newer pending save", async ({ page, context }) => {
  await page.route("**/api/account", route => route.fulfill({ status: 401 }))
  await page.route("https://accounts.google.com/**", route => route.fulfill({
    contentType: "text/html",
    body: "<title>Authorization destination</title>",
  }))
  let releaseFirst!: () => void
  const firstResponse = new Promise<void>(resolve => { releaseFirst = resolve })
  let loginRequests = 0
  let textAtPreparation: string | undefined
  await page.route("**/api/auth/sign-in/social", async route => {
    const attempt = ++loginRequests
    if (attempt === 1) await firstResponse
    else textAtPreparation = (await readStoredDocument(page))?.text
    await route.fulfill({
      contentType: "application/json",
      headers: { "Set-Cookie": `loomark-test-state=attempt-${attempt}; Path=/; SameSite=Lax` },
      body: JSON.stringify({
        url: `https://accounts.google.com/o/oauth2/v2/auth?state=attempt-${attempt}`,
      }),
    })
  })
  await openApp(page)
  await waitForRepositoryOpen(page)
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")
  await page.evaluate(installDelayedDocumentCommit, baseline.document_id)
  await page.evaluate(() => {
    const state = globalThis as typeof globalThis & { __loomarkDelayedCommitHeld?: boolean }
    state.__loomarkDelayedCommitHeld = true
  })
  const editor = page.getByRole("textbox", { name: "Text" })
  await page.getByRole("button", { name: "More actions" }).click()
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect.poll(() => loginRequests).toBe(1)
  // Deliver an edit accepted before the departure lock, but queued behind it.
  await editor.evaluate(element => {
    const area = element as HTMLTextAreaElement
    const value = "# Saved before the second request\n"
    area.setSelectionRange(0, area.value.length)
    area.dispatchEvent(new InputEvent("beforeinput", {
      bubbles: true, cancelable: true, composed: true, inputType: "insertText", data: value,
    }))
    area.value = value
    area.setSelectionRange(value.length, value.length)
    area.dispatchEvent(new InputEvent("input", {
      bubbles: true, composed: true, inputType: "insertText", data: value,
    }))
  })
  await expect(editor).toBeEnabled()
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect.poll(() => page.evaluate(() =>
    (globalThis as typeof globalThis & { __loomarkDelayedCommitActive?: boolean })
      .__loomarkDelayedCommitActive,
  )).toBe(true)
  const firstCompleted = page.waitForResponse("**/api/auth/sign-in/social")
  releaseFirst()
  await (await firstCompleted).finished()
  await page.evaluate(() => new Promise<void>(resolve =>
    requestAnimationFrame(() => requestAnimationFrame(() => resolve())),
  ))
  await expect(editor).toBeDisabled()
  expect(loginRequests).toBe(1)
  expect(new URL(page.url()).hostname).not.toBe("accounts.google.com")
  await page.evaluate(() => {
    const state = globalThis as typeof globalThis & { __loomarkDelayedCommitHeld?: boolean }
    state.__loomarkDelayedCommitHeld = false
  })
  await expect(page).toHaveURL("https://accounts.google.com/o/oauth2/v2/auth?state=attempt-2")
  expect(loginRequests).toBe(2)
  expect(textAtPreparation).toBe("# Saved before the second request\n")
  const cookies = await context.cookies()
  expect(cookies.find(cookie => cookie.name === "loomark-test-state")?.value).toBe("attempt-2")
})

test("canceling sign-in resumes editing while its physical request stays owned", async ({ page, context }) => {
  await page.route("**/api/account", route => route.fulfill({ status: 401 }))
  await page.route("https://accounts.google.com/**", route => route.fulfill({
    contentType: "text/html",
    body: "<title>Authorization destination</title>",
  }))
  let releaseFirst!: () => void
  const firstResponse = new Promise<void>(resolve => { releaseFirst = resolve })
  let loginRequests = 0
  await page.route("**/api/auth/sign-in/social", async route => {
    const attempt = ++loginRequests
    if (attempt === 1) await firstResponse
    await route.fulfill({
      contentType: "application/json",
      headers: { "Set-Cookie": `loomark-test-state=attempt-${attempt}; Path=/; SameSite=Lax` },
      body: JSON.stringify({
        url: `https://accounts.google.com/o/oauth2/v2/auth?state=attempt-${attempt}`,
      }),
    })
  })
  await openApp(page)
  await waitForRepositoryOpen(page)
  const editor = page.getByRole("textbox", { name: "Text" })
  const original = await editor.elementHandle()
  const baseline = await editor.inputValue()
  await editor.evaluate(element => (element as HTMLTextAreaElement).setSelectionRange(1, 3))
  await page.getByRole("button", { name: "More actions" }).click()
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect.poll(() => loginRequests).toBe(1)
  await expect(editor).toBeDisabled()
  await page.getByRole("button", { name: "Cancel sign-in" }).press("Enter")
  await expect(editor).toBeEnabled()
  await expect(editor).toHaveValue(baseline)
  await expect(editor).toBeFocused()
  expect(await editor.evaluate(element => {
    const area = element as HTMLTextAreaElement
    return [area.selectionStart, area.selectionEnd]
  })).toEqual([1, 3])
  expect(await original?.evaluate(element => element === document.querySelector("textarea"))).toBe(true)
  await editor.press("ControlOrMeta+A")
  await editor.pressSequentially("# Kept after cancellation")
  await expect.poll(async () => (await readStoredDocument(page))?.text).toBe("# Kept after cancellation")
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect(editor).toBeDisabled()
  expect(loginRequests).toBe(1)
  await page.getByRole("button", { name: "Cancel sign-in" }).click()
  const completed = page.waitForResponse("**/api/auth/sign-in/social")
  releaseFirst()
  await (await completed).finished()
  await page.evaluate(() => new Promise<void>(resolve =>
    requestAnimationFrame(() => requestAnimationFrame(() => resolve())),
  ))
  await expect(editor).toBeEnabled()
  await expect(editor).toHaveValue("# Kept after cancellation")
  expect(new URL(page.url()).hostname).not.toBe("accounts.google.com")
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect(page).toHaveURL("https://accounts.google.com/o/oauth2/v2/auth?state=attempt-2")
  expect(loginRequests).toBe(2)
  const cookies = await context.cookies()
  expect(cookies.find(cookie => cookie.name === "loomark-test-state")?.value).toBe("attempt-2")
})

test("canceling sign-in during saving does not cancel persistence or start OAuth", async ({ page }) => {
  await page.route("**/api/account", route => route.fulfill({ status: 401 }))
  let loginRequests = 0
  await page.route("**/api/auth/sign-in/social", async route => {
    loginRequests++
    await route.fulfill({ status: 503 })
  })
  await openApp(page)
  await waitForRepositoryOpen(page)
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")
  await page.evaluate(installDelayedDocumentCommit, baseline.document_id)
  await page.evaluate(() => {
    const state = globalThis as typeof globalThis & { __loomarkDelayedCommitHeld?: boolean }
    state.__loomarkDelayedCommitHeld = true
  })
  const editor = page.getByRole("textbox", { name: "Text" })
  await editor.press("ControlOrMeta+A")
  await editor.pressSequentially("Still saving")
  await page.getByRole("button", { name: "More actions" }).click()
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect(editor).toBeDisabled()
  await page.getByRole("button", { name: "Cancel sign-in" }).click()
  await expect(editor).toBeEnabled()
  await editor.press("End")
  await editor.pressSequentially(" and still editing")
  await page.evaluate(() => {
    const state = globalThis as typeof globalThis & { __loomarkDelayedCommitHeld?: boolean }
    state.__loomarkDelayedCommitHeld = false
  })
  await expect.poll(async () => (await readStoredDocument(page))?.text).toBe("Still saving and still editing")
  await expect(editor).toHaveValue("Still saving and still editing")
  expect(loginRequests).toBe(0)
})

test("canceling a prepared sign-in during account lookup restores editor focus", async ({ page }) => {
  let releaseLookup!: () => void
  const lookupResponse = new Promise<void>(resolve => { releaseLookup = resolve })
  let accountRequests = 0
  await page.route("**/api/account", async route => {
    if (++accountRequests > 1) await lookupResponse
    await route.fulfill({ status: 401 })
  })
  let releasePrepare!: () => void
  const prepareResponse = new Promise<void>(resolve => { releasePrepare = resolve })
  await page.route("**/api/auth/sign-in/social", async route => {
    await prepareResponse
    await route.fulfill({
      contentType: "application/json",
      body: JSON.stringify({ url: "https://accounts.google.com/o/oauth2/v2/auth?state=canceled" }),
    })
  })
  let redirects = 0
  await page.route("https://accounts.google.com/**", async route => {
    redirects++
    await route.fulfill({ contentType: "text/html", body: "<title>Unexpected redirect</title>" })
  })
  await openApp(page)
  await page.getByRole("button", { name: "More actions" }).click()
  await page.getByRole("button", { name: "Login with Google" }).click()
  await expect(page.getByRole("button", { name: "Cancel sign-in" })).toBeVisible()
  await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")))
  await expect.poll(() => accountRequests).toBe(2)
  const prepared = page.waitForResponse("**/api/auth/sign-in/social")
  releasePrepare()
  await (await prepared).finished()
  await page.evaluate(() => new Promise<void>(resolve =>
    requestAnimationFrame(() => requestAnimationFrame(() => resolve())),
  ))
  await page.getByRole("button", { name: "Cancel sign-in" }).press("Enter")
  const editor = page.getByRole("textbox", { name: "Text" })
  await expect(editor).toBeEnabled()
  await expect(editor).toBeFocused()
  releaseLookup()
  await expect(page.getByRole("button", { name: "Login with Google" })).toBeVisible()
  await editor.press("ControlOrMeta+A")
  await editor.pressSequentially("Keep editing after account lookup")
  await expect.poll(async () => (await readStoredDocument(page))?.text).toBe("Keep editing after account lookup")
  expect(redirects).toBe(0)
})

test("documents that an earlier release stored are taken over with their edits", async ({ page }) => {
  const accountId = "account-a"
  const local = fixtureDocumentId("old-local"), synced = fixtureDocumentId("old-synced")
  const operationId = "20000000-0000-4000-8000-000000000001"
  const sent: unknown[] = []
  await page.route("**/api/account", route => route.fulfill({
    contentType: "application/json",
    body: JSON.stringify({ id: accountId, name: "Account A" }),
  }))
  await page.route("**/api/documents**", route => {
    if (route.request().method() === "PUT") sent.push(route.request().postDataJSON())
    return route.fulfill({ status: 503 })
  })
  await page.goto("/about/index.html")
  await page.evaluate(records => new Promise<void>((resolve, reject) => {
    const opening = indexedDB.open("loomark", 3)
    opening.onupgradeneeded = () => opening.result.createObjectStore("documents")
    opening.onerror = () => reject(opening.error)
    opening.onsuccess = () => {
      const database = opening.result
      const writing = database.transaction("documents", "readwrite")
      for (const [key, value] of records) writing.objectStore("documents").put(value, key)
      writing.oncomplete = () => { database.close(); resolve() }
      writing.onabort = () => reject(writing.error)
    }
  }), [
    [`doc/${local}`, JSON.stringify(["Local", { id: local, text: "# Local\n", changed_at: 1 }])],
    [`replica/9/${accountId}/${synced}`, JSON.stringify(["Synced", {
      id: synced, text: "# Edited\n", changed_at: 2, deleting: false,
      replica: {
        account: accountId,
        baseline: ["Present", 3, "# Before\n", 1],
        pending: { id: operationId, base_revision: 3, content: ["Save", "# Edited\n", 2] },
      },
    }])],
    ["catalog/v1", "not a document"],
  ])
  await page.goto("/")
  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  await expect(documents.getByRole("button", { name: "Local", exact: true })).toBeVisible()
  await expect(documents.getByRole("button", { name: "Edited", exact: true })).toBeVisible()
  // The change that was under way is sent again as the same operation.
  await expect.poll(() => sent).toMatchObject([{ operationId, baseRevision: 3, text: "# Edited\n" }])
  const records = await scanStoreRecords(page)
  expect(records.map(record => record.key).sort()).toEqual([local, synced, "catalog/v1"].sort())
  expect(records.find(record => record.key === "catalog/v1")?.value).toBe("not a document")
})

test("account replica edits persist without creating a Source copy", async ({ page }) => {
  const accountId = "account-a"
  const document = { document_id: fixtureDocumentId("synced"), text: "# Synced\n" }
  const key = document.document_id
  await page.route("**/api/account", route => route.fulfill({
    status: 200,
    contentType: "application/json",
    body: JSON.stringify({ id: accountId, name: "Account A" }),
  }))
  await openApp(page)
  await expect(page.getByRole("textbox", { name: "Text" })).toBeVisible()
  await replaceStoreRecords(page, [{
    key,
    value: encodeStoredDocument(document, { account: accountId }),
  }])

  await page.reload()
  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  const synced = documents.getByRole("button", { name: "Synced", exact: true })
  await expect(synced).toBeVisible()
  await synced.click()
  const text = page.getByRole("textbox", { name: "Text" })
  await expect(text).toHaveValue(document.text)

  await text.fill("# Changed\n")
  await expect.poll(async () => {
    const value = await readStoredDocumentRaw(page, key)
    return syncedText(value)
  }).toBe("# Changed\n")
  expect(await scanStoreRecords(page)).toHaveLength(1)
})

test("Replica write failure clears when a later edit saves without a retry button", async ({ page }) => {
  const accountId = "account-a"
  const document = { document_id: fixtureDocumentId("failed-replica"), text: "# Synced\n" }
  const key = document.document_id
  await page.route("**/api/account", route => route.fulfill({
    contentType: "application/json",
    body: JSON.stringify({ id: accountId, name: "Account A" }),
  }))
  await page.route("**/api/documents**", route => route.fulfill({ status: 503 }))
  await openApp(page)
  await replaceStoreRecords(page, [{ key, value: encodeStoredDocument(document, { account: accountId }) }])
  await page.reload()
  await openDocuments(page)
  await page.getByRole("complementary", { name: "Documents" })
    .getByRole("button", { name: "Synced", exact: true }).click()
  const text = page.getByRole("textbox", { name: "Text" })
  const indicator = page.locator(".loomark-save-status")
  await expect(text).toHaveValue(document.text)
  await expect(indicator).toHaveAttribute("title", "Saved on this device")
  await page.evaluate(installDocumentPutFailure, key)
  await text.fill("# Edited\n")
  await expect(indicator).toHaveAttribute("title", "Not saved")
  await page.getByRole("button", { name: "Toggle documents" }).click()
  for (const width of [320, 390, 1280]) {
    await page.setViewportSize({ width, height: 844 })
    await expect(indicator).toHaveAccessibleName("Not saved")
    await expect(indicator).toBeInViewport()
    await expect(page.getByRole("button", { name: "Retry saving", exact: true })).toHaveCount(0)
    await page.evaluate(() => window.document.documentElement.setAttribute("data-loomark-bottom-obscured", ""))
    await expect(indicator).toBeVisible()
    await expect(indicator).toHaveAccessibleName("Not saved")
    await expect(page.locator(".loomark-bottom-actions")).toBeHidden()
    await page.evaluate(() => window.document.documentElement.removeAttribute("data-loomark-bottom-obscured"))
  }
  await page.evaluate(removeDocumentPutFailure)
  await text.fill("# Edited again\n")
  await expect.poll(async () => syncedText(await readStoredDocumentRaw(page, key)))
    .toBe("# Edited again\n")
  await expect(indicator).toHaveAttribute("title", "Saved on this device")
})

for (const lookup of ["signed-out", "unavailable"] as const) {
  test(`editing resumes Replica persistence when account is ${lookup}`, async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 })
    const accountId = "account-a"
    const document = {
      document_id: fixtureDocumentId(`menu-retry-${lookup}`),
      text: "# Recovery document\n",
    }
    const key = document.document_id
    let signedIn = true
    await page.route("**/api/account", route => signedIn
      ? route.fulfill({
        contentType: "application/json",
        body: JSON.stringify({ id: accountId, name: "Account A" }),
      })
      : route.fulfill({ status: lookup === "unavailable" ? 503 : 401 }))
    await page.route("**/api/auth/sign-out", route => {
      signedIn = false
      return route.fulfill({ status: 204 })
    })
    await page.route("**/api/documents**", route => route.fulfill({ status: 503 }))
    await openApp(page)
    await replaceStoreRecords(page, [{ key, value: encodeStoredDocument(document, { account: accountId }) }])
    await page.reload()
    await openDocuments(page)
    await page.getByRole("complementary", { name: "Documents" })
      .getByRole("button", { name: "Recovery document", exact: true }).click()
    const editor = page.getByRole("textbox", { name: "Text" })
    await expect(editor).toHaveValue(document.text)
    await page.evaluate(installDocumentPutFailure, key)
    await editor.fill("# Keep after sign-out\n")
    await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Not saved")
    await page.getByRole("button", { name: "More actions" }).click()
    const menu = page.locator("#loomark-more-actions-content")
    await expect(menu.getByText("Account A", { exact: true })).toBeVisible()
    await menu.getByRole("button", { name: "Sign out", exact: true }).click()
    await expect(menu.getByRole("button", { name: "Login with Google" })).toBeVisible()
    if (lookup === "unavailable") {
      await page.evaluate(() => globalThis.document.dispatchEvent(new Event("visibilitychange")))
      await expect(menu.getByRole("button", { name: "Check account connection" })).toBeVisible()
    }
    await page.evaluate(removeDocumentPutFailure)
    await expect(menu.getByRole("button", { name: "Retry saving" })).toHaveCount(0)
    await page.getByRole("button", { name: "More actions" }).click()
    await editor.fill("# Kept after sign-out\n")
    await expect.poll(async () => syncedText(await readStoredDocumentRaw(page, key)))
      .toBe("# Kept after sign-out\n")
    await expect(editor).toHaveValue("# Kept after sign-out\n")
    await expect(menu.getByRole("button", { name: "Retry saving" })).toHaveCount(0)
  })
}

test("duplicate leads select and delete by Document ID", async ({ page }) => {
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# Same\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# Same\n" }
  await openStoredDocuments(page, [documentB, documentA])
  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  const selected = documents.getByRole("button", { name: "Same (2 of 2)", exact: true })
  await selected.click()
  await expect(selected).toHaveAttribute("data-state", "active")
  await expect.poll(() => readEditingHint(page))
    .toBe(documentB.document_id)

  await openDeleteConfirmation(page, "Same (1 of 2)")
  await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
  await expect.poll(() => readStoredDocuments(page)).toEqual([documentB])
  await expect(documents.getByRole("button", { name: "Same", exact: true }))
    .toHaveAttribute("data-state", "active")
  await expect(documents.getByRole("button", { name: /^Same \(/ })).toHaveCount(0)
})

test("edits reorder documents at once, and reload keeps their Change time order", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  const documentC = { document_id: fixtureDocumentId("document-c"), text: "# C\n" }
  await replaceStoreRecords(page, [
    { key: documentA.document_id, value: encodeStoredDocument(documentA) },
    { key: documentB.document_id, value: encodeStoredDocument(documentB) },
    { key: documentC.document_id, value: encodeStoredDocument(documentC) },
  ])
  await page.reload()
  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  const order = async () => documents
    .locator('[data-slot="sidebar-menu-button"][aria-label]')
    .evaluateAll(buttons => (
      buttons.map(button => button.getAttribute("aria-label"))
        .filter((label): label is string => label !== null && !label.startsWith("Delete ")
          && label !== "Documents" && label !== "New document"
    )))
  await expect.poll(order).toEqual(["A", "B", "C"])

  const text = page.getByRole("textbox", { name: "Text" })
  await documents.getByRole("button", { name: "C", exact: true }).click()
  await expect(text).toHaveValue(documentC.text)
  await expect.poll(order).toEqual(["A", "B", "C"])
  await text.fill("# C changed\n")
  await expect.poll(order).toEqual(["C changed", "A", "B"])
  await expectStoredDocument(page, { ...documentC, text: "# C changed\n" })
  await documents.getByRole("button", { name: "B", exact: true }).click()
  await expect.poll(order).toEqual(["C changed", "A", "B"])

  // Documents changed at the same time follow Document ID order.
  await page.reload()
  await openDocuments(page)
  await expect.poll(order).toEqual(["C changed", "A", "B"])
  await documents.getByRole("button", { name: "B", exact: true }).click()
  await expect(text).toHaveValue(documentB.text)
  await text.fill("# B changed\n")
  await expectStoredDocument(page, { ...documentB, text: "# B changed\n" })
  await page.reload()
  await openDocuments(page)
  await expect.poll(order).toEqual(["B changed", "C changed", "A"])

  await page.getByLabel("Import Markdown")
    .setInputFiles("tests/fixtures/import-bom-crlf.bin")
  await expect.poll(order).toHaveLength(4)
  await expect.poll(async () => (await order())[0]).toBe("Imported\ntext")
  await page.getByRole("button", { name: "B changed", exact: true }).click()
  await expect.poll(async () => (await order())[0]).toBe("Imported\ntext")

  await page.locator("#loomark-editor").getByRole("button", { name: "New document" }).click()
  await expect(text).toHaveValue("")
  await text.fill("# New promotion\n")
  await expect.poll(async () => (await order())[0]).toBe("New promotion")
})

test("startup is read-only and restores an accepted Editing Document", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  await replaceStoreRecords(page, [
    { key: documentA.document_id, value: encodeStoredDocument(documentA) },
    { key: documentB.document_id, value: encodeStoredDocument(documentB) },
  ])
  await writeEditingHint(page, documentB.document_id)

  await page.addInitScript(installStoreMutationLog)
  await page.addInitScript(() => {
    const writes: string[] = []
    ;(globalThis as typeof globalThis & { __loomarkLocalStorageWrites?: string[] }).__loomarkLocalStorageWrites = writes
    const origSet = Storage.prototype.setItem
    Storage.prototype.setItem = function (key: string, value: string) {
      if (this === globalThis.localStorage) writes.push(`set:${key}`)
      return origSet.call(this, key, value)
    }
    const origRemove = Storage.prototype.removeItem
    Storage.prototype.removeItem = function (key: string) {
      if (this === globalThis.localStorage) writes.push(`remove:${key}`)
      return origRemove.call(this, key)
    }
    const origClear = Storage.prototype.clear
    Storage.prototype.clear = function () {
      if (this === globalThis.localStorage) writes.push("clear")
      return origClear.call(this)
    }
  })
  await page.reload()
  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(documentB.text)
  await expect(documents.getByRole("button", { name: "B", exact: true }))
    .toHaveAttribute("data-state", "active")
  expect(await readStoreMutationLog(page)).toEqual([])
  expect(await page.evaluate(() => (
    (globalThis as typeof globalThis & { __loomarkLocalStorageWrites?: string[] }).__loomarkLocalStorageWrites ?? []
  ))).toEqual([])
})

test("an invalid Editing Document hint is equivalent to no Editing Document", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  await replaceStoreRecords(page, [
    { key: documentA.document_id, value: encodeStoredDocument(documentA) },
  ])
  await writeEditingHint(page, "not-a-document-id")

  await page.reload()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(documentA.text)
  await expect(page.getByRole("heading", { name: "Document recovery" })).toHaveCount(0)
})

test("Document Sidebar switches saved Sources A to B to A without cross-document undo", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  await replaceStoreRecords(page, [
    { key: documentA.document_id, value: encodeStoredDocument(documentA) },
    { key: documentB.document_id, value: encodeStoredDocument(documentB) },
  ])

  await reloadIntoFirstCard(page)
  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  const text = page.getByRole("textbox", { name: "Text" })
  await expect(documents.getByRole("button", { name: "A", exact: true }))
    .toHaveAttribute("data-state", "active")
  await expect(documents.getByRole("button", { name: "B", exact: true }))
    .toBeVisible()

  await text.fill("# A edited\n")
  await expectStoredDocument(page, { ...documentA, text: "# A edited\n" })
  await page.getByRole("tab", { name: "Split" }).click()
  await expect(page.getByRole("heading", { name: "A edited" })).toBeVisible()

  await documents.getByRole("button", { name: "B", exact: true }).click()
  await expect(text).toHaveValue(documentB.text)
  await expect(page.getByRole("button", { name: "Toggle documents" })).toHaveAttribute("aria-expanded", "true")
  await expect.poll(() => readEditingHint(page))
    .toBe(documentB.document_id)
  await expect(page.getByRole("tab", { name: "Split" })).toHaveAttribute(
    "aria-selected",
    "true",
  )
  await expect(page.getByRole("heading", { name: "B" })).toBeVisible()
  await expect(page.getByRole("heading", { name: "A edited" })).toHaveCount(0)
  await text.focus()
  await page.keyboard.press("Control+Z")
  await expect(text).toHaveValue(documentB.text)

  await documents.getByRole("button", { name: "A edited", exact: true }).click()
  await expect(text).toHaveValue("# A edited\n")
  await expect.poll(() => readEditingHint(page))
    .toBe(documentA.document_id)
  await expect(page.getByRole("heading", { name: "A edited" })).toBeVisible()
  expect(await readStoredDocumentRaw(page, documentB.document_id))
    .toBe(encodeStoredDocument(documentB))
  await page.reload()
  await expect(text).toHaveValue("# A edited\n")
})

test("Editing Document writes are last-invocation-wins", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  await replaceStoreRecords(page, [
    { key: documentA.document_id, value: encodeStoredDocument(documentA) },
    { key: documentB.document_id, value: encodeStoredDocument(documentB) },
  ])

  await page.reload()
  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  const text = page.getByRole("textbox", { name: "Text" })
  await documents.getByRole("button", { name: "B", exact: true }).click()
  await documents.getByRole("button", { name: "A", exact: true }).click()
  await expect(text).toHaveValue(documentA.text)
  await expect.poll(() => readEditingHint(page))
    .toBe(documentA.document_id)

  await page.reload()
  await expect(text).toHaveValue(documentA.text)
})

test("remember failure cannot affect editing or Source recovery", async ({ page }) => {
  await page.addInitScript((blockedKey: string) => {
    const orig = Storage.prototype.setItem
    Storage.prototype.setItem = function (key: string, value: string) {
      if (key === blockedKey) throw new DOMException("QuotaExceededError", "QuotaExceededError")
      return orig.call(this, key, value)
    }
  }, EDITING_DOCUMENT_KEY)
  await openApp(page)
  await waitForRepositoryOpen(page)
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  await replaceStoreRecords(page, [
    { key: documentA.document_id, value: encodeStoredDocument(documentA) },
    { key: documentB.document_id, value: encodeStoredDocument(documentB) },
  ])

  await reloadIntoFirstCard(page)
  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  const text = page.getByRole("textbox", { name: "Text" })
  await documents.getByRole("button", { name: "B", exact: true }).click()
  await expect(text).toHaveValue(documentB.text)
  await expect(page.getByRole("heading", { name: "Document recovery" })).toHaveCount(0)
  expect(await readEditingHint(page)).toBeNull()

  // The URL names B, so a reload opens it without the failed remember.
  await page.reload()
  await expect(text).toHaveValue(documentB.text)
  await expect(page.getByRole("heading", { name: "Document recovery" })).toHaveCount(0)
})

test("New stays ephemeral and its first Source save is not remembered", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const before = await readStoredDocuments(page)
  expect(before).toHaveLength(1)

  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  await page.evaluate(installStoreMutationLog)
  await page.locator("#loomark-editor").getByRole("button", { name: "New document" }).click()
  await expect.poll(() => readStoredDocuments(page).then(documents => documents.length)).toBe(1)
  expect(await readStoreMutationLog(page)).toEqual([])
  const after = await readStoredDocuments(page)
  expect(after).toEqual(before)
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue("")
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# Project notes\n")
  await expect.poll(() => readStoredDocuments(page).then(documents => documents.find(
    document => !before.some(previous => previous.document_id === document.document_id),
  ) ?? null)).not.toBeNull()
  const created = (await readStoredDocuments(page)).find(
    document => !before.some(previous => previous.document_id === document.document_id),
  )
  if (!created) throw new Error("created Source missing")
  await expectStoredDocument(page, { ...created, text: "# Project notes\n" })
  await expect(documents.locator('[data-state="active"]')).toContainText("Project notes")
  const mutations = await readStoreMutationLog(page)
  expect(mutations.some(mutation => mutation.key === created.document_id))
    .toBe(true)
  expect(await readEditingHint(page)).toBeNull()
  const renamed = await readStoredDocuments(page)

  // Without an Editing Document hint, the most recently changed one opens.
  await page.reload()
  await openDocuments(page)
  await expect(documents.getByRole("button", { name: "Project notes", exact: true }))
    .toHaveAttribute("data-state", "active")
  await expect(text).toHaveValue("# Project notes\n")
  expect(await readEditingHint(page)).toBeNull()
  expect(await readStoredDocuments(page)).toEqual(renamed)
})

test("Delete document removes a non-active Source without moving the editor", async ({ page }) => {
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  await openStoredDocuments(page, [documentA, documentB])

  const text = page.getByRole("textbox", { name: "Text" })
  await expect(text).toHaveValue(documentA.text)
  await openDeleteConfirmation(page, "B")
  const dialog = page.getByRole("alertdialog")
  await expect(dialog).toContainText('Delete "B"?')
  await dialog.getByRole("button", { name: "Delete document" }).click()

  await expect.poll(() => readStoredDocuments(page)).toEqual([documentA])
  await expect(text).toHaveValue(documentA.text)
  await page.reload()
  await openDocuments(page)
  await expect(text).toHaveValue(documentA.text)
  await expect(page.getByRole("button", { name: "B", exact: true })).toHaveCount(0)
})

for (const storage of ["Source", "Replica"] as const) {
  test(`failed non-active ${storage} deletion notifies on each attempt, not navigation`, async ({ page }) => {
    const accountId = "account-a"
    const a = { document_id: fixtureDocumentId("delete-a"), text: "# A\n" }
    const b = { document_id: fixtureDocumentId("delete-b"), text: "# B\n" }
    await page.route("**/api/account", route => route.fulfill({
      contentType: "application/json", body: JSON.stringify({ id: accountId, name: "Account A" }),
    }))
    await page.route("**/api/documents**", route => route.fulfill({ status: 503 }))
    await openApp(page)
    await expect(page.getByRole("textbox", { name: "Text" })).toBeVisible()
    const key = b.document_id
    await replaceStoreRecords(page, [
      { key: a.document_id, value: encodeStoredDocument(a) },
      { key, value: storage === "Source" ? encodeStoredDocument(b) : encodeStoredDocument(b, { account: accountId }) },
    ])
    await page.reload()
    await openDocuments(page)
    await page.getByRole("button", { name: "A", exact: true }).click()
    if (storage === "Replica") {
      await page.evaluate(installDocumentPutFailure, key)
    } else {
      await page.evaluate(key => {
        const original = IDBObjectStore.prototype.delete
        IDBObjectStore.prototype.delete = function(recordKey) {
          if (recordKey === key) throw new DOMException("Storage unavailable", "UnknownError")
          return original.call(this, recordKey)
        }
      }, key)
    }
    for (let attempt = 0; attempt < 2; attempt++) {
      await openDeleteConfirmation(page, "B")
      await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
      const toast = page.getByRole("alert")
      await expect(toast).toBeVisible()
      await expect(toast).toHaveAttribute("data-variant", "destructive")
      await expect(toast).toContainText("The document was not deleted.")
      await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(a.text)
      await toast.getByRole("button", { name: "Close notification" }).click()
      await expect(toast).toBeHidden()
    }
    await page.getByRole("button", { name: "B", exact: true }).click()
    await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(b.text)
    await expect(page.getByRole("alert")).toBeHidden()
    expect(await readStoredDocumentRaw(page, key)).toBeDefined()
  })
}

test("Delete icon is disabled while deletion is pending", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  await replaceStoreRecords(page, [
    { key: documentA.document_id, value: encodeStoredDocument(documentA) },
    { key: documentB.document_id, value: encodeStoredDocument(documentB) },
  ])
  await page.addInitScript(() => {
    const prototype = IDBObjectStore.prototype as any
    const originalDelete = prototype.delete
    prototype.delete = function(this: IDBObjectStore, key: IDBValidKey) {
      const request = originalDelete.call(this, key)
      if (typeof key === "string") {
        const store = this
        let released = false
        ;(window as any).releasePendingDelete = () => { released = true }
        const keepAlive = () => {
          if (released) return
          const request = store.get("__loomark_delete_keepalive__")
          request.addEventListener("success", keepAlive, { once: true })
          request.addEventListener("error", keepAlive, { once: true })
        }
        keepAlive()
      }
      return request
    }
  })
  await page.reload()

  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  await documents.getByRole("button", { name: "B", exact: true }).click()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue("# B\n")
  await openDeleteConfirmation(page, "B")
  await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
  await expect(documents.getByRole("button", { name: 'Delete "B"', exact: true }))
    .toBeDisabled()
  await page.evaluate(() => (window as any).releasePendingDelete())
  await expect.poll(() => readStoredDocumentRaw(page, documentB.document_id))
    .toBeUndefined()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue("# A\n")
})

test("Delete document activates and remembers the newest fallback", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  const documentC = { document_id: fixtureDocumentId("document-c"), text: "# C\n" }
  await replaceStoreRecords(page, [
    { key: documentA.document_id, value: encodeStoredDocument(documentA) },
    { key: documentB.document_id, value: encodeStoredDocument(documentB) },
    { key: documentC.document_id, value: encodeStoredDocument(documentC) },
  ])
  await writeEditingHint(page, documentA.document_id)
  await page.reload()

  const text = page.getByRole("textbox", { name: "Text" })
  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  await documents.getByRole("button", { name: "C", exact: true }).click()
  await expect(text).toHaveValue(documentC.text)
  const newestC = { ...documentC, text: "# C newest\n" }
  await text.fill(newestC.text)
  await expectStoredDocument(page, newestC)
  await documents.getByRole("button", { name: "A", exact: true }).click()
  await openDeleteConfirmation(page, "A")
  const dialog = page.getByRole("alertdialog")
  await dialog.getByRole("button", { name: "Delete document" }).click()

  await expect(text).toHaveValue(newestC.text)
  await expect.poll(() => readEditingHint(page))
    .toBe(documentC.document_id)
  await expect.poll(() => readStoredDocumentRaw(page, documentA.document_id))
    .toBeUndefined()
  await page.reload()
  await expect(text).toHaveValue(newestC.text)
})

test("Delete document cancellation preserves the Source and editor", async ({ page }) => {
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  await openStoredDocuments(page, [documentA, documentB])

  await openDeleteConfirmation(page, "B")
  const dialog = page.getByRole("alertdialog")
  await dialog.getByRole("button", { name: "Cancel" }).click()

  await expect(dialog).toHaveCount(0)
  await expect.poll(() => readStoredDocuments(page)).toEqual([documentA, documentB])
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# Still editable\n")
  await expect(text).toHaveValue("# Still editable\n")
})

test("queued full-value input cannot commit a rejected range edit to Documents", async ({ page }) => {
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  await openStoredDocuments(page, [documentA, documentB])
  await page.getByRole("tab", { name: "Split" }).click()
  const text = page.getByRole("textbox", { name: "Text" })
  const preview = page.getByRole("region", { name: "Markdown preview" })
  await expect(text).toHaveValue(documentA.text)
  await expect(preview.getByRole("heading", { name: "A" })).toBeVisible()
  await page.evaluate(installDocumentPutLog, documentA.document_id)

  // A divergent native value gives valid before/after range facts whose start
  // is past the accepted Document text. Loomark rejects that ReplaceRange and
  // restores the Document; the subsequent ReplaceAll was queued before that
  // rejection and must not commit the divergent native value.
  const beforeDrain = await text.evaluate(element => {
    const area = element as HTMLTextAreaElement
    area.value = "# A\nLONG"
    area.setSelectionRange(area.value.length, area.value.length)
    area.dispatchEvent(new InputEvent("beforeinput", {
      bubbles: true, composed: true, cancelable: true, inputType: "insertText", data: "!",
    }))
    area.value += "!"
    area.setSelectionRange(area.value.length, area.value.length)
    area.dispatchEvent(new InputEvent("input", {
      bubbles: true, composed: true, inputType: "insertText", data: "!",
    }))
    area.value += "X"
    area.dispatchEvent(new InputEvent("input", {
      bubbles: true, composed: true, inputType: "insertText", data: "X",
    }))
    return area.value
  })
  expect(beforeDrain).toBe("# A\nLONG!X")
  await expect(text).toHaveValue(documentA.text)
  await expect(preview.getByRole("heading", { name: "A" })).toBeVisible()
  await expect(preview).not.toContainText("LONG")
  await page.waitForTimeout(350) // Let an incorrectly accepted edit reach quiet Autosave.
  expect(await readDocumentPutLog(page)).toEqual([])
  expect(await readStoredDocuments(page)).toEqual([documentA, documentB])

  await text.evaluate(element => (element as HTMLTextAreaElement).setSelectionRange(3, 3))
  await text.press("B")
  await expect(text).toHaveValue("# AB\n")
  await expect(preview.getByRole("heading", { name: "AB" })).toBeVisible()
  await expectStoredDocument(page, { ...documentA, text: "# AB\n" })
})

test("final Delete leaves an empty New with a live Split Preview", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const split = page.getByRole("tab", { name: "Split" })
  await split.click()
  await openDocuments(page)
  await page.getByRole("button", { name: /^Delete "/ }).first().click()
  await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
  const text = page.getByRole("textbox", { name: "Text" })
  await expect(text).toHaveValue("")
  await expect(split).toHaveAttribute("aria-selected", "true")
  await expect.poll(() => readStoredDocuments(page)).toEqual([])
  await text.fill("# Recreated\n")
  await expect(page.getByRole("heading", { name: "Recreated" })).toBeVisible()
  await expect.poll(() => readStoredDocuments(page)).toHaveLength(1)
})

test("Document delete icon is directly accessible and keyboard operable", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# Icon test\n")

  await openDocuments(page)
  const deleteButton = page.getByRole("button", { name: 'Delete "Icon test"', exact: true })
  await expect(deleteButton).toHaveAttribute("title", 'Delete "Icon test"')
  await deleteButton.focus()
  await page.keyboard.press("Enter")
  const dialog = page.getByRole("alertdialog")
  await expect(dialog).toContainText('Delete "Icon test"?')
  await dialog.getByRole("button", { name: "Cancel" }).click()
  await expect(dialog).toHaveCount(0)
  await expect(text).toHaveValue("# Icon test\n")
})

test("Document controls remain accessible without horizontal overflow at 390 px", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 })
  await openApp(page)
  await waitForRepositoryOpen(page)
  const toggle = page.getByRole("button", { name: "Toggle documents" })
  await expect(toggle)
    .toHaveAttribute("aria-expanded", "false")
  const sidebar = page.locator("#loomark-document-sidebar")
  await expect(sidebar)
    .toHaveAttribute("aria-hidden", "true")
  await expect(page.getByRole("tab", { name: "Text" })).toBeVisible()
  await expect(page.getByRole("tab", { name: "Preview" })).toBeVisible()
  await expect(page.getByRole("tab", { name: "Split" })).toBeVisible()
  await toggle.focus()
  await page.keyboard.press("Enter")
  await expect(sidebar).toBeVisible()
  await expect.poll(() => sidebar.evaluate(element => (
    element.contains(document.activeElement)
  ))).toBe(true)
  const newDocument = sidebar.getByRole("button", { name: "New document" })
  await expect(newDocument).toBeVisible()
  const sidebarFooter = sidebar.locator('[data-slot="sidebar-footer"]')
  await expect(sidebarFooter.getByRole("toolbar", { name: "Example documents" }))
    .toBeVisible()
  const importControl = sidebarFooter.locator("label[title=\"Import Markdown\"]")
  const importInput = page.getByLabel("Import Markdown")
  const exportControl = sidebarFooter.getByRole("button", { name: "Export Markdown" })
  await exportControl.focus()
  await page.keyboard.press("Shift+Tab")
  await expect(importInput).toBeFocused()
  expect(await importInput.evaluate(input => input.matches(":focus-visible"))).toBe(true)
  expect(await importControl.evaluate(element => Number.parseFloat(getComputedStyle(element).outlineWidth))).toBeGreaterThan(0)
  await expect.poll(() => importControl.evaluate(label => {
    const bounds = label.getBoundingClientRect()
    const target = document.elementFromPoint(
      bounds.x + bounds.width / 2,
      bounds.y + bounds.height / 2,
    )
    return target !== null && label.contains(target)
  })).toBe(true)
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true)
})

test("Document sidebar leaves desktop writing unobscured and its toggle in place", async ({ page }) => {
  await page.setViewportSize({ width: 1280, height: 900 })
  await openApp(page)
  await waitForRepositoryOpen(page)
  const toggle = page.getByRole("button", { name: "Toggle documents" })
  const sidebar = page.locator("#loomark-document-sidebar")
  const text = page.getByRole("textbox", { name: "Text" })
  const closedPosition = await toggle.evaluate(element => ({
    x: element.getBoundingClientRect().x,
    y: element.getBoundingClientRect().y,
  }))
  await expect(toggle).toHaveAttribute("aria-expanded", "false")
  await expect(sidebar).toHaveAttribute("aria-hidden", "true")
  await openDocuments(page)
  await expect(toggle).toHaveAttribute("aria-expanded", "true")
  await expect(sidebar).toBeVisible()
  await expect.poll(() => text.evaluate(element => {
    const sidebar = document.getElementById("loomark-document-sidebar")!
    return element.getBoundingClientRect().left >= sidebar.getBoundingClientRect().right
  })).toBe(true)
  await toggle.click()
  await expect(sidebar).toHaveAttribute("aria-hidden", "true")
  expect(await toggle.evaluate(element => ({
    x: element.getBoundingClientRect().x,
    y: element.getBoundingClientRect().y,
  }))).toEqual(closedPosition)
  await expect(text).toBeVisible()
  await toggle.click()
  await expect(sidebar).toBeVisible()
  expect(await toggle.evaluate(element => ({
    x: element.getBoundingClientRect().x,
    y: element.getBoundingClientRect().y,
  }))).toEqual(closedPosition)
  await expect.poll(() => text.evaluate(element => {
    const sidebar = document.getElementById("loomark-document-sidebar")!
    return element.getBoundingClientRect().left >= sidebar.getBoundingClientRect().right
  })).toBe(true)
})

test("Document sidebar respects reduced motion", async ({ page }) => {
  await page.emulateMedia({ reducedMotion: "reduce" })
  await page.setViewportSize({ width: 1280, height: 900 })
  await openApp(page)
  await waitForRepositoryOpen(page)
  await openDocuments(page)
  const sidebar = page.locator("#loomark-document-sidebar")
  const shell = page.locator('[data-slot="sidebar-shell"][data-collapsible="offcanvas"]')

  await expect(sidebar).toHaveCSS("transition-duration", "0s")
  await expect(shell).toHaveCSS("transition-duration", "0s")
  await page.getByRole("button", { name: "Toggle documents" }).click()
  await expect(sidebar).toHaveAttribute("aria-hidden", "true")
})

for (const initialWidth of [390, 1280]) {
  test(`Sidebar choices survive both breakpoint directions from ${initialWidth} px`, async ({ page }) => {
    await page.setViewportSize({ width: initialWidth, height: 844 })
    await openApp(page)
    await waitForRepositoryOpen(page)
    const toggle = page.getByRole("button", { name: "Toggle documents" })
    const sidebar = page.locator("#loomark-document-sidebar")
    const editor = page.locator("#loomark-editor")
    const text = page.getByRole("textbox", { name: "Text" })
    await expect(toggle).toHaveAttribute("aria-expanded", "false")
    await text.focus()
    for (const width of [1280, 390, 1280]) {
      await page.setViewportSize({ width, height: 844 })
      await expect(toggle).toHaveAttribute("aria-expanded", "false")
      await expect.poll(() => editor.evaluate(element => (element as HTMLElement).inert)).toBe(false)
      await expect(text).toBeFocused()
    }
    await openDocuments(page)
    await text.focus()
    await expect(text).toBeFocused()
    await page.setViewportSize({ width: 390, height: 844 })
    await expect(toggle).toHaveAttribute("aria-expanded", "true")
    await expect.poll(() => editor.evaluate(element => (element as HTMLElement).inert)).toBe(true)
    await expect.poll(() => sidebar.evaluate(element => (
      element.contains(document.activeElement)
    ))).toBe(true)
    await page.setViewportSize({ width: 1280, height: 844 })
    await expect(toggle).toHaveAttribute("aria-expanded", "true")
    await expect.poll(() => editor.evaluate(element => (element as HTMLElement).inert)).toBe(false)
    await page.setViewportSize({ width: 390, height: 844 })
    await expect.poll(() => editor.evaluate(element => (element as HTMLElement).inert)).toBe(true)
    await toggle.click()
    await expect(toggle).toHaveAttribute("aria-expanded", "false")
    await expect.poll(() => editor.evaluate(element => (element as HTMLElement).inert)).toBe(false)
    await page.setViewportSize({ width: 1280, height: 844 })
    await expect(toggle).toHaveAttribute("aria-expanded", "false")
  })
}

test("Document switch does not wait for the active Source to save", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  await replaceStoreRecords(page, [
    { key: documentA.document_id, value: encodeStoredDocument(documentA) },
    { key: documentB.document_id, value: encodeStoredDocument(documentB) },
  ])

  await reloadIntoFirstCard(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  const documentAButton = documents.getByRole("button", { name: "A", exact: true })
  const documentBButton = documents.getByRole("button", { name: "B", exact: true })
  await text.pressSequentially("x")
  await expect(text).toHaveValue("# A\nx")
  await expect(page.getByText("Wait for saving to finish.")).toHaveCount(0)
  await documentBButton.click()
  await expect(text).toHaveValue(documentB.text)
  await expectStoredDocument(page, { ...documentA, text: "# A\nx" })
})

test("active remains unknown and does not hide valid Documents", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const valid = { document_id: fixtureDocumentId("valid-document"), text: "# Valid\n" }
  const legacy = JSON.stringify({ document_id: "legacy-document", text: "# Legacy\n", change_order: 1 })
  await replaceStoreRecords(page, [
    { key: LEGACY_ACTIVE_KEY, value: legacy },
    { key: valid.document_id, value: encodeStoredDocument(valid) },
  ])

  await page.reload()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(valid.text)
  expect(await readStoredDocumentRaw(page, LEGACY_ACTIVE_KEY)).toBe(legacy)
})

test("old three-field Source records remain preserved and unreadable", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const valid = { document_id: fixtureDocumentId("valid-document"), text: "# Valid\n" }
  const legacyKey = "legacy-document"
  const legacy = JSON.stringify({ document_id: "legacy-document", text: "# Legacy\n", change_order: 7 })
  await replaceStoreRecords(page, [
    { key: legacyKey, value: legacy },
    { key: valid.document_id, value: encodeStoredDocument(valid) },
  ])

  await page.reload()
  await openDocuments(page)
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(valid.text)
  await expect(page.getByRole("button", { name: "Legacy", exact: true })).toHaveCount(0)
  expect(await readStoredDocumentRaw(page, legacyKey)).toBe(legacy)
})

test("unknown metadata is preserved and cannot override a Source", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const document = { document_id: fixtureDocumentId("document-a"), text: "# Current\n" }
  const metadata = JSON.stringify({
    entries: [{ document_id: document.document_id, name: "Stale" }],
  })
  await replaceStoreRecords(page, [
    { key: document.document_id, value: encodeStoredDocument(document) },
    { key: CATALOG_KEY, value: metadata },
  ])

  await page.reload()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(document.text)
  expect(await readStoredDocumentRaw(page, CATALOG_KEY)).toBe(metadata)
})

test("Preview prepares after its status paints and refreshes typed Markdown", async ({ page }) => {
  await openApp(page)

  const source = [
    "# Preview heading",
    "",
    "[Canopy](https://example.test)",
    "",
    '<div id="unsafe-preview">raw HTML</div>',
    "",
  ].join("\n")
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill(source)
  await page.evaluate(() => {
    const state = globalThis as typeof globalThis & {
      __loomarkPreparingObserved?: boolean
    }
    state.__loomarkPreparingObserved = false
    const observer = new MutationObserver(() => {
      if (document.body.textContent?.includes("Preparing preview…")) {
        state.__loomarkPreparingObserved = true
        observer.disconnect()
      }
    })
    observer.observe(document.body, { childList: true, subtree: true })
  })
  await page.getByRole("tab", { name: "Preview" }).click()

  await expect.poll(() => page.evaluate(() => (
    (globalThis as typeof globalThis & { __loomarkPreparingObserved?: boolean })
      .__loomarkPreparingObserved ?? false
  ))).toBe(true)
  await expect(page.getByRole("heading", { name: "Preview heading" })).toBeVisible()
  const link = page.getByRole("link", { name: "Canopy" })
  await expect(link).toHaveAttribute("href", "https://example.test")
  await expect(link).toHaveAttribute("target", "_blank")
  await expect(link).toHaveAttribute("rel", "noopener noreferrer")
  await page.context().route("https://example.test/", route => route.fulfill({
    status: 200,
    contentType: "text/html",
    body: "External preview link opened",
  }))
  const popupPromise = page.waitForEvent("popup")
  await link.click()
  const popup = await popupPromise
  await expect.poll(() => popup.url()).toBe("https://example.test/")
  await popup.close()
  await expect(page.getByRole("region", { name: "Markdown preview" }).getByText('<div id="unsafe-preview">raw HTML</div>')).toBeVisible()
  await expect(page.locator("#unsafe-preview")).toHaveCount(0)

  // An edit keeps the previous Preview on screen until the next one replaces it.
  await page.getByRole("tab", { name: "Split" }).click()
  await expect(page.getByRole("heading", { name: "Preview heading" })).toBeVisible()
  await page.evaluate(() => {
    const state = globalThis as typeof globalThis & { __loomarkPreviewGaps?: number }
    state.__loomarkPreviewGaps = 0
    new MutationObserver(() => {
      if (!document.querySelector('[aria-label="Markdown preview"] h1')) {
        state.__loomarkPreviewGaps! += 1
      }
    }).observe(document.body, { childList: true, subtree: true })
  })
  await text.fill("# Updated heading\n")
  await expect(page.getByRole("heading", { name: "Updated heading" })).toBeVisible()
  expect(await page.evaluate(() => (
    (globalThis as typeof globalThis & { __loomarkPreviewGaps?: number }).__loomarkPreviewGaps
  ))).toBe(0)
  await page.getByRole("tab", { name: "Text" }).click()
  await page.getByRole("tab", { name: "Preview" }).click()
  await expect(page.getByRole("heading", { name: "Updated heading" })).toBeVisible()
  await expect(page.getByRole("heading", { name: "Preview heading" })).toHaveCount(0)
})

test("imported active-looking Markdown stays inert and exports losslessly", async ({ page }) => {
  // Reopening without a remembered document picks by Document ID, so the import must be the only one.
  await openEmptyNew(page)
  const origin = new URL(page.url()).origin
  const blockedRequests: string[] = []
  await page.context().route("**/*", route => {
    if (new URL(route.request().url()).origin === origin) return route.continue()
    blockedRequests.push(route.request().url())
    return route.abort()
  })
  await page.evaluate(() => { (globalThis as typeof globalThis & { __unsafeNote?: number }).__unsafeNote = 0 })
  const source = [
    "# Safe imported material", "",
    '<script>globalThis.__unsafeNote=1</script>', "",
    '<img src="https://blocked-notes.test/pixel" onerror="globalThis.__unsafeNote=2">', "",
    '<svg onload="globalThis.__unsafeNote=3"></svg>', "",
    '<iframe srcdoc="<script>parent.__unsafeNote=4</script>"></iframe>', "",
    '[mixed](JaVaScRiPt:globalThis.__unsafeNote=5)', "",
    '[entity](jav&#x61;script:globalThis.__unsafeNote=6)', "",
    '[control](java&#x09;script:globalThis.__unsafeNote=7)', "",
    '[data](data:text/html,unsafe-note)', "",
    '[other](vbscript:unsafe-note)', "",
    '![image](data:image/svg+xml,unsafe-note)', "",
    '```html', '<img src="https://blocked-notes.test/code" onerror="globalThis.__unsafeNote=8">', '```', "",
  ].join("\n")
  await page.getByRole("button", { name: "More actions" }).click()
  await page.locator(".loomark-menu").getByLabel("Import Markdown").setInputFiles({
    name: "safe-material.md", mimeType: "text/markdown", buffer: Buffer.from(source),
  })
  const editor = page.getByRole("textbox", { name: "Text" })
  await expect(editor).toHaveValue(source)
  await page.getByRole("tab", { name: "Preview", exact: true }).click()
  const preview = page.getByRole("region", { name: "Markdown preview" })
  await expect(preview.getByRole("heading", { name: "Safe imported material" })).toBeVisible()
  await expect(preview.locator("script,img,svg,iframe,[onerror],[onload]")).toHaveCount(0)
  await expect(preview.locator("a")).toHaveCount(0)
  await expect(preview.locator("[data-loomark-preview-url-rejected]")).toHaveCount(6)
  await expect(preview).toContainText('<script>globalThis.__unsafeNote=1</script>')
  expect(await page.evaluate(() => (globalThis as typeof globalThis & { __unsafeNote?: number }).__unsafeNote)).toBe(0)
  expect(blockedRequests).toEqual([])
  expect((await downloadCurrentMarkdown(page)).text).toBe(source)
  await expect(page.getByRole("status", { name: "Saved on this device", exact: true })).toBeVisible()
  await page.reload()
  await expect(editor).toHaveValue(source)
})

test("Preview links preserve unsaved writing when activated by keyboard", async ({ page }) => {
  await openApp(page)
  const originalUrl = page.url(), external = "https://safe-preview.test/read"
  const source = `# Link notes\n\n[HTTPS](${external})\n\n[Section](#section)\n`
  const editor = page.getByRole("textbox", { name: "Text" })
  await editor.fill(source)
  await expect(page.getByRole("status", { name: "Saved on this device", exact: true })).toBeVisible()
  await page.getByRole("tab", { name: "Preview", exact: true }).click()
  await expect(page.getByRole("link", { name: "HTTPS", exact: true })).toBeVisible()
  await page.getByRole("tab", { name: "Split", exact: true }).click()
  await page.evaluate(installDocumentPutFailure, undefined)
  await editor.press("Control+End")
  await editor.pressSequentially("Unsaved latest writing")
  await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Not saved")
  const latest = source + "Unsaved latest writing"
  // Both destinations are fulfilled locally; no external server or user data is used.
  await page.context().route(external, route => route.fulfill({ contentType: "text/html", body: "Safe link fixture" }))
  await page.context().route(originalUrl, route => route.fulfill({ contentType: "text/html", body: "Fragment fixture" }))
  for (const [name, destination] of [["HTTPS", external], ["Section", new URL("#section", originalUrl).href]]) {
    const link = page.getByRole("link", { name, exact: true })
    await expect(link).toHaveAttribute("target", "_blank")
    await expect(link).toHaveAttribute("rel", "noopener noreferrer")
    const pending = page.waitForEvent("popup")
    await link.focus()
    await link.press("Enter")
    const popup = await pending
    await expect(popup).toHaveURL(destination)
    await popup.waitForLoadState("domcontentloaded")
    expect(await popup.evaluate(() => window.opener === null)).toBe(true)
    await popup.close()
    await expect(page).toHaveURL(originalUrl)
    await expect(editor).toHaveValue(latest)
  }
  expect((await downloadCurrentMarkdown(page)).text).toBe(latest)
})

test("long and malformed Markdown stays contained and code remains keyboard scrollable", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 360 })
  await openApp(page)
  const source = `# Readable material\n\n[broken](\n\n<https://safe-preview.test/${"a".repeat(1024)}>\n\n\`\`\`text\n${"code_".repeat(400)}\n\`\`\`\n\nEnd of note\n`
  const editor = page.getByRole("textbox", { name: "Text" })
  await editor.fill(source)
  await page.getByRole("tab", { name: "Preview", exact: true }).click()
  const preview = page.getByRole("region", { name: "Markdown preview" })
  await expect(preview.getByRole("heading", { name: "Readable material" })).toBeVisible()
  await expect(preview).toContainText("[broken](")
  expect(await preview.evaluate(element => ({ width: element.clientWidth, scrollWidth: element.scrollWidth, bodyWidth: document.body.scrollWidth })))
    .toEqual({ width: 320, scrollWidth: 320, bodyWidth: 320 })
  const code = preview.locator("pre").filter({ has: page.locator('code[data-loomark-code-info="text"]') })
  await preview.getByRole("link").focus()
  await page.keyboard.press("Tab")
  await expect(code).toBeFocused()
  await code.press("ArrowRight")
  await expect.poll(() => code.evaluate(element => element.scrollLeft)).toBeGreaterThan(0)
  await code.press("Tab")
  await expect(code).not.toBeFocused()
  await page.getByRole("tab", { name: "Text", exact: true }).click()
  await expect(editor).toHaveValue(source)
  expect((await downloadCurrentMarkdown(page)).text).toBe(source)
})

test("Preview keeps incomplete Markdown literal without parser chrome", async ({ page }) => {
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("𐐀[unclosed\n")
  await page.getByRole("tab", { name: "Preview" }).click()

  const preview = page.getByRole("region", { name: "Markdown preview" })
  await expect(preview).toContainText("𐐀[unclosed")
  await expect(preview).not.toContainText("Recovered Markdown")
  await expect(preview).not.toContainText("Raw Markdown")
  await expect(preview.locator('[data-loomark-preview-fallback]')).toHaveCount(0)
  await expect(preview.locator('[data-loomark-preview-diagnostic]')).toHaveCount(0)
  await expect(preview.locator("p > div")).toHaveCount(0)

  await page.getByRole("tab", { name: "Text" }).click()
  await text.fill("[text](\n")
  await page.getByRole("tab", { name: "Preview" }).click()
  await expect(preview).toContainText("[text](")
  await expect(preview).not.toContainText("Diagnostic:")
})

test("Preview preserves list markers and code readability across viewport sizes", async ({ page }) => {
  await openApp(page)
  await openDocuments(page)
  await page.getByRole("button", {
    name: "Create Markdown guide example document",
  }).click()
  await page.getByRole("tab", { name: "Preview" }).click()
  const preview = page.getByRole("region", { name: "Markdown preview" })
  for (const width of [640, 1280]) {
    await page.setViewportSize({ width, height: 700 })
    for (const list of ["ul", "ol"]) {
      const rendered = preview.locator(list).first()
      await expect(rendered).toBeVisible()
      expect(await rendered.evaluate(element => getComputedStyle(element).listStyleType)).not.toBe("none")
    }
    await expect(preview.locator("pre code").first()).toBeVisible()
    // Code styling must not add Markdown delimiters to the rendered text.
    expect(await preview.locator("p code").first().evaluate(element => (
      getComputedStyle(element, "::before").content + getComputedStyle(element, "::after").content
    ))).not.toContain("`")
    expect(await preview.evaluate(element => element.scrollWidth <= element.clientWidth)).toBe(true)
  }
})

test("RUI mode tabs activate with roving keyboard focus", async ({ page }) => {
  await openApp(page)

  const textTab = page.getByRole("tab", { name: "Text" })
  const previewTab = page.getByRole("tab", { name: "Preview" })
  const splitTab = page.getByRole("tab", { name: "Split" })
  const editorPanel = page.locator("#loomark-editor-panel")
  const preview = page.getByRole("region", { name: "Markdown preview" })

  await expect(textTab).toHaveAttribute("aria-selected", "true")
  await expect(editorPanel).toHaveAttribute("aria-labelledby", "loomark-mode-text")
  await textTab.focus()

  await page.keyboard.press("ArrowRight")
  await expect(splitTab).toBeFocused()
  await expect(splitTab).toHaveAttribute("aria-selected", "true")
  await expect(editorPanel).toHaveAttribute(
    "aria-labelledby",
    "loomark-mode-split",
  )
  await expect(preview).toBeVisible()

  await page.keyboard.press("ArrowRight")
  await expect(previewTab).toBeFocused()
  await expect(previewTab).toHaveAttribute("aria-selected", "true")
  await expect(editorPanel).toHaveAttribute("aria-labelledby", "loomark-mode-preview")
  await expect(page.getByRole("textbox", { name: "Text" })).toBeHidden()
  await expect(preview).toBeVisible()

  await page.keyboard.press("ArrowLeft")
  await expect(splitTab).toBeFocused()
  await expect(splitTab).toHaveAttribute("aria-selected", "true")
})

test("Split resizes by keyboard and pointer without losing writing across orientation", async ({ page }) => {
  await page.setViewportSize({ width: 900, height: 700 })
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  const content = "# Resizable writing\n"
  await text.fill(content)
  await text.evaluate(element => (element as HTMLTextAreaElement).setSelectionRange(2, 7, "backward"))
  await page.getByRole("tab", { name: "Split" }).click()
  const preview = page.getByRole("region", { name: "Markdown preview" })
  await expect(preview).toBeVisible()
  const separator = page.getByRole("separator")
  const resize = page.getByRole("slider", { name: "Resize editor and preview" })
  await expect(separator).toHaveAttribute("aria-orientation", "vertical")
  const originalWidth = await text.evaluate(element => element.getBoundingClientRect().width)
  await resize.focus()
  await resize.press("ArrowRight")
  await expect.poll(() => text.evaluate(element => element.getBoundingClientRect().width)).toBeGreaterThan(originalWidth)
  const keyboardWidth = await text.evaluate(element => element.getBoundingClientRect().width)

  const groupBox = await page.locator("#loomark-editor-panels").boundingBox()
  const resizeBox = await resize.boundingBox()
  if (!groupBox || !resizeBox) throw new Error("Split resize geometry missing")
  await page.mouse.move(resizeBox.x + resizeBox.width / 2, resizeBox.y + resizeBox.height / 2)
  await page.mouse.down()
  await page.mouse.move(groupBox.x + groupBox.width * 0.9, groupBox.y + groupBox.height / 2)
  await page.mouse.up()
  await expect.poll(() => text.evaluate(element => element.getBoundingClientRect().width)).toBeGreaterThan(keyboardWidth)
  await expect(preview).toBeVisible()

  await page.setViewportSize({ width: 640, height: 700 })
  await expect(separator).toHaveAttribute("aria-orientation", "horizontal")
  const originalHeight = await text.evaluate(element => element.getBoundingClientRect().height)
  await resize.focus()
  await resize.press("ArrowDown")
  await expect.poll(() => text.evaluate(element => element.getBoundingClientRect().height)).toBeGreaterThan(originalHeight)
  await expect(text).toHaveValue(content)
  expect(await text.evaluate(element => {
    const area = element as HTMLTextAreaElement
    return [area.selectionStart, area.selectionEnd, area.selectionDirection]
  })).toEqual([2, 7, "backward"])
})

test("Examples create and open new Documents, preserve existing Documents, and close the sidebar", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 })
  await openApp(page)

  const text = page.getByRole("textbox", { name: "Text" })
  const toggle = page.getByRole("button", { name: "Toggle documents" })
  const sidebar = page.locator("#loomark-document-sidebar")
  await text.fill("# Work in progress\n")
  await expect.poll(async () => (await readStoredDocuments(page)).map(document => document.text))
    .toEqual(["# Work in progress\n"])
  const [existing] = await readStoredDocuments(page)
  const examples = page.getByRole("toolbar", { name: "Example documents" })
  const cases = [
    ["Create welcome example document", "# Welcome to Loomark\n"],
    ["Create Markdown guide example document", "# A Writer's Guide to Markdown\n"],
    ["Create journal example document", "# Morning Pages\n"],
  ] as const

  for (const [index, [name, firstLine]] of cases.entries()) {
    await toggle.click()
    await examples.getByRole("button", { name }).click()
    await expect(sidebar).toHaveAttribute("aria-hidden", "true")
    await expect.poll(async () => (await text.inputValue()).startsWith(firstLine))
      .toBe(true)
    await expect.poll(() => readingPosition(text)).toEqual({ caret: 0, scrollTop: 0, scrollable: true })
    await expect.poll(() => readStoredDocuments(page)).toHaveLength(index + 2)
  }

  const documents = await readStoredDocuments(page)
  expect(documents).toContainEqual(existing)
  expect(new Set(documents.map(document => document.document_id)).size).toBe(cases.length + 1)
})

test("Split catches up when Preview finishes after Text has scrolled", async ({ page }) => {
  await page.setViewportSize({ width: 900, height: 700 })
  await page.addInitScript(installScrollFractions)
  await openApp(page)
  const source = Array.from({ length: 80 }, (_, index) => (
    `## Section ${index}\n\nParagraph ${index} with enough text for both panes.`
  )).join("\n\n")
  await page.getByRole("textbox", { name: "Text" }).fill(source)
  await page.evaluate(() => {
    const state = window as typeof window & { __releasePreviewPreparation?: () => void }
    const originalSetTimeout = window.setTimeout.bind(window)
    window.setTimeout = ((handler: TimerHandler, delay?: number, ...args: any[]) => {
      if (!state.__releasePreviewPreparation && delay === 0 &&
        document.querySelector("#loomark-preview-scroll [role=status]")?.textContent ===
          "Preparing preview…" && typeof handler === "function") {
        const timer = originalSetTimeout(() => {}, 30_000)
        state.__releasePreviewPreparation = () => {
          window.clearTimeout(timer)
          window.setTimeout = originalSetTimeout
          handler(...args)
        }
        return timer
      }
      return originalSetTimeout(handler, delay, ...args)
    }) as typeof window.setTimeout
  })
  await page.getByRole("tab", { name: "Split" }).click()
  await expect.poll(() => page.evaluate(() => !!(
    window as typeof window & { __releasePreviewPreparation?: () => void }
  ).__releasePreviewPreparation)).toBe(true)
  await page.locator("#loomark-text").evaluate(element => {
    element.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
    window.scrollToFraction(element, 0.72)
  })
  await page.evaluate(() => new Promise<void>(resolve => {
    requestAnimationFrame(() => requestAnimationFrame(() => resolve()))
  }))
  const before = await page.locator("#loomark-preview-scroll").evaluate(element => (
    element.scrollHeight - element.clientHeight
  ))
  expect(before).toBe(0)
  await page.evaluate(() => (
    window as typeof window & { __releasePreviewPreparation?: () => void }
  ).__releasePreviewPreparation!())
  await expect(page.getByRole("heading", { name: "Section 79" })).toBeVisible()
  await expect.poll(() => page.locator("#loomark-preview-scroll").evaluate(element => (
    window.scrollFraction(element)
  ))).toBeGreaterThan(0.67)
  const aligned = await page.evaluate(() => {
    const text = document.getElementById("loomark-text")!
    const preview = document.getElementById("loomark-preview-scroll")!
    return {
      source: window.scrollFraction(text),
      target: window.scrollFraction(preview),
    }
  })
  expect(aligned.source).toBeGreaterThan(0.67)
  expect(aligned.source).toBeLessThan(0.77)
  expect(Math.abs(aligned.source - aligned.target)).toBeLessThan(0.02)
})

test("Split synchronizes Text and Preview scrolling in both directions", async ({ page }) => {
  await page.setViewportSize({ width: 900, height: 700 })
  await page.addInitScript(installScrollFractions)
  await openApp(page)

  const source = Array.from({ length: 80 }, (_, index) => (
    `## Section ${index}\n\nParagraph ${index} with enough text for both panes.`
  )).join("\n\n")
  const text = page.getByRole("textbox", { name: "Text" })
  const preview = page.getByRole("region", { name: "Markdown preview" })
  await text.fill(source)
  await page.getByRole("tab", { name: "Split" }).click()
  await expect(preview.getByRole("heading", { name: "Section 79" })).toBeVisible()

  const assertSynchronizedScroll = async (checkWidth = false) => {
    const metrics = await page.evaluate(() => {
      const textarea = document.getElementById("loomark-text") as HTMLTextAreaElement
      const previewScroll = document.getElementById("loomark-preview-scroll") as HTMLElement
      return {
        text: {
          clientHeight: textarea.clientHeight,
          scrollHeight: textarea.scrollHeight,
        },
        preview: {
          clientHeight: previewScroll.clientHeight,
          scrollHeight: previewScroll.scrollHeight,
        },
      }
    })
    expect(metrics.text.scrollHeight).toBeGreaterThan(metrics.text.clientHeight)
    expect(metrics.preview.scrollHeight).toBeGreaterThan(metrics.preview.clientHeight)
    if (checkWidth) {
      await expect.poll(() => page.evaluate(() => Math.abs(
        document.getElementById("loomark-text")!.getBoundingClientRect().right -
        document.getElementById("loomark-text-pane")!.getBoundingClientRect().right,
      ))).toBeLessThanOrEqual(1)
    }

    const scrollTo = async (id: string, fraction: number) => {
      await page.locator(`#${id}`).evaluate((element, fraction) => {
        window.scrollToFraction(element, fraction)
      }, fraction)
    }
    const expectFraction = async (id: string, fraction: number) => {
      await expect.poll(() => page.locator(`#${id}`).evaluate(element => (
        window.scrollFraction(element)
      ))).toBeGreaterThan(fraction - 0.05)
      await expect.poll(() => page.locator(`#${id}`).evaluate(element => (
        window.scrollFraction(element)
      ))).toBeLessThan(fraction + 0.05)
    }
    await page.locator("#loomark-text").evaluate(element => {
      element.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
    })
    await scrollTo("loomark-text", 0.7)
    await expectFraction("loomark-text", 0.7)
    await expectFraction("loomark-preview-scroll", 0.7)
    const expectAligned = async () => {
      await expect.poll(() => page.evaluate(() => {
        const text = document.getElementById("loomark-text")!
        const preview = document.getElementById("loomark-preview-scroll")!
        return Math.abs(
          window.scrollFraction(text) -
          window.scrollFraction(preview),
        )
      })).toBeLessThan(0.02)
    }
    await expectAligned()
    if (checkWidth) {
      await page.locator("#loomark-preview-scroll").hover()
      await page.mouse.wheel(0, -450)
      await expect.poll(() => page.locator("#loomark-preview-scroll").evaluate(element => (
        window.scrollFraction(element)
      ))).toBeLessThan(0.7)
      await expectAligned()
      await page.locator("#loomark-text").hover()
      await page.mouse.wheel(0, 450)
      await expectAligned()
    }
    await page.locator("#loomark-preview-scroll").evaluate(element => {
      element.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
    })
    await scrollTo("loomark-preview-scroll", 0.2)
    await expectFraction("loomark-text", 0.2)
    await expectAligned()
    await page.locator("#loomark-text").evaluate(element => {
      element.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
    })
    await scrollTo("loomark-text", 1)
    await expectFraction("loomark-preview-scroll", 1)
    await expectAligned()

    // A newer Text movement during Preview's echo must not be rolled back.
    await page.evaluate(() => {
      const text = document.getElementById("loomark-text")!
      const preview = document.getElementById("loomark-preview-scroll")!
      const onScroll = (event: Event) => {
        if (event.target !== preview) return
        window.removeEventListener("scroll", onScroll, true)
        window.scrollToFraction(text, 0.8)
      }
      window.addEventListener("scroll", onScroll, true)
      window.scrollToFraction(text, 0.35)
    })
    await expectFraction("loomark-text", 0.8)
    await expectFraction("loomark-preview-scroll", 0.8)

    // A queued Preview→Text write must not survive a change of scroll owner.
    await page.locator("#loomark-preview-scroll").evaluate(element => {
      element.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
    })
    await page.evaluate(() => {
      const preview = document.getElementById("loomark-preview-scroll")!
      window.scrollToFraction(preview, 0.3)
      preview.dispatchEvent(new Event("scroll"))
      const text = document.getElementById("loomark-text")!
      text.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
      window.scrollToFraction(text, 0.9)
    })
    await expectFraction("loomark-text", 0.9)
    await expectFraction("loomark-preview-scroll", 0.9)
  }

  await assertSynchronizedScroll(true)
  await page.setViewportSize({ width: 640, height: 700 })
  await expect(page.getByRole("separator")).toHaveAttribute(
    "aria-orientation",
    "horizontal",
  )
  await page.evaluate(() => new Promise<void>(resolve => {
    requestAnimationFrame(() => requestAnimationFrame(() => requestAnimationFrame(() => resolve())))
  }))
  await page.locator("#loomark-text").evaluate(element => {
    element.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
  })
  await assertSynchronizedScroll()

  await page.setViewportSize({ width: 900, height: 700 })
  await expect(page.getByRole("separator")).toHaveAttribute("aria-orientation", "vertical")
  await page.getByRole("tab", { name: "Text" }).click()
  await page.getByRole("tab", { name: "Split" }).click()
  await page.locator("#loomark-text").evaluate(() => new Promise(resolve => requestAnimationFrame(resolve)))
  await assertSynchronizedScroll()
})

test("Split preserves reading-position synchronization across document and mode changes", async ({ page }) => {
  await page.setViewportSize({ width: 900, height: 700 })
  await page.addInitScript(installScrollFractions)
  await openApp(page)
  await waitForRepositoryOpen(page)
  const source = Array.from({ length: 80 }, (_, index) => (
    `## Section ${index}\n\nParagraph ${index} with enough text for both panes.`
  )).join("\n\n")
  const documentA = { document_id: fixtureDocumentId("scroll-a"), text: source.replaceAll("Section", "Alpha") }
  const documentB = { document_id: fixtureDocumentId("scroll-b"), text: source.replaceAll("Section", "Beta") }
  await replaceStoreRecords(page, [
    { key: documentA.document_id, value: encodeStoredDocument(documentA) },
    { key: documentB.document_id, value: encodeStoredDocument(documentB) },
  ])
  await reloadIntoFirstCard(page)
  const text = page.getByRole("textbox", { name: "Text" })
  const preview = page.getByRole("region", { name: "Markdown preview" })
  const documents = page.getByRole("complementary", { name: "Documents" })
  await expect(text).toHaveValue(documentA.text)
  await openDocuments(page)
  await page.getByRole("tab", { name: "Split" }).click()
  await expect(preview.getByRole("heading", { name: "Alpha 79" })).toBeVisible()

  await documents.getByRole("button", { name: "Beta 0", exact: true }).click()
  await expect(text).toHaveValue(documentB.text)
  await expect(preview.getByRole("heading", { name: "Beta 79" })).toBeVisible()

  const positions = () => page.evaluate(() => {
    const text = document.getElementById("loomark-text")!
    const preview = document.getElementById("loomark-preview-scroll")!
    return {
      text: window.scrollFraction(text),
      preview: window.scrollFraction(preview),
    }
  })
  const verify = async (sourceId: string, fraction: number) => {
    await page.locator(`#${sourceId}`).evaluate((element, fraction) => {
      element.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
      window.scrollToFraction(element, fraction)
    }, fraction)
    await expect.poll(async () => {
      const position = await positions()
      return Math.abs(position.text - fraction) < 0.02 &&
        Math.abs(position.preview - fraction) < 0.02
    }).toBe(true)
    await page.evaluate(() => new Promise<void>(resolve => {
      requestAnimationFrame(() => requestAnimationFrame(() => requestAnimationFrame(() => resolve())))
    }))
    const position = await positions()
    expect(Math.abs(position.text - fraction)).toBeLessThan(0.02)
    expect(Math.abs(position.preview - fraction)).toBeLessThan(0.02)
  }
  await verify("loomark-text", 0.65)
  await verify("loomark-preview-scroll", 0.25)
  await page.evaluate(() => {
    const other = document.createElement("div")
    other.id = "unrelated-scroll"
    other.style.cssText = "height:10px;overflow:auto"
    other.innerHTML = '<div style="height:100px"></div>'
    document.body.append(other)
    other.scrollTop = 50
  })
  await page.evaluate(() => new Promise<void>(resolve => {
    requestAnimationFrame(() => requestAnimationFrame(() => resolve()))
  }))
  const unchanged = await positions()
  expect(Math.abs(unchanged.text - 0.25)).toBeLessThan(0.02)
  expect(Math.abs(unchanged.preview - 0.25)).toBeLessThan(0.02)
  await page.getByRole("tab", { name: "Text" }).click()
  await page.getByRole("tab", { name: "Preview" }).click()
  await page.getByRole("tab", { name: "Split" }).click()
  await expect(text).toBeVisible()
  await expect(preview).toBeVisible()
  await verify("loomark-text", 0.55)
})

// Sections differ in height between the panes: Preview headings and code
// blocks are taller than their source lines. Every line fits without wrapping.
const unevenSections = Array.from({ length: 60 }, (_, index) => [
  `## Section ${index}`,
  "",
  index % 3 === 0
    ? ["```", ...Array.from({ length: index % 7 + 1 }, (_, line) => `code ${index}.${line}`), "```"].join("\n")
    : `Paragraph ${index}.`,
].join("\n")).join("\n\n")

const readingGeometry = (page: Page) => page.evaluate(() => {
  const area = document.getElementById("loomark-text") as HTMLTextAreaElement
  const scroll = document.getElementById("loomark-preview-scroll")!
  const content = scroll.querySelector<HTMLElement>(".rmd-preview-content")
  const style = getComputedStyle(area)
  const lineHeight = Number.parseFloat(style.lineHeight)
  const areaTop = area.getBoundingClientRect().top + area.clientTop
  const lineTop = (offset: number) =>
    areaTop + Number.parseFloat(style.paddingTop) +
    (area.value.slice(0, offset).split("\n").length - 1) * lineHeight - area.scrollTop
  const headings = content
    ? [...content.querySelectorAll("h2")].map(heading => [heading.textContent!, heading.getBoundingClientRect().top] as const)
    : []
  return {
    textTop: area.clientHeight > 0 ? areaTop + Number.parseFloat(style.paddingTop) : null,
    previewTop: content && scroll.clientHeight > 0
      ? scroll.getBoundingClientRect().top + Number.parseFloat(getComputedStyle(content).paddingTop)
      : null,
    caret: area.clientHeight > 0 ? lineTop(area.selectionEnd) : null,
    text: Object.fromEntries([...area.value.matchAll(/^## (Section \d+)$/gm)].map(match => [match[1], lineTop(match.index!)])),
    preview: Object.fromEntries(headings),
  }
})

for (const destination of ["Split", "Text"] as const) {
  test(`stale Preview positions stay bounded after deletion in ${destination}`, async ({ page }) => {
    const errors: string[] = []
    page.on("pageerror", error => errors.push(error.message))
    await page.setViewportSize({ width: 900, height: 700 })
    await openApp(page)
    const text = page.getByRole("textbox", { name: "Text" })
    await text.fill(unevenSections)
    await page.getByRole("tab", { name: "Split" }).click()
    await expect(page.getByRole("heading", { name: "Section 59", exact: true })).toBeVisible()
    // Hold the preview's 24ms quiet-period refresh, leaving its old source
    // ranges intact while the textarea and app state accept the deletion.
    await page.evaluate(() => {
      const original = window.setTimeout.bind(window)
      window.setTimeout = ((handler: TimerHandler, delay?: number, ...args: any[]) =>
        original(handler, delay === 24 ? 60_000 : delay, ...args)
      ) as typeof window.setTimeout
    })
    const shortened = unevenSections.slice(0, unevenSections.indexOf("## Section 10\n")).trimEnd()
    await text.fill(shortened)
    await expect(text).toHaveValue(shortened)
    await expect(page.getByRole("heading", { name: "Section 59", exact: true })).toBeVisible()
    await text.evaluate(element => { element.scrollTop = 0 })
    if (destination === "Text") {
      await page.getByRole("tab", { name: "Preview", exact: true }).click()
      // Rendering waits for the next frame; scrolling before it measures the
      // Split-width Preview that full-width Preview then reflows.
      await expect(text).toBeHidden()
    }
    await page.locator("#loomark-preview-scroll").evaluate(element => {
      element.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
      const heading = [...element.querySelectorAll("h2")].find(node => node.textContent === "Section 40")!
      element.scrollTop += heading.getBoundingClientRect().top - element.getBoundingClientRect().top - 80
      element.dispatchEvent(new Event("scroll"))
    })
    const oldPosition = await readingGeometry(page)
    const depth = oldPosition.preview["Section 40"] - oldPosition.previewTop!
    if (destination === "Text") await page.getByRole("tab", { name: "Text", exact: true }).click()
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
    expect(errors).toEqual([])
    // The extra bottom padding permits EOF to retain the old reading depth,
    // rather than forcing the textarea to its absolute scroll limit.
    await expect.poll(() => text.evaluate((element, depth) => {
      const area = element as HTMLTextAreaElement
      const lineHeight = Number.parseFloat(getComputedStyle(area).lineHeight)
      return Math.abs((area.value.split("\n").length - 1) * lineHeight - area.scrollTop - depth)
    }, depth)).toBeLessThan(2)
    await expect(text).toHaveValue(shortened)
    expect(errors).toEqual([])
  })
}

test("mode changes keep the paragraph being read at the same height", async ({ page }) => {
  await page.setViewportSize({ width: 900, height: 700 })
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill(unevenSections)
  const scrollTextTo = (marker: string, top: number) => text.evaluate((element, { marker, top }) => {
    const area = element as HTMLTextAreaElement
    const line = area.value.slice(0, area.value.indexOf(`## ${marker}\n`)).split("\n").length - 1
    const style = getComputedStyle(area)
    area.scrollTop = area.getBoundingClientRect().top + area.clientTop + Number.parseFloat(style.paddingTop) +
      line * Number.parseFloat(style.lineHeight) - top
  }, { marker, top })
  const near = (actual: number | null | undefined, expected: number) =>
    actual != null && Math.abs(actual - expected) < 2

  // A readable caret keeps its paragraph in place in each mode.
  await text.evaluate(element => {
    const area = element as HTMLTextAreaElement
    const offset = area.value.indexOf("## Section 30\n")
    area.setSelectionRange(offset, offset)
  })
  await scrollTextTo("Section 30", 300)
  await page.getByRole("tab", { name: "Preview" }).click()
  await expect.poll(async () => near((await readingGeometry(page)).preview["Section 30"], 300)).toBe(true)
  await page.getByRole("tab", { name: "Text" }).click()
  await expect.poll(async () => near((await readingGeometry(page)).caret, 300)).toBe(true)

  // An off-screen caret leaves the text at the top of the readable area in place.
  await text.evaluate(element => (element as HTMLTextAreaElement).setSelectionRange(0, 0))
  const { textTop } = await readingGeometry(page)
  await scrollTextTo("Section 44", textTop! + 10)
  await page.getByRole("tab", { name: "Preview" }).click()
  await expect.poll(async () => near((await readingGeometry(page)).preview["Section 44"], textTop! + 10)).toBe(true)
  await page.getByRole("tab", { name: "Split" }).click()
  await expect.poll(async () => near((await readingGeometry(page)).preview["Section 44"], textTop! + 10)).toBe(true)
  // Switching again before reading on keeps the first position instead of
  // accumulating each pane's rounding.
  for (const mode of ["Preview", "Split", "Preview", "Text"]) {
    await page.getByRole("tab", { name: mode, exact: true }).click()
  }
  await expect.poll(async () => near((await readingGeometry(page)).text["Section 44"], textTop! + 10)).toBe(true)
})

test("engaging a pane releases the held reading position at once", async ({ page }) => {
  await page.setViewportSize({ width: 900, height: 700 })
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill(unevenSections)
  // The caret is at the end, so the text at the top is held.
  await text.evaluate(element => { element.scrollTop = 1000 })
  await page.getByRole("tab", { name: "Split" }).click()
  await expect(page.getByRole("heading", { name: "Section 59" })).toBeAttached()
  // A face that arrives right after the reader scrolls must not pull the text
  // back to the anchor the scroll released.
  const kept = await text.evaluate(async element => {
    const area = element as HTMLTextAreaElement
    area.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
    await Promise.resolve()
    area.scrollTop = 0
    document.fonts.dispatchEvent(new Event("loading"))
    await document.fonts.ready
    return area.scrollTop
  })
  expect(kept).toBe(0)
})

test("an element inserted into Preview leaves Split without measurements, not broken", async ({ page }) => {
  const errors: Error[] = []
  page.on("pageerror", error => errors.push(error))
  await page.setViewportSize({ width: 900, height: 700 })
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill(unevenSections)
  await page.getByRole("tab", { name: "Split" }).click()
  await expect(page.getByRole("heading", { name: "Section 59" })).toBeAttached()
  // As a browser extension might.
  await page.locator("#loomark-preview-scroll .rmd-preview-content").evaluate(content => {
    content.prepend(document.createElement("div"))
  })
  await text.evaluate(element => {
    element.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
    element.scrollTop = 1000
  })
  await page.getByRole("tab", { name: "Preview" }).click()
  await page.getByRole("tab", { name: "Text" }).click()
  await expect(text).toBeVisible()
  expect(errors).toEqual([])
})

test("Split shows the text at the top of the pane being read at the same depth in the other", async ({ page }) => {
  for (const [visit, width] of [900, 640].entries()) {
    await page.setViewportSize({ width, height: 700 })
    await openApp(page)
    await openEditor(page)
    await page.getByRole("textbox", { name: "Text" }).fill(unevenSections)
    await page.getByRole("tab", { name: "Split" }).click()
    await expect(page.getByRole("heading", { name: "Section 59" })).toBeVisible()
    for (const [reading, marker, depth] of [
      ["text", "Section 20", 10], ["text", "Section 45", 10],
      ["preview", "Section 33", 4], ["preview", "Section 8", 4],
    ] as const) {
      await page.evaluate(({ reading, marker, depth }) => {
        const area = document.getElementById("loomark-text") as HTMLTextAreaElement
        const scroll = document.getElementById("loomark-preview-scroll")!
        const element = reading === "text" ? area : scroll
        element.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
        if (reading === "text") {
          const style = getComputedStyle(area)
          const line = area.value.slice(0, area.value.indexOf(`## ${marker}\n`)).split("\n").length - 1
          area.scrollTop = line * Number.parseFloat(style.lineHeight) - depth
        } else {
          const content = scroll.querySelector<HTMLElement>(".rmd-preview-content")!
          const heading = [...content.querySelectorAll("h2")].find(heading => heading.textContent === marker)!
          const top = scroll.getBoundingClientRect().top + Number.parseFloat(getComputedStyle(content).paddingTop)
          scroll.scrollTop += heading.getBoundingClientRect().top - top - depth
        }
      }, { reading, marker, depth })
      await expect.poll(async () => {
        const geometry = await readingGeometry(page)
        return [geometry.text[marker] - geometry.textTop!, geometry.preview[marker] - geometry.previewTop!]
          .every(actual => Math.abs(actual - depth) < 2)
      }, { message: `${marker} read in ${reading} at ${width} px` }).toBe(true)
    }

    // Reading to the end shows the end of the other pane too.
    await page.locator("#loomark-preview-scroll").evaluate(element => {
      element.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
      element.scrollTop = element.scrollHeight
    })
    await expect.poll(() => page.locator("#loomark-text").evaluate(element => (
      element.scrollHeight - element.clientHeight - element.scrollTop
    ))).toBeLessThan(1)
  }
})

test("Split follows wrapped text in a pane of fractional width", async ({ page }) => {
  // Long paragraphs give many lines that only just fit or just wrap.
  const words = "lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor incididunt ut labore".split(" ")
  let seed = 1
  const word = () => words[(seed = seed * 16807 % 2147483647) % words.length]
  const wrapped = Array.from({ length: 300 }, (_, index) => [
    `## Section ${index}`,
    "",
    Array.from({ length: 20 + index % 50 }, word).join(" "),
  ].join("\n")).join("\n\n")
  await page.setViewportSize({ width: 901, height: 700 })
  await openApp(page)
  await page.getByRole("textbox", { name: "Text" }).fill(wrapped)
  await page.getByRole("tab", { name: "Split" }).click()
  await expect(page.getByRole("heading", { name: "Section 299" })).toBeVisible()
  const marker = "Section 280"
  const fractional = await page.evaluate(marker => {
    const area = document.getElementById("loomark-text") as HTMLTextAreaElement
    const width = area.getBoundingClientRect().width
    // A clone of the textarea itself lays out the text before the marker.
    const clone = area.cloneNode() as HTMLTextAreaElement
    clone.removeAttribute("id")
    Object.assign(clone.style, { position: "absolute", top: "0", left: "0", width: `${width}px`, height: "0", visibility: "hidden" })
    area.after(clone)
    const height = (value: string) => {
      clone.value = value
      return clone.scrollHeight
    }
    const linesAbove = height(area.value.slice(0, area.value.indexOf(`## ${marker}\n`))) - height("")
    clone.remove()
    area.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }))
    area.scrollTop = linesAbove - 10
    return width % 1 !== 0
  }, marker)
  expect(fractional).toBe(true)
  // Whole-pixel scroll heights and sub-pixel line rounding blur the expected
  // depth by a few pixels; a wrapping mismatch moves it by whole lines.
  await expect.poll(async () => {
    const geometry = await readingGeometry(page)
    return Math.abs(geometry.preview[marker] - geometry.previewTop! - 10) < 4
  }).toBe(true)
})

test("document names follow committed edits across reflow and IME composition", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const seed = (await readStoredDocument(page))!
  await openDocuments(page)
  const documents = page.getByRole("complementary", { name: "Documents" })
  const text = page.getByRole("textbox", { name: "Text" })

  await text.fill("# First\n")
  await page.setViewportSize({ width: 900, height: 700 })
  await expect(documents.getByRole("button", { name: "First", exact: true })).toBeVisible()
  await text.fill("# Replaced\n")
  await expect(documents.getByRole("button", { name: "Replaced", exact: true })).toBeVisible()
  await page.clock.install()
  await page.clock.pauseAt(new Date(Date.now() + 1_000))
  await text.evaluate(element => {
    const textarea = element as HTMLTextAreaElement
    textarea.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true }))
    textarea.value = "# Composing\n"
    textarea.dispatchEvent(new InputEvent("input", {
      bubbles: true, composed: true, data: "# Composing\n", inputType: "insertCompositionText",
    }))
  })
  // Advance beyond background work without asserting its timer implementation.
  await page.clock.runFor(1_000)
  await expect(documents.getByRole("button", { name: "Replaced", exact: true })).toBeVisible()
  await text.evaluate(element => {
    const textarea = element as HTMLTextAreaElement
    textarea.value = "# Committed\n"
    textarea.dispatchEvent(new CompositionEvent("compositionend", { bubbles: true, data: textarea.value }))
    textarea.dispatchEvent(new InputEvent("input", {
      bubbles: true, composed: true, data: textarea.value, inputType: "insertText",
    }))
  })
  await page.clock.runFor(1_000)
  await expect(documents.getByRole("button", { name: "Committed", exact: true })).toBeVisible()
  await expectStoredDocument(page, { document_id: seed.document_id, text: "# Committed\n" })
})

test("quiet Autosave restores exact Saved text after reload", async ({ page }) => {
  const savedText = "# Saved locally\n\nExact text.\n"
  await openApp(page)
  await waitForRepositoryOpen(page)

  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill(savedText)
  await expect(text).toHaveValue(savedText)
  await expect.poll(() => readStoredDocument(page)).toEqual({
    document_id: expect.any(String),
    text: savedText,
  })

  const saved = await readStoredDocument(page)
  expect(saved?.document_id).not.toBe("")
  await page.reload()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(savedText)
  expect((await readStoredDocument(page))?.document_id).toBe(saved?.document_id)
})

test("exact acknowledged revert avoids a redundant Source write", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe("# Untitled\n")
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")
  await page.evaluate(installDocumentPutLog, baseline.document_id)

  const text = page.getByRole("textbox", { name: "Text" })
  await text.evaluate(element => {
    const textarea = element as HTMLTextAreaElement
    for (const value of ["# Draft\n", "# Untitled\n"]) {
      textarea.value = value
      textarea.dispatchEvent(new InputEvent("input", {
        bubbles: true,
        composed: true,
        data: value,
        inputType: "insertText",
      }))
    }
  })

  await expect(page.locator("#loomark-editor").getByRole("button", { name: "New document" })).toBeEnabled()
  await page.waitForTimeout(2_250)
  expect(await readDocumentPutLog(page)).toEqual([])
  expect((await readStoredDocument(page))?.text).toBe("# Untitled\n")
  await expectStoredDocument(page, baseline)
})

test("equal-text ABA still saves the latest exact text", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe("# Untitled\n")
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")
  await page.evaluate(installDocumentPutLog, baseline.document_id)

  const text = page.getByRole("textbox", { name: "Text" })
  const finalInputAt = await text.evaluate(async element => {
    const textarea = element as HTMLTextAreaElement
    const values = ["# B\n", "# C\n", "# B\n"]
    let finalInputAt = 0
    for (const [index, value] of values.entries()) {
      textarea.value = value
      finalInputAt = performance.now()
      textarea.dispatchEvent(new InputEvent("input", {
        bubbles: true,
        composed: true,
        data: value,
        inputType: "insertText",
      }))
      if (index < values.length - 1) {
        await new Promise(resolve => setTimeout(resolve, 100))
      }
    }
    return finalInputAt
  })

  await page.waitForTimeout(150)
  expect(await readDocumentPutLog(page)).toEqual([])
  await expect.poll(() => readDocumentPutLog(page)).toHaveLength(1)
  const [put] = await readDocumentPutLog(page)
  expect(put.at - finalInputAt).toBeGreaterThanOrEqual(250)
})

test("large input during an active save coalesces to the latest text", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")
  const largeText = `# Large\n${"x".repeat(1024 * 1024)}`
  await replaceStoreRecords(page, [
    {
      key: baseline.document_id,
      value: encodeStoredDocument({ ...baseline, text: largeText }),
    },
  ])
  await page.reload()
  const text = page.getByRole("textbox", { name: "Text" })
  await expect(text).toHaveValue(largeText)
  await page.evaluate(
    installDelayedDocumentCommit,
    baseline.document_id,
  )

  const finalText = await text.evaluate(async element => {
    const textarea = element as HTMLTextAreaElement
    const state = globalThis as typeof globalThis & {
      __loomarkDelayedCommitActive?: boolean
    }
    const append = (value: string) => {
      textarea.value += value
      textarea.dispatchEvent(new InputEvent("input", {
        bubbles: true,
        composed: true,
        data: value,
        inputType: "insertText",
      }))
    }

    append("a")
    const deadline = performance.now() + 2_000
    while (!state.__loomarkDelayedCommitActive) {
      if (performance.now() >= deadline) throw new Error("save did not start")
      await new Promise(resolve => setTimeout(resolve, 10))
    }
    append("b")
    return textarea.value
  })

  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe(finalText)
  const overlap = await page.evaluate(() => {
    const state = globalThis as typeof globalThis & {
      __loomarkDelayedCommitInputs?: number
      __loomarkDelayedCommitPuts?: PutObservation[]
    }
    return {
      inputs: state.__loomarkDelayedCommitInputs ?? 0,
      puts: state.__loomarkDelayedCommitPuts ?? [],
    }
  })
  expect(overlap.inputs).toBe(1)
  expect(overlap.puts.map(put => decodeDocumentRecord(put.value)?.text))
    .toEqual([`${largeText}a`, finalText])
})

test("hidden visibility saves an inactive document while save timers are held", async ({ page }) => {
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  await openStoredDocuments(page, [documentA, documentB])
  await openDocuments(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await expect(text).toHaveValue(documentA.text)
  // Hold only autosave deadlines; freezing all browser timers also freezes activation.
  await page.evaluate(() => {
    const schedule = window.setTimeout.bind(window)
    window.setTimeout = ((handler: TimerHandler, timeout?: number, ...args: any[]) => (
      schedule(handler, timeout === 250 || timeout === 2_000 ? 60_000 : timeout, ...args)
    )) as typeof window.setTimeout
  })
  await text.pressSequentially("x")
  await expect(text).toHaveValue("# A\nx")
  await page.getByRole("button", { name: "B", exact: true }).click()
  await expect(text).toHaveValue(documentB.text)
  await page.evaluate(() => {
    Object.defineProperty(document, "hidden", { configurable: true, get: () => true })
    document.dispatchEvent(new Event("visibilitychange"))
  })
  await expectStoredDocument(page, { ...documentA, text: "# A\nx" })
  await expect(text).toHaveValue(documentB.text)
  await expectStoredDocument(page, documentB)
})

test("hidden visibility makes pending text eligible before quiet", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe("# Untitled\n")
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")
  await page.evaluate(installDocumentPutLog, baseline.document_id)
  const text = page.getByRole("textbox", { name: "Text" })
  const changedAt = await text.evaluate(async element => {
    const textarea = element as HTMLTextAreaElement
    textarea.value = "# Hidden checkpoint\n"
    const changedAt = performance.now()
    textarea.dispatchEvent(new InputEvent("input", {
      bubbles: true,
      composed: true,
      data: textarea.value,
      inputType: "insertText",
    }))
    Object.defineProperty(document, "hidden", {
      configurable: true,
      get: () => true,
    })
    document.dispatchEvent(new Event("visibilitychange"))
    return changedAt
  })
  await expect.poll(() => page.evaluate(() => document.hidden)).toBe(true)
  await expect.poll(() => readDocumentPutLog(page).then(log => log.length))
    .toBeGreaterThanOrEqual(1)
  const [firstPut] = await readDocumentPutLog(page)
  expect(firstPut.at - changedAt).toBeLessThan(250)
  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe("# Hidden checkpoint\n")
  await page.evaluate(() => {
    delete (document as unknown as { hidden?: boolean }).hidden
  })
})

test("rapid Text input writes only the latest text", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe("# Untitled\n")
  const initial = await readStoredDocument(page)
  if (!initial) throw new Error("baseline Source missing")
  await page.evaluate(key => {
    const scope = globalThis as typeof globalThis & { __loomarkStoredValues?: string[] }
    const originalPut = IDBObjectStore.prototype.put
    scope.__loomarkStoredValues = []
    IDBObjectStore.prototype.put = function(
      this: IDBObjectStore,
      value: unknown,
      recordKey?: IDBValidKey,
    ) {
      if (recordKey === key && typeof value === "string") {
        scope.__loomarkStoredValues?.push(value)
      }
      return originalPut.call(this, value, recordKey)
    }
  }, initial.document_id)

  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("A")
  await text.fill("B")
  await text.fill("A")
  await expect.poll(() => readStoredDocument(page).then(document => document?.text)).toBe("A")
  const writtenTexts = await page.evaluate(() => (
    (globalThis as typeof globalThis & { __loomarkStoredValues?: string[] })
      .__loomarkStoredValues ?? []
  )).then(values => values.map(value => decodeDocumentRecord(value)?.text ?? null))
  expect(writtenTexts).toEqual(["A"])
})

test("IME composition saves only after composition ends", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe("# Untitled\n")

  const text = page.getByRole("textbox", { name: "Text" })
  await text.evaluate(element => {
    const textarea = element as HTMLTextAreaElement
    textarea.setSelectionRange(0, textarea.value.length)
    textarea.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true }))
    textarea.value = "変換中"
    textarea.dispatchEvent(new InputEvent("input", {
      bubbles: true,
      composed: true,
      data: "変換中",
      inputType: "insertCompositionText",
    }))
  })
  await expect(text).toHaveValue("変換中")
  await page.waitForTimeout(300)
  expect((await readStoredDocument(page))?.text).toBe("# Untitled\n")

  await text.evaluate(element => {
    element.dispatchEvent(new CompositionEvent("compositionend", {
      bubbles: true,
      data: "変換中",
    }))
    element.dispatchEvent(new InputEvent("input", {
      bubbles: true,
      composed: true,
      data: "変換中",
      inputType: "insertText",
    }))
  })
  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe("変換中")
})

test("no-op IME composition keeps Saved text without redundant writes", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")
  await page.evaluate(installDocumentPutLog, baseline.document_id)

  const text = page.getByRole("textbox", { name: "Text" })
  await text.evaluate(element => {
    const textarea = element as HTMLTextAreaElement
    textarea.dispatchEvent(new CompositionEvent("compositionstart", {
      bubbles: true,
    }))
    textarea.dispatchEvent(new CompositionEvent("compositionend", {
      bubbles: true,
      data: textarea.value,
    }))
  })

  await page.waitForTimeout(2_250)
  expect(await readDocumentPutLog(page)).toEqual([])
  await expect(page.locator(".loomark-save-status")).toHaveAccessibleName("Saved on this device")
  expect((await readStoredDocument(page))?.text).toBe(baseline.text)
})

test("Preview keeps committed content until IME composition ends", async ({ page }) => {
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# Before\n")
  await page.getByRole("tab", { name: "Split" }).click()
  await expect(page.getByRole("heading", { name: "Before" })).toBeVisible()

  await text.evaluate(element => {
    const textarea = element as HTMLTextAreaElement
    textarea.setSelectionRange(0, textarea.value.length)
    textarea.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true }))
    textarea.value = "# During\n"
    textarea.dispatchEvent(new InputEvent("input", {
      bubbles: true,
      composed: true,
      data: "# During\n",
      inputType: "insertCompositionText",
    }))
  })
  await page.waitForTimeout(100)
  await expect(page.getByRole("heading", { name: "Before" })).toBeVisible()
  await expect(page.getByRole("heading", { name: "During" })).toHaveCount(0)

  await text.evaluate(element => {
    const textarea = element as HTMLTextAreaElement
    textarea.value = "# After\n"
    textarea.dispatchEvent(new CompositionEvent("compositionend", {
      bubbles: true,
      data: "# After\n",
    }))
    textarea.dispatchEvent(new InputEvent("input", {
      bubbles: true,
      composed: true,
      data: "# After\n",
      inputType: "insertText",
    }))
  })
  await expect(page.getByRole("heading", { name: "After" })).toBeVisible()
  await expect(page.getByRole("heading", { name: "Before" })).toHaveCount(0)
})

test("save failure keeps Text editable and the next edit saves without a retry button", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  await expect.poll(() => readStoredDocument(page)).toEqual({
    document_id: expect.any(String),
    text: "# Untitled\n",
  })
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")
  await page.evaluate(installDocumentPutFailure, baseline.document_id)
  await page.getByRole("button", { name: "Focus Mode", exact: true }).click()

  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# Not saved\n")
  await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Not saved")
  await expect(page.getByRole("alert")).toHaveCount(0)
  await expect(page.getByRole("button", { name: "Retry saving" })).toHaveCount(0)
  await expect(page.getByRole("button", { name: "Exit Focus Mode", exact: true })).toBeVisible()
  await text.fill("# Latest text\n")
  await expect(text).toHaveValue("# Latest text\n")
  await page.waitForTimeout(300)
  expect((await readStoredDocument(page))?.text).toBe("# Untitled\n")

  // An explicit operation still reports its failure while autosave is failed.
  await page.getByLabel("Import Markdown")
    .setInputFiles("tests/fixtures/import-malformed-utf8.md")
  await expect(page.getByRole("alert")).toContainText("The Markdown file could not be imported.")
  await expect(page.getByRole("alert")).toHaveAttribute("data-variant", "destructive")
  await page.getByRole("button", { name: "Close notification" }).click()
  await expect(page.getByRole("alert")).toBeHidden()
  await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Not saved")
  await expect(page.locator(".loomark-save-status")).toBeVisible()
  await expect(page.getByRole("button", { name: "Retry saving" })).toHaveCount(0)
  await page.evaluate(removeDocumentPutFailure)
  await text.fill("# Latest saved text\n")
  await expect(page.getByRole("alert")).toHaveCount(0)
  await expect(text).toBeFocused()
  await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Saved on this device")
  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe("# Latest saved text\n")
  await page.reload()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue("# Latest saved text\n")
})

test("failed attempt exact acknowledged revert restores truthful Saved", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe("# Untitled\n")
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")
  await page.evaluate(installDocumentPutFailure, baseline.document_id)

  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# Not saved\n")
  await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Not saved")
  const failedCalls = await page.evaluate(() => (
    (globalThis as typeof globalThis & {
      __loomarkDocumentPutFailureCalls?: number
    }).__loomarkDocumentPutFailureCalls ?? 0
  ))

  await text.fill("# Untitled\n")
  await expect(page.getByRole("alert")).toHaveCount(0)
  await expect(page.locator(".loomark-save-status")).toHaveAttribute("title", "Saved on this device")
  await expect(page.locator("#loomark-editor").getByRole("button", { name: "New document" })).toBeEnabled()
  await page.waitForTimeout(300)
  const callsAfterRevert = await page.evaluate(() => (
    (globalThis as typeof globalThis & {
      __loomarkDocumentPutFailureCalls?: number
    }).__loomarkDocumentPutFailureCalls ?? 0
  ))
  expect(callsAfterRevert).toBe(failedCalls)
  expect((await readStoredDocument(page))?.text).toBe("# Untitled\n")
})

test("active failure after acknowledged revert restores truthful Saved", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe("# Untitled\n")
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")
  await page.evaluate(installDelayedDocumentAbort, baseline.document_id)

  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# In flight\n")
  await expect.poll(() => page.evaluate(() => (
    (globalThis as typeof globalThis & {
      __loomarkDelayedAbortStarted?: boolean
    }).__loomarkDelayedAbortStarted ?? false
  ))).toBe(true)
  await text.fill("# Untitled\n")
  await expect.poll(() => page.evaluate(() => (
    (globalThis as typeof globalThis & {
      __loomarkDelayedAbortFinished?: boolean
    }).__loomarkDelayedAbortFinished ?? false
  ))).toBe(true)

  await expect(page.getByRole("alert")).toHaveCount(0)
  await expect(page.locator("#loomark-editor").getByRole("button", { name: "New document" })).toBeEnabled()
  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe("# Untitled\n")
})

test("saving one Source preserves unrelated Sources and unknown metadata", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const documentA = { document_id: fixtureDocumentId("document-a"), text: "# A\n" }
  const documentB = { document_id: fixtureDocumentId("document-b"), text: "# B\n" }
  const encodedB = encodeStoredDocument(documentB)
  const catalogMetadata = "opaque-catalog"
  const futureMetadata = "opaque-future"
  await replaceStoreRecords(page, [
    { key: documentA.document_id, value: encodeStoredDocument(documentA) },
    { key: documentB.document_id, value: encodedB },
    { key: CATALOG_KEY, value: catalogMetadata },
    { key: "metadata/v2/future", value: futureMetadata },
  ])

  await reloadIntoFirstCard(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await expect(text).toHaveValue(documentA.text)
  await text.fill("# Updated A\n")
  await expectStoredDocument(page, { ...documentA, text: "# Updated A\n" })
  await page.reload()
  await expect(text).toHaveValue("# Updated A\n")
  expect(await readStoredDocumentRaw(page, documentB.document_id)).toBe(encodedB)
  expect(await readStoredDocumentRaw(page, CATALOG_KEY)).toBe(catalogMetadata)
  expect(await readStoredDocumentRaw(page, "metadata/v2/future")).toBe(futureMetadata)
  expect((await scanStoreRecords(page)).map(record => record.key)).toEqual([
    CATALOG_KEY,
    documentA.document_id,
    documentB.document_id,
    "metadata/v2/future",
  ].sort())
})

test("valid and corrupt Source records coexist without overwriting corruption", async ({ page }) => {
  const invalidDocument = "not-json"
  const corruptKey = "corrupt-document"
  await openApp(page)
  await waitForRepositoryOpen(page)
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")
  await writeStoredDocumentRaw(page, corruptKey, invalidDocument)

  await page.reload()
  await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(baseline.text)
  await expect(page.getByRole("heading", { name: "Document recovery" })).toHaveCount(0)
  expect(await readStoredDocumentRaw(page, corruptKey)).toBe(invalidDocument)
})

test("native range edits preserve exact text and Undo across Unicode input", async ({ page }) => {
  await openEmptyNew(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.waitFor()

  await text.focus()
  await page.keyboard.type("abc")
  await text.evaluate(element => (element as HTMLTextAreaElement).setSelectionRange(1, 2))
  await page.keyboard.insertText("X")
  await page.keyboard.press("Backspace")
  await page.keyboard.press("End")
  await page.keyboard.press("Enter")
  await page.keyboard.insertText("🤣é")

  await expect(text).toHaveValue("ac\n🤣é")
  await expect.poll(() => readStoredDocument(page).then(document => document?.text)).toBe("ac\n🤣é")

  // Native Undo grouping is browser-owned; all seven edits must stay undoable.
  for (let remaining = 7; remaining > 0 && await text.inputValue() !== ""; remaining--) {
    await text.press("Control+Z")
  }
  await expect(text).toHaveValue("")
  await expect.poll(() => readStoredDocument(page).then(document => document?.text)).toBe("")
})

test("mismatched insertion facts recover from the current textarea value", async ({ page }) => {
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.waitFor()

  await text.evaluate(element => {
    const textarea = element as HTMLTextAreaElement
    textarea.dispatchEvent(new InputEvent("beforeinput", {
      bubbles: true,
      cancelable: true,
      composed: true,
      data: "before",
      inputType: "insertText",
    }))
    textarea.value = "after!"
    textarea.dispatchEvent(new InputEvent("input", {
      bubbles: true,
      composed: true,
      data: "after!",
      inputType: "insertText",
    }))
  })

  await expect(text).toHaveValue("after!")
  await expect.poll(() => readStoredDocument(page).then(document => document?.text))
    .toBe("after!")
})

test("editing after Preview stays within 10 ms and renders the latest text", async ({ page }) => {
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  await text.fill("# A")
  await page.getByRole("tab", { name: "Preview" }).click()
  await expect(page.getByRole("heading", { name: "A" })).toBeVisible()
  await page.getByRole("tab", { name: "Text" }).click()

  const durations = await text.evaluate(element => {
    const textarea = element as HTMLTextAreaElement
    const dispatchExactInsert = () => {
      const start = textarea.value.length
      textarea.setSelectionRange(start, start)
      textarea.dispatchEvent(new InputEvent("beforeinput", {
        bubbles: true,
        cancelable: true,
        composed: true,
        data: "x",
        inputType: "insertText",
      }))
      textarea.value += "x"
      textarea.setSelectionRange(start + 1, start + 1)
      textarea.dispatchEvent(new InputEvent("input", {
        bubbles: true,
        composed: true,
        data: "x",
        inputType: "insertText",
      }))
    }
    for (let index = 0; index < 10; index += 1) dispatchExactInsert()
    return Array.from({ length: 50 }, () => {
      const started = performance.now()
      dispatchExactInsert()
      return performance.now() - started
    })
  })
  expect(Math.max(...durations)).toBeLessThanOrEqual(10)

  await page.waitForTimeout(100)
  await page.getByRole("tab", { name: "Preview" }).click()
  await expect(page.getByRole("heading", { name: `A${"x".repeat(60)}` })).toBeVisible()
})

test("Text input processing stays within 10 ms", async ({ page }) => {
  await openApp(page)
  const text = page.getByRole("textbox", { name: "Text" })
  const durations = await text.evaluate(element => {
    const textarea = element as HTMLTextAreaElement
    const dispatch = (value: string) => {
      textarea.value = value
      textarea.dispatchEvent(new InputEvent("input", {
        bubbles: true,
        composed: true,
        data: value,
        inputType: "insertText",
      }))
    }
    for (let index = 0; index < 10; index += 1) dispatch(`warmup-${index}`)
    return Array.from({ length: 50 }, (_, index) => {
      const started = performance.now()
      dispatch(`sample-${index}`)
      return performance.now() - started
    })
  })
  expect(Math.max(...durations)).toBeLessThanOrEqual(10)
})

test("reverting a 1 MiB document before saving preserves exact text without redundant writes", async ({ page }) => {
  await openApp(page)
  await waitForRepositoryOpen(page)
  const baseline = await readStoredDocument(page)
  if (!baseline) throw new Error("baseline Source missing")
  const largeText = `# Equality fixture\n${"x".repeat(1024 * 1024)}`
  await replaceStoreRecords(page, [
    {
      key: baseline.document_id,
      value: encodeStoredDocument({ ...baseline, text: largeText }),
    },
  ])
  await page.reload()
  const text = page.getByRole("textbox", { name: "Text" })
  await expect(text).toHaveValue(largeText)
  await page.evaluate(installDocumentPutLog, baseline.document_id)

  await text.evaluate(element => {
    const textarea = element as HTMLTextAreaElement
    const baseLast = textarea.value.at(-1)
    if (!baseLast) throw new Error("large fixture is empty")
    const dispatchReplacement = (replacement: string) => {
      const end = textarea.value.length
      textarea.setSelectionRange(end - 1, end)
      textarea.dispatchEvent(new InputEvent("beforeinput", {
        bubbles: true,
        cancelable: true,
        composed: true,
        data: replacement,
        inputType: "insertReplacementText",
      }))
      textarea.setRangeText(replacement, end - 1, end, "end")
      textarea.dispatchEvent(new InputEvent("input", {
        bubbles: true,
        composed: true,
        data: replacement,
        inputType: "insertReplacementText",
      }))
    }
    dispatchReplacement("y")
    dispatchReplacement(baseLast)
  })

  await expect(text).toHaveValue(largeText)
  await expect(page.locator("#loomark-editor").getByRole("button", { name: "New document" })).toBeEnabled()
  await page.waitForTimeout(350)
  expect(await readDocumentPutLog(page)).toEqual([])
})
