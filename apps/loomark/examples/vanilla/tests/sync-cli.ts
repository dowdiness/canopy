import { expect, test, type Page } from "@playwright/test"
import { execFileSync, spawn } from "node:child_process"
import { existsSync } from "node:fs"
import { mkdir, mkdtemp, readFile, readdir, rename, rm, stat, writeFile } from "node:fs/promises"
import { tmpdir } from "node:os"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { ORIGIN, createSynced, expectSynced, openRemote, type SyncHarness } from "./sync-harness"

const executable = resolve(
  dirname(fileURLToPath(import.meta.url)),
  "../../../../../_build/native/release/build/dowdiness/loomark_cli/main/main.exe",
)

const EXIT_CODES = { ok: 0, failed: 1, attention: 2 }

interface Result {
  status: keyof typeof EXIT_CODES
  sent?: string[]
  received?: string[]
  deleted?: { path: string; in: string; copy: string }[]
  attention?: Record<string, unknown>[]
  documents?: Record<string, unknown>[]
  folders?: { path: string; unsent: number }[]
  token?: { scope: string }
  error?: { code: string; retryable: boolean; next: string }
}

/** A computer with its own home, a folder of notes, and the built CLI. */
class Device {
  /** Everything a command printed, to look for secrets in. */
  printed = ""

  private constructor(readonly home: string, readonly folder: string) {}

  static async create(top: string, name: string): Promise<Device> {
    const home = join(top, name)
    const folder = join(home, "my notes")
    await mkdir(folder, { recursive: true })
    return new Device(home, folder)
  }

  get credentials(): string {
    return join(this.home, ".config/loomark/credentials.json")
  }

  get environment(): NodeJS.ProcessEnv {
    // The Worker declares its own variables as part of this type.
    return Object.assign({} as NodeJS.ProcessEnv, { HOME: this.home, PATH: process.env.PATH })
  }

  /** Run a command, and check that its status and exit code say the same. */
  async run(command: string[], input = "", place = this.folder): Promise<Result> {
    const child = spawn(executable, command, { cwd: place, env: this.environment })
    let output = ""
    let errors = ""
    child.stdout.on("data", chunk => { output += String(chunk) })
    child.stderr.on("data", chunk => { errors += String(chunk) })
    child.stdin.end(input)
    const code = await new Promise((done, failed) => child.on("error", failed).on("close", done))
    this.printed += output + errors
    expect(errors).toBe("")
    const result = JSON.parse(output) as Result
    expect(code, output).toBe(EXIT_CODES[result.status])
    if (result.status === "failed") {
      expect(result.error).toMatchObject({
        code: expect.any(String), retryable: expect.any(Boolean), next: expect.any(String),
      })
    }
    return result
  }

  async succeed(command: string[], input = ""): Promise<Result> {
    const result = await this.run(command, input)
    expect(result).toMatchObject({ status: "ok" })
    return result
  }

  write(path: string, text: string): Promise<void> {
    return writeFile(join(this.folder, path), text)
  }

  read(path: string): Promise<string> {
    return readFile(join(this.folder, path), "utf8")
  }

  async notes(): Promise<string[]> {
    const names = await readdir(this.folder, { recursive: true })
    return names.filter(name => name.endsWith(".md")).sort()
  }
}

export function registerCliTests(harness: SyncHarness): void {
  test.describe("CLI", () => {
    let top = ""

    test.beforeEach(async () => { top = await mkdtemp(join(tmpdir(), "loomark-cli-e2e-")) })
    test.afterEach(async () => { await rm(top, { recursive: true, force: true }) })

    async function openAccount(): Promise<{ page: Page; token(scope?: string): Promise<string> }> {
      const context = await harness.openProfile("cli-browser")
      const account = await harness.signIn(context, "primary", { reset: true })
      const page = context.pages()[0] ?? await context.newPage()
      const token = async (scope = "read_write") => {
        const response = await context.request.post(`${ORIGIN}/api/cli-tokens`, {
          headers: { "X-Loomark-Account": account.id, Origin: ORIGIN },
          data: { name: "device", scope, expiresInDays: 30 },
        })
        expect(response.status()).toBe(201)
        return (await response.json() as { secret: string }).secret
      }
      return { page, token }
    }

    const logIn = (device: Device, secret: string) =>
      device.succeed(["login", "--server", ORIGIN], `${secret}\n`)

    test("a browser and two folders stay the same document by document", async () => {
      const { page, token } = await openAccount()
      const id = await createSynced(page, "# Ideas\n\nfrom the browser")
      const a = await Device.create(top, "a")
      const b = await Device.create(top, "b")
      const secrets = [await token(), await token()]
      await logIn(a, secrets[0])
      await logIn(b, secrets[1])

      await a.write("plan.md", "# Plan\n\none\n")
      await mkdir(join(a.folder, "private"))
      await a.write("private/x.md", "hidden from everyone")
      await a.write(".loomarkignore", "private/\n")
      expect((await a.run(["sync"])).attention).toMatchObject([
        { code: "new_folder", files_to_send: ["plan.md"], documents_to_receive: 1 },
      ])
      expect(await a.notes()).toEqual(["plan.md", "private/x.md"])
      expect(await a.succeed(["sync", "--start", a.folder]))
        .toMatchObject({ sent: ["plan.md"], received: ["Ideas.md"] })
      expect((await b.succeed(["sync", "--start", "."])).received?.sort()).toEqual(["Ideas.md", "Plan.md"])
      expect(await b.notes()).toEqual(["Ideas.md", "Plan.md"])

      await test.step("an edit in the browser reaches both folders", async () => {
        const text = "# Ideas\n\nfrom the browser, twice"
        await page.getByRole("textbox", { name: "Text" }).fill(text)
        await expectSynced(page, id)
        for (const device of [a, b]) {
          expect((await device.succeed(["sync"])).received).toEqual(["Ideas.md"])
          expect(await device.read("Ideas.md")).toBe(text)
        }
      })

      await test.step("an edit in a folder reaches the browser and the other folder", async () => {
        await a.write("plan.md", "# Plan\n\none\ntwo\n")
        expect((await a.run(["read"])).documents).toMatchObject([
          { path: "Ideas.md", title: "Ideas", state: "synced" },
          { path: "plan.md", title: "Plan", state: "changed" },
        ])
        expect((await a.succeed(["sync"])).sent).toEqual(["plan.md"])
        await openRemote(page, "Plan", "# Plan\n\none\ntwo\n")
        expect((await b.succeed(["sync"])).received).toEqual(["Plan.md"])
      })

      await test.step("a conflict keeps both texts until a person merges them", async () => {
        await a.write("plan.md", "# Plan\n\none on Friday\ntwo\n")
        await b.write("Plan.md", "# Plan\n\none\ntwo\nthree\n")
        await b.succeed(["sync"])
        const conflict = {
          code: "conflict", path: "plan.md", recovery: "plan.recovery.md",
          changes: [{ old: "one", new: "one on Friday" }],
        }
        expect((await a.run(["sync"])).attention).toMatchObject([conflict])
        expect((await a.run(["sync"])).attention).toMatchObject([conflict])
        expect(await a.read("plan.md")).toBe("# Plan\n\none\ntwo\nthree\n")
        expect(await a.read("plan.recovery.md")).toBe("# Plan\n\none on Friday\ntwo\n")
        await a.write("plan.md", "# Plan\n\none on Friday\ntwo\nthree\n")
        await rm(join(a.folder, "plan.recovery.md"))
        await a.succeed(["sync"])
        await b.succeed(["sync"])
        expect(await b.read("Plan.md")).toBe("# Plan\n\none on Friday\ntwo\nthree\n")
      })

      await test.step("a deletion reaches every side and leaves a copy", async () => {
        await rename(join(a.folder, "plan.md"), join(a.folder, "kept.md"))
        await rm(join(a.folder, "Ideas.md"))
        const [deletion] = (await a.succeed(["sync"])).deleted ?? []
        expect(deletion).toMatchObject({ path: "Ideas.md", in: "cloud" })
        expect(await readFile(deletion.copy, "utf8")).toBe("# Ideas\n\nfrom the browser, twice")
        expect((await b.succeed(["sync"])).deleted).toMatchObject([{ path: "Ideas.md", in: "folder" }])
        expect(await b.notes()).toEqual(["Plan.md"])
        await page.goto("/")
        await expect(page.getByRole("button", { name: "Ideas", exact: true })).toHaveCount(0)
      })

      for (const secret of secrets) expect(a.printed + b.printed).not.toContain(secret)
    })

    test("a lost response, a remade folder and a read-only token lose nothing", async () => {
      const { page, token } = await openAccount()
      const a = await Device.create(top, "a")
      await logIn(a, await token())
      await a.write("note.md", "# Note")
      await a.succeed(["sync", "--start", "."])

      await a.write("note.md", "# Note\n\nlost")
      await page.request.post(`${ORIGIN}/__e2e__/mutation-faults`, { data: { faults: ["lose-response"] } })
      expect((await a.run(["sync"])).error).toMatchObject({ code: "server_unavailable", retryable: true })
      await a.write("note.md", "# Note\n\nlost, then more")
      expect((await a.succeed(["sync"])).sent).toContain("note.md")
      expect(await a.notes()).toEqual(["note.md"])
      await openRemote(page, "Note", "# Note\n\nlost, then more")

      const mark = await a.read(".loomark.json")
      await rm(a.folder, { recursive: true })
      await mkdir(a.folder)
      await a.write(".loomark.json", mark)
      expect((await a.run(["sync"])).error).toMatchObject({ code: "folder_remade" })
      expect((await a.succeed(["sync", "--start", "."])).received).toEqual(["Note.md"])

      await logIn(a, await token("read"))
      await a.write("Note.md", "# Note\n\nmine")
      expect((await a.run(["sync"])).attention).toMatchObject([{ code: "read_only_token", path: "Note.md" }])
      await openRemote(page, "Note", "# Note\n\nlost, then more")
      expect((await a.succeed(["whoami"])).folders).toMatchObject([{ path: a.folder, unsent: 1 }])
      expect((await a.succeed(["logout"])).folders).toMatchObject([{ path: a.folder, unsent: 1 }])
      expect((await a.run(["sync"])).error).toMatchObject({ code: "not_logged_in" })
      expect(await a.run(["whoami"])).toMatchObject({
        status: "failed", folders: [{ path: a.folder }], error: { code: "not_logged_in" },
      })
    })

    test("a token is kept privately, never shown, and ended by logout", async () => {
      const { page, token } = await openAccount()
      const device = await Device.create(top, "a")
      const secret = await token("read")
      expect((await device.run(["login", secret])).error).toMatchObject({ code: "invalid_arguments" })
      expect((await device.run(["login", "--server", ORIGIN])).error).toMatchObject({ code: "no_token" })
      expect(existsSync(device.credentials)).toBe(false)

      await test.step("a terminal does not show what is typed", async () => {
        // `script` gives the command a terminal; the token is typed once asked for.
        const child = spawn(
          "script",
          ["-qec", `"${executable}" login --server ${ORIGIN}`, "/dev/null"],
          { cwd: device.folder, env: device.environment },
        )
        let screen = ""
        let typed = false
        child.stdout.on("data", chunk => {
          screen += String(chunk)
          if (!typed && screen.includes("hidden:")) {
            typed = true
            child.stdin.write(`${secret}\n`)
          }
        })
        expect(await new Promise(done => child.on("close", done)), screen).toBe(0)
        expect(screen).toContain('"status":"ok"')
        device.printed += screen
      })

      expect((await stat(device.credentials)).mode & 0o777).toBe(0o600)
      expect((await stat(dirname(device.credentials))).mode & 0o777).toBe(0o700)
      expect((await device.succeed(["whoami"])).token).toMatchObject({ scope: "read" })

      await device.succeed(["sync", "--start", "."])
      const state = join(device.home, ".local/share/loomark")
      const open = execFileSync("find", [state, "-perm", "/077"], { encoding: "utf8" })
      expect(open).toBe("")

      await device.succeed(["logout"])
      expect(existsSync(device.credentials)).toBe(false)
      const answer = await page.request.get(`${ORIGIN}/api/account`, {
        headers: { Authorization: `Bearer ${secret}` },
      })
      expect(answer.status()).toBe(401)
      expect(device.printed).not.toContain(secret)
    })
  })
}
