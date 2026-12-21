import { expect, test, type Page } from "@playwright/test"
import {
  decodeLocalDocumentText,
  encodeStoredDocument,
  readStoredDocumentRaw,
  replaceStoreRecords,
  sourceKey,
} from "./document-store.ts"

// The production index packs heights measured by the browser. Seed storage
// before startup, then exercise the real editor, persistence and navigation.

const documents = [
  "```ts\nconst result = write_document(argument_one, argument_two, argument_three);\n```",
  "# Reading notes\n\nKeep the useful passages close.",
  "# A longer thought\n\n" + "Writing gives an idea room to grow. Keep the details that help the next reader. ".repeat(20),
  "# 買い物\n\n- 玄米\n- オリーブオイル\n- 来週のお弁当の材料",
  "# Workshop\n\n- Write the first draft\n- Share it\n- Listen",
  "# Small idea\n\nA quiet place for a thought.",
  "# Journal\n\n" + "今日は散歩の途中で考えたことを書き留める。".repeat(25),
  "# Recipe\n\n1. Warm the oven\n2. Mix the ingredients\n3. Bake",
].map((text, index) => ({
  document_id: `00000000-0000-4000-8000-${String(index + 1).padStart(12, "0")}`,
  text,
}))

type Box = { id: string, left: number, top: number, right: number, bottom: number }

const errors = new WeakMap<Page, string[]>()

test.beforeEach(async ({ page }) => {
  const seen: string[] = []
  errors.set(page, seen)
  page.on("pageerror", error => seen.push(error.message))
  await page.setViewportSize({ width: 1280, height: 720 })
  // Slots slide to new places; without motion, their boxes are final at once.
  await page.emulateMedia({ reducedMotion: "reduce" })
  await page.goto("/about/index.html")
  // Most recently changed first, so cards list in this order.
  await replaceStoreRecords(page, documents.map((document, index) => ({
    key: sourceKey(document.document_id),
    value: encodeStoredDocument(document, documents.length - index),
  })))
  await page.goto("/#/")
  await expect(page.locator(".grid.cards > .slot:not([hidden])")).toHaveCount(documents.length)
  await packed(page)
})

test.afterEach(async ({ page }) => {
  expect(errors.get(page)).toEqual([])
})

/** Wait until the grid shows every card, all measured. */
async function packed(page: Page) {
  await expect(page.locator(".grid.cards > .slot:not([hidden])").first()).toBeVisible()
  await expect(page.locator("#card-measure")).toHaveCount(0)
}

/** Every packed slot's box, in reading order. */
function boxes(page: Page): Promise<Box[]> {
  return page.locator(".grid.cards > .slot:not([hidden])").evaluateAll(slots => slots.map(slot => {
    const rect = slot.getBoundingClientRect()
    return {
      id: slot.firstElementChild!.id,
      left: rect.left,
      top: rect.top,
      right: rect.right,
      bottom: rect.bottom,
    }
  }))
}

/**
 * What would show a wrong packing: cards whose text overflows their slot,
 * slots taller or shorter than the card drawn in them, and slots that
 * overlap.
 */
function layoutFaults(page: Page) {
  return page.locator(".grid.cards").evaluate(grid => {
    const slots = [...grid.querySelectorAll<HTMLElement>(":scope > .slot")].filter(slot => slot.checkVisibility())
    const cards = slots.map(slot => slot.firstElementChild as HTMLElement)
    const overflowing = cards
      .filter(card => card.scrollHeight > card.clientHeight + 1)
      .map(card => card.id)
    const mismatched = cards.filter((card, i) => {
      const height = card.style.height
      card.style.height = "auto"
      const natural = Math.ceil(card.getBoundingClientRect().height)
      card.style.height = height
      return Math.abs(natural - slots[i].getBoundingClientRect().height) > 1
    }).map(card => card.id)
    const rects = slots.map(slot => slot.getBoundingClientRect())
    const overlapping: string[] = []
    rects.forEach((a, i) => rects.slice(i + 1).forEach((b, j) => {
      if (a.left < b.right - 1 && b.left < a.right - 1 &&
        a.top < b.bottom - 1 && b.top < a.bottom - 1) {
        overlapping.push(`${cards[i].id}/${cards[i + 1 + j].id}`)
      }
    }))
    const narrowest = Math.min(...rects.map(rect => rect.width))
    const wide = rects.filter(rect => rect.width > narrowest * 1.5).length
    const gridRight = grid.getBoundingClientRect().right
    const outside = rects.filter(rect => rect.right > gridRight + 1).length
    return { overflowing, mismatched, overlapping, outside, wide }
  })
}

async function expectPackedWell(page: Page) {
  const faults = await layoutFaults(page)
  expect(faults).toMatchObject({ overflowing: [], mismatched: [], overlapping: [], outside: 0 })
  return faults
}

function overlap(a0: number, a1: number, b0: number, b1: number) {
  return Math.min(a1, b1) - Math.max(a0, b0) > 1
}

function focusedId(page: Page) {
  return page.evaluate(() => document.activeElement?.id ?? "")
}

/** Text the repository committed for the `index`th seeded document. */
async function savedText(page: Page, index: number) {
  const value = await readStoredDocumentRaw(page, sourceKey(documents[index].document_id))
  return decodeLocalDocumentText(value)
}

/** Press `key` and return the card focus moves to after the next render. */
async function pressFrom(page: Page, from: string, key: string) {
  await page.keyboard.press(key)
  await expect.poll(() => focusedId(page)).not.toBe(from)
  return focusedId(page)
}

test("cards are packed at their drawn heights, with long notes across two columns", async ({ page }) => {
  const faults = await expectPackedWell(page)
  expect(faults.wide).toBeGreaterThan(0)
})

test("a narrower window packs the cards again once the width holds still", async ({ page }) => {
  const before = await page.locator(".grid.cards").evaluate(grid => grid.style.width)
  for (const width of [1200, 1100, 1000, 900]) {
    await page.setViewportSize({ width, height: 720 })
  }
  await expect.poll(() => page.locator(".grid.cards").evaluate(grid => grid.style.width))
    .not.toBe(before)
  await packed(page)
  await expectPackedWell(page)
})

test("a search paints its matches in any case and keeps cards at their measured heights", async ({ page }) => {
  await page.locator("#document-index-search").fill("WRIT")
  await expect(page.locator(".count")).toHaveText(/^\d+ of \d+$/)
  await expect(page.locator(".grid mark")).toHaveCount(0)
  const matches = () => page.evaluate(() =>
    [...(CSS.highlights.get("document-index-match") ?? [])].map(range => range.toString()))
  await expect.poll(async () => (await matches()).length).toBeGreaterThan(1)
  const painted = await matches()
  expect(painted.length).toBeGreaterThan(1)
  expect(new Set(painted.map(match => match.toLowerCase()))).toEqual(new Set(["writ"]))
  await expectPackedWell(page)
})

test("a frequent character paints more matches than a JS argument list can hold", async ({ page }) => {
  const text = `# Notes\n\n${"あ".repeat(100)}`
  const records = Array.from({ length: 1500 }, (_, i) => {
    const document_id = `00000000-0000-4000-8000-${String(i + 1).padStart(12, "0")}`
    return { key: sourceKey(document_id), value: encodeStoredDocument({ document_id, text }) }
  })
  await replaceStoreRecords(page, records)
  await page.reload()
  await expect(page.locator(".grid.cards .card")).toHaveCount(records.length)
  await packed(page)
  await page.locator("#document-index-search").fill("あ")
  await expect.poll(() => page.evaluate(() => CSS.highlights.get("document-index-match")?.size)).toBe(150_000)
})

test("queries in one frame paint only the last search", async ({ page }) => {
  const search = page.locator("#document-index-search")
  await search.fill("w")
  await expect.poll(() => page.evaluate(() => CSS.highlights.has("document-index-match"))).toBe(true)
  const paints = await search.evaluate(async (input: HTMLInputElement) => {
    const registry = CSS.highlights
    const set = registry.set.bind(registry)
    const matches: string[][] = []
    registry.set = (name, highlight) => {
      if (name === "document-index-match") matches.push([...highlight].map(range => range.toString().toLowerCase()))
      return set(name, highlight)
    }
    for (const value of ["wr", "wri", "writ"]) {
      input.value = value
      input.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText" }))
    }
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
    return matches
  })
  expect(paints).toHaveLength(1)
  expect(new Set(paints[0])).toEqual(new Set(["writ"]))
})

test("focus keeps search ranges and deletion removes the departed match", async ({ page }) => {
  await page.locator("#document-index-search").fill("idea")
  const results = page.locator(".grid.cards .card:visible")
  await expect(results).toHaveCount(2)
  const occurrences = () => page.evaluate(() => [...(CSS.highlights.get("document-index-match") ?? [])]
    .map(range => range.toString()))
  const before = await occurrences()
  expect(before.length).toBeGreaterThan(1)
  const painted = await page.evaluateHandle(() => CSS.highlights.get("document-index-match"))
  await results.first().focus()
  await page.keyboard.press("End")
  await expect(results.last()).toBeFocused()
  await expect(results.last()).toHaveAttribute("tabindex", "0")
  expect(await painted.evaluate(previous => CSS.highlights.get("document-index-match") === previous)).toBe(true)
  await page.keyboard.press("Tab")
  await page.keyboard.press("Enter")
  await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
  await expect(results).toHaveCount(1)
  await expect.poll(occurrences).toEqual(before.slice(0, -1))
})

test("typing a search is one Undo step, even as cards and matches come and go", async ({ page }) => {
  const search = page.locator("#document-index-search")
  const shown = page.locator(".grid.cards > .slot:visible")
  const all = await shown.count()
  await search.click()
  // Each step waits for the index to show it, so the index changes between
  // keys: the first key starts a search and paints its matches, the next
  // ones leave out cards, and the last ones match nothing.
  await search.press("w")
  await expect(page.locator(".count")).toBeVisible()
  await search.pressSequentially("rit")
  await expect.poll(() => shown.count()).toBeLessThan(all)
  await search.pressSequentially("zz")
  await expect(page.getByText("No documents contain “writzz”")).toBeVisible()

  await search.press("ControlOrMeta+Z")
  await expect(search).toHaveValue("")
  await expect(shown).toHaveCount(all)
})

test("clearing a search that matched nothing returns to the search field", async ({ page }) => {
  const shown = page.locator(".grid.cards > .slot:visible")
  const count = await shown.count()
  await page.locator("#document-index-search").fill("zzz")
  await expect(shown).toHaveCount(0)
  await expect(page.locator(".grid.cards [tabindex='0']")).toHaveCount(0)
  await page.getByRole("button", { name: "Clear search" }).click()
  await expect(page.locator("#document-index-search")).toBeFocused()
  await expect(page.locator("#document-index-search")).toHaveValue("")
  await expect(shown).toHaveCount(count)
  await expect(page.locator(".grid.cards [tabindex='0']")).toHaveCount(2)
  await expect(page.locator(".grid.cards .card").first()).toHaveAttribute("tabindex", "0")
})

test("offscreen cards keep their link names and delete buttons in Chromium's accessibility tree", async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 320 })
  const records = Array.from({ length: 80 }, (_, i) => {
    const document_id = `00000000-0000-4000-8000-${String(i + 1).padStart(12, "0")}`
    const text = `# Note ${i}\n\nPreview ${i}`
    return { key: sourceKey(document_id), value: encodeStoredDocument({ document_id, text }) }
  })
  await replaceStoreRecords(page, records)
  await page.reload()
  await expect(page.locator(".grid.cards .card")).toHaveCount(records.length)
  await packed(page)
  await expect(page.locator(".grid.cards .card").last()).not.toBeInViewport()
  const session = await page.context().newCDPSession(page)
  const { nodes } = await session.send("Accessibility.getFullAXTree")
  const names = new Set(nodes.map(node => `${node.role?.value}:${node.name?.value}`))
  for (const i of records.keys()) {
    expect(names.has(`link:Note ${i} Preview ${i}`)).toBe(true)
    expect(names.has(`button:Delete "Note ${i}"`)).toBe(true)
  }
})

test("a font that loads after startup measures every card again", async ({ page }) => {
  const heights = async () => (await boxes(page)).map(box => Math.round(box.bottom - box.top))
  const before = await heights()
  // A wider face at the front of the cards' family, as a late web font would
  // bring. Until it loads, the cards draw in the faces they were measured in.
  await page.evaluate(async () => {
    document.querySelector<HTMLElement>(".loomark-index")!.style.setProperty("--ui", `"Late Face", system-ui, sans-serif`)
    const face = new FontFace("Late Face", "url(./fonts/iAWriterQuattroS-Regular-2.000.woff2)")
    document.fonts.add(face)
    await face.load()
  })
  await expect.poll(heights).not.toEqual(before)
  await packed(page)
  await expectPackedWell(page)
})

test("arrow keys move to the nearest card on screen in their direction", async ({ page }) => {
  const all = await boxes(page)
  const box = (id: string) => all.find(each => each.id === id)!
  await page.locator(`[id="${all[0].id}"]`).focus()

  const first = all[0]
  const right = box(await pressFrom(page, first.id, "ArrowRight"))
  expect(right.left).toBeGreaterThanOrEqual(first.right - 1)
  expect(overlap(first.top, first.bottom, right.top, right.bottom)).toBe(true)


  // Down from every card reaches the nearest card below that shares its
  // column, or stays where no card lies below.
  for (const from of all) {
    const below = all.filter(card => card.top >= from.bottom - 1 &&
      overlap(from.left, from.right, card.left, card.right))
    const gap = Math.min(...below.map(card => card.top - from.bottom))
    const nearest = below.filter(card => card.top - from.bottom <= gap + 1).map(card => card.id)
    await page.locator(`[id="${from.id}"]`).focus()
    if (nearest.length === 0) {
      await page.keyboard.press("ArrowDown")
      await expect(page.locator(`[id="${from.id}"]`)).toBeFocused()
    } else {
      expect(nearest).toContain(await pressFrom(page, from.id, "ArrowDown"))
    }
  }

  await page.keyboard.press("End")
  await expect(page.locator(`[id="${all[all.length - 1].id}"]`)).toBeFocused()
  await page.keyboard.press("Home")
  await expect(page.locator(`[id="${first.id}"]`)).toBeFocused()
})

test("leaving a New document untouched restores the previously focused card", async ({ page }) => {
  const original = page.getByRole("link", { name: /^Reading notes/ })
  await original.focus()
  await page.keyboard.press("n")
  await expect(page.getByRole("textbox", { name: "Text", exact: true })).toBeFocused()
  await page.getByRole("button", { name: "Back to Notes", exact: true }).click()

  await expect(original).toBeFocused()
  await expect(original).toHaveAttribute("tabindex", "0")
  await expect(page.locator(".grid.cards .card:visible")).toHaveCount(documents.length)
})

test("a New document left with text becomes the first card and takes focus", async ({ page }) => {
  const count = await page.locator(".grid.cards > .slot:not([hidden])").count()
  await page.locator(".grid.cards > .slot:not([hidden]) .card").first().focus()
  await page.keyboard.press("n")
  const editor = page.getByRole("textbox", { name: "Text", exact: true })
  await expect(editor).toBeFocused()
  await editor.pressSequentially("Fresh idea from the browser suite")
  await page.getByRole("button", { name: "Back to Notes", exact: true }).click()

  const firstCard = page.locator(".grid.cards > .slot:not([hidden]) .card").first()
  // Its card is drawn only once it is measured; focus waits for it.
  await expect(firstCard).toContainText("Fresh idea from the browser suite")
  await expect(firstCard).toBeFocused()
  await expect(page.locator(".grid.cards > .slot:not([hidden])")).toHaveCount(count + 1)
  await packed(page)
  await expectPackedWell(page)
})

test("an edited note slides to the front, highlighted, and keeps focus", async ({ page }) => {
  const original = page.locator(".grid.cards > .slot:not([hidden]) .card").nth(1)
  const id = await original.getAttribute("id")
  await original.click()
  const editor = page.getByRole("textbox", { name: "Text", exact: true })
  await expect(editor).toBeFocused()
  await editor.fill("# Reading notes, revised\n\nA new passage to keep.")
  // Back at once, before the edit is saved or its lead settles.
  await page.getByRole("button", { name: "Back to Notes", exact: true }).click()

  const card = page.locator(`[id="${id}"]`)
  await expect(card).toContainText("Reading notes, revised")
  await expect(page.locator(".loomark-index [aria-live=polite]")).toHaveText("Moved to first: Reading notes, revised")
  await expect(card).toBeFocused()
  await expect(card).toHaveClass(/just-moved/)
  await expect(page.locator(".grid.cards > .slot:not([hidden]) .card").first()).toHaveId(id!)
  await expect(card).not.toHaveClass(/just-moved/, { timeout: 3_000 })
  await expectPackedWell(page)
})

for (const query of ["idea", "Small idea"]) {
  test(`returning after editing away the match for “${query}” keeps the search`, async ({ page }) => {
    const search = page.locator("#document-index-search")
    const cards = page.locator(".grid.cards .card:visible")
    await search.fill(query)
    await cards.filter({ hasText: "Small idea" }).click()
    const editor = page.getByRole("textbox", { name: "Text", exact: true })
    await expect(editor).toBeFocused()
    await editor.press("ControlOrMeta+a")
    await page.keyboard.insertText("# Revised")
    await expect(editor).toHaveValue("# Revised")
    await page.getByRole("button", { name: "Back to Notes", exact: true }).click()
    await expect(search).toHaveValue(query)
    if (query === "idea") {
      await expect(cards).toHaveCount(1)
      await expect(cards).toContainText("A longer thought")
      await expect(cards).toBeFocused()
    } else {
      await expect(cards).toHaveCount(0)
      await expect(search).toBeFocused()
    }
    await expect(page.locator(".loomark-index .just-moved")).toHaveCount(0)
    await expect(page.locator(".loomark-index [aria-live=polite]")).toBeEmpty()
  })
}

test("a saved document emptied in the editor keeps an empty card and focus", async ({ page }) => {
  const cards = page.locator(".grid.cards > .slot:not([hidden]) .card")
  const count = await cards.count()
  const ids = await cards.evaluateAll(each => each.map(card => card.id))
  await page.locator(`[id="${ids[1]}"]`).click()
  const editor = page.getByRole("textbox", { name: "Text", exact: true })
  await expect(editor).toBeFocused()
  await editor.fill("")
  await expect.poll(() => savedText(page, 1)).toBe("")
  await page.getByRole("button", { name: "Back to Notes", exact: true }).click()

  const emptied = page.locator(`[id="${ids[1]}"]`)
  await expect(cards).toHaveCount(count)
  await expect(emptied).toHaveAccessibleName("Empty document")
  await expect(emptied).toHaveText("")
  await expect(emptied).toBeFocused()
  await expectPackedWell(page)
})

test("deleting a search result focuses the next match across hidden cards", async ({ page }) => {
  const search = page.locator("#document-index-search")
  // One match in the body of A longer thought, one in the title Small idea.
  await search.fill("idea")
  const results = page.locator(".grid.cards > .slot:visible")
  await expect(results).toHaveCount(2)
  await results.first().locator(".card-delete").click()
  await page.getByRole("alertdialog").getByRole("button", { name: "Delete document" }).click()
  await expect(results).toHaveCount(1)
  await expect(results.locator(".card")).toContainText("Small idea")
  await expect(results.locator(".card")).toBeFocused()
  await expect(search).toHaveValue("idea")
})

test("a card's trash button follows it in Tab order and deletes after confirmation", async ({ page }) => {
  const cards = page.locator(".grid.cards .card:visible")
  const count = await cards.count()
  const ids = await cards.evaluateAll(each => each.map(card => card.id))
  const before = await boxes(page)
  const second = page.locator(`[id="${ids[1]}"]`)
  const trash = second.locator("..").locator(".card-delete")
  await second.focus()
  // The Tab stop, and the trash button with it, follows the focused card
  // once it is drawn.
  await expect(trash).toHaveAttribute("tabindex", "0")
  await page.keyboard.press("Tab")
  await expect(trash).toBeFocused()

  // Cancel keeps the card and returns to its button.
  await trash.press("Enter")
  const dialog = page.getByRole("alertdialog")
  await expect(dialog).toBeVisible()
  await dialog.getByRole("button", { name: "Cancel" }).click()
  await expect(page.locator("#loomark-delete-document")).toHaveCount(0)
  await expect(cards).toHaveCount(count)
  await expect(trash).toBeFocused()

  // A pointer can reach a trash button outside the current Tab pair.
  await cards.first().focus()
  await expect(trash).toHaveAttribute("tabindex", "-1")
  await trash.click()
  await expect(dialog).toBeVisible()
  await page.keyboard.press("Escape")
  await expect(page.locator("#loomark-delete-document")).toHaveCount(0)
  await expect(cards).toHaveCount(count)
  await expect(trash).toBeFocused()
  await page.keyboard.press("Shift+Tab")
  await expect(second).toBeFocused()
  await page.keyboard.press("Tab")
  await expect(trash).toBeFocused()

  // Hold the real deletion transaction open, rather than depending on a
  // prototype timer to make the Pending deletion state observable.
  await page.evaluate(() => {
    const original = IDBObjectStore.prototype.delete
    IDBObjectStore.prototype.delete = function (key) {
      const request = original.call(this, key)
      let released = false
      const state = window as typeof window & { releaseIndexDelete?: () => void }
      state.releaseIndexDelete = () => { released = true }
      const keepAlive = () => {
        if (!released) this.get("__index_delete_keepalive__").onsuccess = keepAlive
      }
      keepAlive()
      return request
    }
  })
  await trash.click()
  await expect(dialog).toBeVisible()
  await dialog.getByRole("button", { name: "Delete document" }).click()
  await expect(second).toHaveAttribute("aria-disabled", "true")
  await expect(second).toHaveAttribute("tabindex", "0")
  await expect(trash).toHaveAttribute("tabindex", "0")
  await expect(page.locator(".grid.cards [tabindex='0']")).toHaveCount(2)
  await expect(page.locator(".loomark-index").getByRole("status").filter({ hasText: "Deleting" })).toBeVisible()
  expect(await boxes(page)).toEqual(before)
  await second.click({ force: true })
  await expect(page.locator("#loomark-index")).toBeVisible()
  // Filtering the pending card out and back must preserve the deletion and
  // the position that receives focus when the transaction commits.
  const search = page.locator("#document-index-search")
  await search.fill("Workshop")
  await expect(cards).toHaveCount(1)
  await expect(second).toBeHidden()
  await search.clear()
  await expect(cards).toHaveCount(count)
  await expect(second).toHaveAttribute("aria-disabled", "true")
  await page.evaluate(() => (window as typeof window & { releaseIndexDelete: () => void }).releaseIndexDelete())
  await expect(page.locator(`[id="${ids[1]}"]`)).toHaveCount(0)
  await expect(cards).toHaveCount(count - 1)
  await expect(page.locator(`[id="${ids[2]}"]`)).toBeFocused()
  await expect(page.locator(".loomark-index [aria-live=polite]")).toContainText("Document deleted")
  await packed(page)
  await expectPackedWell(page)
})
