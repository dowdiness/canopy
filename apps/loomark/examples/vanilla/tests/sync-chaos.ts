import { expect, test } from "@playwright/test"
import { applyFaults, chaos, dataSafety, faults } from "chaosbringer"
import { scanStoreRecords } from "./document-store"
import {
  BASE_SAFETY_INVARIANTS,
  CHAOS_ACCOUNT,
  ORIGIN,
  captureMutationOperationIds,
  createSynced,
  expectSynced,
  openDocuments,
  openRemote,
  openWelcome,
  watchChaosPage,
  type SyncHarness,
} from "./sync-harness"

export function registerSyncChaosTests(harness: SyncHarness): void {
  test("sync retry stays idempotent when response body parsing fails after server commit", async () => {
    const context = await harness.openProfile("chaos-reject-body")
    await harness.signIn(context, "chaos", { reset: true })
    const page = context.pages()[0] ?? await context.newPage()
    const monitor = await watchChaosPage(page)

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

      const updated = "# Committed despite body read failure\n"
      await page.getByRole("textbox", { name: "Text" }).fill(updated)

      const retry = page.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })
      await expect(retry).toBeVisible({ timeout: 15_000 })

      // Server committed revision 2 even though `response.arrayBuffer()` rejected client-side.
      const beforeRetry = await page.request.get(`${ORIGIN}/api/documents/${id}`, {
        headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
      })
      expect(await beforeRetry.json()).toMatchObject({ id, revision: 2, text: updated })

      await retry.click()
      await expectSynced(page, id)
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
      await harness.closeProfile(context)
    }
  })

  test("delayed sync response does not clobber newer local edits typed in flight", async () => {
    const context = await harness.openProfile("chaos-delayed-put")
    await harness.signIn(context, "chaos", { reset: true })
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
      const firstEdit = "# First in-flight edit\n"
      const secondEdit = "# Newer edit typed while first PUT was delayed\n"

      const firstPut = page.waitForRequest(request =>
        request.method() === "PUT" && request.url().endsWith(`/api/documents/${id}`))
      await editor.fill(firstEdit)
      await firstPut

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
      await harness.closeProfile(context)
    }
  })

  test("corrupted 200 JSON receipt triggers retry and converges without error", async () => {
    const context = await harness.openProfile("chaos-corrupt-receipt")
    await harness.signIn(context, "chaos", { reset: true })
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
      await harness.closeProfile(context)
    }
  })

  test("synchronized deletion retry stays idempotent when response body read fails after commit", async () => {
    const context = await harness.openProfile("chaos-delete-reject-body")
    await harness.signIn(context, "chaos", { reset: true })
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
      await harness.closeProfile(context)
    }
  })

  test("catalog discovery faults (503, corrupt JSON, timed-out hang) keep local documents usable and recover", async () => {
    const seedContext = await harness.openProfile("chaos-discovery-seed")
    await harness.signIn(seedContext, "chaos", { reset: true })
    const seedPage = seedContext.pages()[0] ?? await seedContext.newPage()
    const remoteText = "# Remote discovery target\nサーバー上の文書\n"
    await createSynced(seedPage, remoteText)
    await harness.closeProfile(seedContext)

    const context = await harness.openProfile("chaos-discovery-client")
    await harness.signIn(context, "chaos")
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
      // 1) Discovery 503 on startup: local editor remains usable and persists to IndexedDB.
      await openWelcome(page)
      const editor = page.getByRole("textbox", { name: "Text" })
      const localNote = "# Local note during discovery outage\n"
      await editor.fill(localNote)
      await expect(editor).toHaveValue(localNote)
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
      await harness.closeProfile(context)
    }
  })

  test("two-device conflict under delayed and failing PUT preserves both branches", async () => {
    const baseline = "# Conflict chaos baseline\n"
    const deviceAText = "# Device A delayed branch\n"
    const deviceBText = "# Device B fast winner\n"

    const deviceA = await harness.openProfile("chaos-conflict-a")
    const deviceB = await harness.openProfile("chaos-conflict-b")
    await harness.signIn(deviceA, "chaos", { reset: true })
    await harness.signIn(deviceB, "chaos")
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
      await pageA.getByRole("textbox", { name: "Text" }).fill(deviceAText)
      const retryA = pageA.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })
      await expect(retryA).toBeVisible({ timeout: 15_000 })

      await pageB.getByRole("textbox", { name: "Text" }).fill(deviceBText)
      await expectSynced(pageB, id)
      await expect.poll(async () => {
        const response = await pageB.request.get(`${ORIGIN}/api/documents/${id}`, {
          headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
        })
        return response.json()
      }).toMatchObject({ id, revision: 2, text: deviceBText })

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
      await harness.closeProfile(deviceA)
      await harness.closeProfile(deviceB)
    }
  })

  test("adversarial remote payloads preserve data safety invariants without XSS or garbage", async () => {
    const seedContext = await harness.openProfile("chaos-safety-seed")
    await harness.signIn(seedContext, "chaos", { reset: true })
    const seedPage = seedContext.pages()[0] ?? await seedContext.newPage()
    const hostileMarkdown = '# Hostile payload\n<img src=x onerror="window.__chaosXss=1">\n[trap](javascript:window.__chaosXss=1)\n'
    await createSynced(seedPage, hostileMarkdown)
    await harness.closeProfile(seedContext)

    const context = await harness.openProfile("chaos-safety-client")
    await harness.signIn(context, "chaos")
    const page = context.pages()[0] ?? await context.newPage()
    const monitor = await watchChaosPage(page)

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
    const securityChecks = dataSafety({ markers: ["__chaosXss"] })

    try {
      await openWelcome(page)
      expect(faultSession.stats()).toEqual([
        expect.objectContaining({ rule: "catalog-hostile-json-once", injected: 1 }),
      ])
      await monitor.assertClean(securityChecks)

      await page.reload()
      await openDocuments(page)
      const row = page.getByRole("button", { name: "Hostile payload", exact: true })
      await expect(row).toBeVisible({ timeout: 20_000 })
      await row.click()
      await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(hostileMarkdown)

      await monitor.assertClean(securityChecks)
      const xssTriggered = await page.evaluate(() => Boolean((window as unknown as { __chaosXss?: unknown }).__chaosXss))
      expect(xssTriggered).toBe(false)
    } finally {
      await faultSession.dispose()
      await harness.closeProfile(context)
    }
  })

  test("session expiry (401) preserves local edits and 422 rotates operationId", async () => {
    const context = await harness.openProfile("chaos-auth-401-422")
    await harness.signIn(context, "chaos", { reset: true })
    const page = context.pages()[0] ?? await context.newPage()
    const monitor = await watchChaosPage(page)

    const id = await createSynced(page, "# Auth chaos baseline\n")
    const docUrl = new RegExp(`/api/documents/${id}$`)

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

      await harness.signIn(context, "chaos")
      await page.reload()
      await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(editDuring401)
      await expectSynced(page, id)

      // 422 OperationRejected retires the rejected operationId and rotates to a fresh one.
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
        headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
      })
      expect(await remote.json()).toMatchObject({ id, text: editDuring422 })
      await monitor.assertClean()
    } finally {
      await fault401.dispose()
      await fault422?.dispose()
      await harness.closeProfile(context)
    }
  })

  test("browser offline edit persists locally and converges automatically when back online", async () => {
    const context = await harness.openProfile("chaos-offline-recovery")
    await harness.signIn(context, "chaos", { reset: true })
    const page = context.pages()[0] ?? await context.newPage()
    const monitor = await watchChaosPage(page)

    try {
      const id = await createSynced(page, "# Online baseline\n")
      const offlineText = "# Written while browser was offline\n"

      await context.setOffline(true)
      await page.getByRole("textbox", { name: "Text" }).fill(offlineText)
      await expect(page.getByRole("textbox", { name: "Text" })).toHaveValue(offlineText)

      await expect.poll(async () => {
        const records = await scanStoreRecords(page)
        return records.some(record =>
          typeof record.value === "string" && record.value.includes("Written while browser was offline"))
      }, { timeout: 10_000 }).toBe(true)

      const retry = page.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })
      await expect(retry).toBeVisible({ timeout: 15_000 })

      await context.setOffline(false)
      await retry.click()
      await expectSynced(page, id)

      const remote = await page.request.get(`${ORIGIN}/api/documents/${id}`, {
        headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
      })
      expect(await remote.json()).toMatchObject({ id, revision: 2, text: offlineText })
      await monitor.assertClean()
    } finally {
      await context.setOffline(false)
      await harness.closeProfile(context)
    }
  })

  test("server-side D1 failure exercises Worker catch path without leaking internals and recovers", async () => {
    const context = await harness.openProfile("chaos-server-d1")
    await harness.signIn(context, "chaos", { reset: true })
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
            body: await response.text(),
            cacheControl: response.headers()["cache-control"] ?? null,
          })
        }
      })

      const updated = "# Recovered after real Worker D1 exception\n"
      await page.getByRole("textbox", { name: "Text" }).fill(updated)

      const retry = page.locator(".loomark-footer").getByRole("button", { name: "Retry sync" })
      await expect(retry).toBeVisible({ timeout: 15_000 })
      await expect.poll(() => wireResponses.length).toBeGreaterThanOrEqual(1)

      const failed = wireResponses[0]!
      expect(failed.status).toBe(503)
      expect(failed.cacheControl).toBe("no-store")
      expect(JSON.parse(failed.body)).toEqual({ error: "account_unavailable" })
      expect(failed.body).not.toContain("D1_ERROR")
      expect(failed.body).not.toContain("SECRET_SQL_TOKEN")

      await retry.click()
      await expectSynced(page, id)
      expect(operationIds.length).toBeGreaterThanOrEqual(2)
      expect(new Set(operationIds).size).toBe(1)

      const remote = await page.request.get(`${ORIGIN}/api/documents/${id}`, {
        headers: { "X-Loomark-Account": CHAOS_ACCOUNT },
      })
      expect(await remote.json()).toMatchObject({ id, revision: 2, text: updated })
      await monitor.assertClean()
    } finally {
      await harness.closeProfile(context)
    }
  })

  test("exploratory chaos crawl with storage wipe and API faults preserves data safety", async () => {
    test.setTimeout(90_000)
    const result = await chaos({
      baseUrl: `${ORIGIN}/__e2e__/enter?account=chaos&reset=1`,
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
        ...BASE_SAFETY_INVARIANTS,
      ],
    })

    expect(result.report.actions.length).toBeGreaterThan(0)
    expect(result.report.summary.jsExceptions).toBe(0)
    expect(result.report.summary.unhandledRejections).toBe(0)
    expect(result.report.summary.invariantViolations).toBe(0)
    expect(result.passed).toBe(true)
  })

  test("clock skew runtime fault (+24h) does not break sync persistence", async () => {
    const context = await harness.openProfile("chaos-clock-skew")
    await harness.signIn(context, "chaos", { reset: true })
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
      const fired = (await faultSession.runtimeStats())[0]?.fired ?? 0
      expect(fired).toBeGreaterThan(0)
      await monitor.assertClean()
    } finally {
      await faultSession.dispose()
      await harness.closeProfile(context)
    }
  })
}
