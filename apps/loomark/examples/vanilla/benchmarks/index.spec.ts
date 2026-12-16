import { expect, test } from "@playwright/test"
import { encodeStoredDocument, replaceStoreRecords, sourceKey } from "../tests/document-store.ts"

type Timing = { dom: number, frame: number }
declare global {
  interface Window { indexTiming: Promise<Timing> }
}

for (const size of [10, 1000, 5000]) {
  test(`index transitions: ${size} documents`, async ({ page, browserName }, testInfo) => {
    expect(browserName).toBe("chromium")
    const errors: string[] = []
    page.on("pageerror", error => errors.push(error.message))
    await page.goto("/about/index.html")
    const texts = Array.from({ length: size }, (_, i) =>
      `# Note ${i} |\n\n` + ["Some **Markdown**.", "散歩 walk の途中で考えたこと。", "- Plan\n- Review", "```js\nconst x = 1\n```"]
        [i % 4].repeat(i % 20 === 0 ? 60 : 4))
    await replaceStoreRecords(page, texts.map((text, i) => {
      const document_id = `00000000-0000-4000-8000-${String(i + 1).padStart(12, "0")}`
      return { key: sourceKey(document_id), value: encodeStoredDocument({ document_id, text }, size - i) }
    }))
    await page.goto("/#/")
    const cards = page.locator(".grid.cards .card")
    await expect(cards).toHaveCount(size, { timeout: 30_000 })
    await page.evaluate(async () => { await document.fonts.ready })
    await expect(page.locator("#card-measure")).toHaveCount(0)
    const search = page.locator("#document-index-search")
    const cdp = await page.context().newCDPSession(page)
    await cdp.send("Performance.enable")
    const sample = { size, motion: testInfo.project.name, repeat: testInfo.repeatEachIndex }
    async function metrics() {
      const { metrics } = await cdp.send("Performance.getMetrics")
      return Object.fromEntries(metrics.map(m => [m.name, m.value]))
    }

    // Observe the real input and render, not test-driver round trips or locator polling.
    async function measure(round: number, from: string, to: string, target?: number) {
      await page.evaluate(target => {
        const destination = target === undefined ? null : document.querySelectorAll(".grid.cards .card")[target]
        window.indexTiming = new Promise(resolve => {
          window.addEventListener(destination ? "keydown" : "input", () => {
            const start = performance.now()
            function rendered() {
              const dom = performance.now() - start
              requestAnimationFrame(() => requestAnimationFrame(() => resolve({ dom, frame: performance.now() - start })))
            }
            if (destination) destination.addEventListener("focus", rendered, { once: true })
            else {
              const observer = new MutationObserver(() => { observer.disconnect(); rendered() })
              observer.observe(document.querySelector(".count")!, { subtree: true, childList: true, characterData: true, attributes: true })
            }
          }, { capture: true, once: true })
        })
      }, target)
      const before = await metrics()
      if (target === undefined) await search.fill(to)
      else await page.keyboard.press(to)
      const timing = await page.evaluate(() => window.indexTiming)
      const after = await metrics()
      const ms = (name: string) => (after[name] - before[name]) * 1000
      if (target === undefined) {
        const count = texts.filter(text => text.includes(to)).length
        expect(await page.locator(".grid.cards > .slot:visible").count()).toBe(count)
      } else await expect(cards.nth(target)).toBeFocused()
      console.log(JSON.stringify({ ...sample, round, from, to, ...timing, script: ms("ScriptDuration"),
        style: ms("RecalcStyleDuration"), layout: ms("LayoutDuration") }))
    }

    const one = `Note ${size - 1} |`
    for (let round = 0; round < 3; round++) {
      let from = ""
      for (const to of ["Note", "", "Note 1", "", one, "missing", one, "", "missing", ""]) {
        await measure(round, from, to)
        from = to
      }
      await cards.first().focus()
      await expect(cards.first()).toHaveAttribute("tabindex", "0")
      await measure(round, "first", "ArrowRight", 1)
      await measure(round, "second", "ArrowLeft", 0)
      await measure(round, "first", "End", size - 1)
      await measure(round, "last", "Home", 0)
      // Same documents and occurrences. Reverse the order between timed rounds.
      const pairs = ["散歩", "walk"]
      if (round % 2) pairs.reverse()
      for (const query of pairs) {
        await measure(round, "", query)
        await measure(round, query, "")
        await measure(round, "", query)
        await cards.nth(1).focus()
        await expect(cards.nth(1)).toHaveAttribute("tabindex", "0")
        await measure(round, `filtered-first:${query}`, "ArrowRight", 5)
        await measure(round, `filtered-second:${query}`, "ArrowLeft", 1)
        await measure(round, `after-arrows:${query}`, "")
      }
      await cards.first().focus()
    }
    // Sample retained JS memory outside the timed rounds, after a burst of input.
    await search.pressSequentially("Note 1zz")
    await expect(page.locator(".count")).toHaveText(`0 of ${size}`)
    await search.clear()
    await expect(page.locator(".grid.cards > .slot:visible")).toHaveCount(size)
    await cdp.send("HeapProfiler.collectGarbage")
    const heap = await metrics()
    console.log(JSON.stringify({ ...sample, heapBytes: heap.JSHeapUsedSize, nodes: heap.Nodes }))
    // Keep the first search after returning separate from uninterrupted searches.
    await cards.first().press("Enter")
    await expect(page.getByRole("textbox", { name: "Text", exact: true })).toBeFocused()
    await page.getByRole("button", { name: "Back to Notes", exact: true }).click()
    await expect(cards.first()).toBeFocused()
    await measure(0, "after-return", one)
    expect(errors).toEqual([])
  })
}
