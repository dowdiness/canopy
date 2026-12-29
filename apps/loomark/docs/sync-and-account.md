# Sync, Authentication, and Replica Storage

Loomark pairs local-first IndexedDB persistence with an optional cloud sync service powered by Cloudflare Workers, D1, and Google OAuth (via Better Auth).

- For a high-level product introduction and philosophy, see the [Loomark README](../README.md).
- For client-side UI and DOM architecture, see [architecture.md](architecture.md).
- For deployment and production verification, see [production.md](production.md).
- For the full document map, see [Documentation Index](README.md).

This guide details how Loomark coordinates authentication, background replication, causal consistency, and conflicts without disrupting active editing.

---

## Table of Contents

1. [System Boundary and Responsibilities](#1-system-boundary-and-responsibilities)
2. [Google Sign-In and Page Departure Lifecycle](#2-google-sign-in-and-page-departure-lifecycle)
3. [Document State and the Next Step](#3-document-state-and-the-next-step)
4. [Conflicts](#4-conflicts)
5. [Network Protocol and Invariants](#5-network-protocol-and-invariants)
6. [API Access and CLI Tokens](#6-api-access-and-cli-tokens)
7. [Synced Folders](#7-synced-folders)
8. [Testing the Sync Stack](#8-testing-the-sync-stack)

---

## 1. System Boundary and Responsibilities

Loomark splits authentication and storage across TypeScript and MoonBit:

- **Authentication & Worker Dispatch (TypeScript):** Better Auth handles Google OAuth handshakes and session cookies. Configuration and routing stay in TypeScript.
- **Server Domain Logic (MoonBit):** `server/api/` is the only entry from JavaScript: it identifies the caller, asks for permission, performs the action, and encodes the answer. `server/internal/access/` holds the whole access policy without I/O. `server/internal/cli_tokens/` stores CLI tokens, and [`cli_token`](../../../modules/loomark-doc/cli_token/token.mbt) defines them and their JSON for the server, the browser and the CLI. `server/internal/document_store/` manages one account's documents: typed queries, revision checks, tombstones, and durable retry receipts.
- **Platform Bindings:** Typed HTTP, D1 database, and Web Crypto interfaces live in [`worker-platform`](../../../modules/worker-platform/README.md), built on the project's shared `js_ffi` bridge.
- **Data Isolation:** Client documents and authentication sessions share a single D1 database, strictly scoped by authenticated user ID.

The server compiles independently from the browser client.

---

## 2. Google Sign-In and Page Departure Lifecycle

The **Login with Google** button in More actions uses a white pill-shaped
surface, a fine border, and a locally served Google mark. Retry sign-in keeps
the same treatment; Cancel sign-in and sign-out remain neutral account controls.
Normally the menu shows account and document operations, not saving or sync
progress. Signed-out users see the login button; signed-in users see their name
and Sign out on both desktop and mobile. A local document keeps its explicit
Sync action when eligible. There is no Account heading or signed-out label.

The footer remains the home for routine local saving feedback. The menu shows
only saving failures, sync failures, pending remote deletion, and
available update actions. A sync failure says **Saved on this device.
Sync failed.** only when the current text is locally stored; otherwise it says
**Sync failed.** Replica persistence failures retain **Retry saving** even after
logout or when account lookup is unavailable. Account lookup failures retain
**Check account connection** without presenting the user as signed out.

Sign-in shows **Signing in…** with **Cancel sign-in** until
navigation begins. During account lookup the account control is disabled;
logout failures retain the account name and **Retry sign-out**.

When a user clicks **Login with Google**, Loomark guarantees that local work is safely committed before navigating away:

1. **Local Saving:** Pending edits are flushed to IndexedDB without waiting for remote sync. If saving fails, navigation aborts, the editor stays interactive, and a retry button appears. If the user continues typing while departure is pending, the new edits immediately cancel departure to avoid losing keystrokes.
2. **Cancellation:** Until browser navigation physically starts, clicking **Cancel sign-in** abandons the OAuth flow and returns focus to the editor (or preview tab). Any background save already in flight continues quietly.
3. **Dispatch:** Once the browser initiates the redirect to Google, subsequent edits or delayed account checks cannot cancel navigation.
4. **BFCache & Restoration:** If the user returns from Google via the browser's Back/Forward cache (`pageshow.persisted`), Loomark releases the departure lock and refreshes the user session without reloading or resetting the active editor.

[Sign-in](../internal/sign_in/sign_in.mbt) owns progression and available
operations; [app integration](../app/sign_in.mbt) connects its decisions to
storage, authentication, and browser actions. Cancellation ends the user's
intent, not an outstanding authorization request: its eventual response must
still be consumed, but cannot navigate without a current sign-in waiting for it.

`Session` in [`types.mbt`](../../../modules/sync-store/core/types.mbt) is the single source of truth for user sessions, checked via `/api/account`. Signing out transitions through `SigningOut` (or `SignOutFailed` on network uncertainty). A confirmed sign-out hides the documents of the account but keeps them on the device, and keeps the active editor open. Once somebody else signs in, the editor leaves a document of the account before, and nothing can be done with that document until its account is back.

---

## 3. Document State and the Next Step

[`modules/sync-store/core`](../../../modules/sync-store/core) decides everything about storing and synchronizing. It knows up to three copies of each document (`Doc` in `types.mbt`), also of those that only the cloud has:

- **What the person wants** (`wanted`): the text, its Change time, whether they deleted it, and for a document of an account the baseline and the change that is being sent. The baseline is the last revision and text that the device and the cloud agreed on.
- **What the device has** (`stored`): the record that this tab last saw there. Other tabs store the same documents, so there may be another one by now.
- **What the cloud has** (`cloud`): the newest that is known of it. The list tells only the revision and the first lines, so the text is read when it is needed.

It also keeps what the document would be if the person had done nothing since the last write (`untouched`): what is stored, with what was taken from the cloud. The difference to `wanted` is what the person did in this tab, and only that is done to a record of another tab.

Beside them it keeps what is under way or failed: at most one write and one request per document.

An event, such as an edit or an answer, only changes these facts. `advance` in [`next_step.mbt`](../../../modules/sync-store/core/next_step.mbt) then compares the copies and starts what makes them equal; nothing else starts a write, a change or a read, except the first download of a document, which the application asks for. What the screen shows (`Saved`, `Sending`, `UpdateAvailable` and so on) is computed from the facts and never stored.

- **Stored record:** `Record` is what storage keeps, as JSON under the document's ID. What cannot be read, such as what an earlier version stored, stays in the database and keeps no document from opening. Notes tells how many such items there are and saves them to a file. A write to the key of one first moves it to `unreadable/<key>/<UUID>`, in the same transaction (`indexed_db.mbt`).
- **Conditional write:** A write names the record that it replaces. Storage looks and writes in one transaction. If another tab stored something else meanwhile, storage leaves it and answers with it, and the core reconciles (section 4). After a write that changed something, the ID goes to the other tabs over a `BroadcastChannel`. A tab that hears it repeats its last write, which changes nothing unless something else is there. A tab that is shown again reads everything, to find what it did not hear of. Losing a message therefore never loses a text; it only delays what the tab shows.
- **Store before sending:** A change becomes part of the record before it is sent, so a restart sends the same operation again. If that write fails, the change is not sent.
- **Autosave:** Edits are stored 300 ms after the last one, or when the page is hidden. Until then nothing of the document is written, no new change is sent, and nothing is merged. Returning to the stored text also restores its Change time, so nothing is written.
- **Retries:** A failed write or a missing answer is tried again at the autosave after the next edit, when the person asks for it, or when the account is checked again, and never in a loop.

---

## 4. Conflicts

A document can change in two places at once: in two tabs of one browser, or on this device and in the cloud. Both cases follow one rule, and neither adds a document. The decisions are pure functions: `reconcile` for tabs, `Record::compared_with` for the cloud, and `merge` for the lines of both.

1. **Three texts are compared:** what both sides last agreed on, the text here, and the text there. If only one side changed, its text counts.
2. **Different lines are both kept.** Of a line that both changed, the one here counts, so the line that is being written never changes on the screen. **The other version of that line is lost.** Neighboring lines count as one change if their number changed too. Two insertions in one place are both kept, first theirs.
3. **Writing counts more than deleting.** If one tab deletes a document and another has text in it that is not stored yet, the document stays, and a deletion that was not sent yet is not sent. For a deletion in the cloud, the person decides.
4. **When:** For the cloud, after an HTTP 409, or when the list shows a newer revision and there are unsent edits. Without unsent edits, `Open update` offers the newer text. Another tab's text is shown without asking, because it is the same person on the same device. While a change has no answer, the document is not read: the text in the cloud may be that change, or somebody may have taken it back. The change is sent again first, and its answer tells.
5. **On the screen:** `Replaced` tells the application that the mounted document has another text. The text area stays, and the caret keeps its line (`moved_place`); the browser forgets its undo history. During an IME composition, what would replace the text waits until the composition ends.

Every tab talks to the cloud by itself. A change is part of the stored record, so two tabs send the same operation, which the server accepts once.

### Synchronized Deletions

Deleting a synced document only changes what the person wants. The same steps then store it and send it:

- The editor moves on to another document at once. Recent documents show the deletion until it is stored on this device. Until then a newer version is not taken over either. If the deletion cannot be stored, the document stays as it was, and the person is told.
- A change that has no answer yet is resolved before the deletion is sent.
- If the server refuses the deletion because the document has a newer revision, the document is read. The deletion is sent again when the text is still the one that was deleted here. A document that somebody edited comes back with their text.
- Once the cloud does not have the document any more, the client removes the record from the device.

---

## 5. Network Protocol and Invariants

- **One form of a change:** An [`Operation`](../../../modules/sync-store/protocol/types.mbt) creates, saves, moves or deletes a document. Its JSON is the same in the storage of the browser and in the `PUT` that sends it.
- **Idempotent Operations:** Every change carries an operation ID, which the server answers in the same way however often it is sent. A document has at most one request on its way, and an answer nobody waits for is ignored. A `401` or `account_changed` says nothing about an earlier attempt, so the operation keeps its ID.
- **Decoupled Catalog:** The remote catalog (document listing) is transient and stored in memory, not in IndexedDB. It stores a lightweight 80-character Markdown lead rather than full document bodies.
- **Lazy Remote Reads:** Clicking a remote-only document downloads its text (`Workspace::download`). From the moment the text arrives, it is a document of this device like every other: the editor opens it, and it is saved. If the list shows a newer revision before that, the newer one is read instead. A failed download is tried again only by the person, or when the account is found again after it could not be checked.
- **Where the person is:** Only the application knows it, not the core. `Place` in [`place.mbt`](../app/place.mbt) says what is in front and which document is waited for. The URL and the browser history follow from it. After every event, `settle` decides whether to wait, to download the document, to show it, or to go back to the index because it does not exist. It rests during IME composition, while a deletion is being confirmed, and while a file that the person chose is being imported. Choosing something else ends the waiting, not the download, so that document is on the device afterwards, unless the list shows a newer revision before its text arrives. A document chosen beside the text is also given up when the account cannot be checked.
- **Document URLs:** `#/d/<ID>` names every document, wherever it is stored. When a document is not on this device, the account and the list decide whether it exists. Any other fragment goes to the index.
- **Late answers:** Every read, change, list and account check has a number, and only the answer to the current one counts. The number of an account check is part of the session, so a check from before signing out does not sign in again. An answer that arrives after signing out still tells whether a change was accepted.
- **Contradictions:** A read that is older than the list, or that shows nothing new after a 409, counts as no answer. So a server that contradicts itself is not asked in a loop.
- **Oversized text (HTTP 413):** Sync of the document pauses while it has the refused text. A different text is sent. A deletion can always proceed.
- **Interrupted delivery:** When the outcome is uncertain, Loomark retries the same operation ID with the same text on reconnection. Text typed since then follows once the answer is known.
- **Paths:** A document can have a path, such as `notes/plan.md`: where its file is in the synced folders. The list and the document carry it, if there is one. A change sends the text, the path, or, for a new document only, both; the server keeps what is not sent. A move raises the revision but not the Change time. Two documents of an account cannot have the same path, ignoring the case of ASCII letters. The server answers 409 `revision_conflict` to a taken path, and a deleted document gives its path up. [`DocumentPath`](../../../modules/sync-store/protocol/ids.mbt) is the only place that decides which paths are valid. The name of a Recovery is not valid. The browser ignores paths; only synced folders send them (section 7).

---

## 6. API Access and CLI Tokens

A request comes either from a signed-in browser or from the holder of a
[CLI token](../CONTEXT.md#5-multi-device-synchronization--conflicts).
`identify_caller` in [`api.mbt`](../server/api/api.mbt) decides who asks, and
`Caller::authorize` in [`access`](../server/internal/access/caller.mbt) what they
may do:

- **The `Authorization` header wins.** When it is present, the cookie is never
  consulted. A malformed, unknown, expired, or revoked token is 401
  `invalid_token`, even in a signed-in browser.
- **Only a verified token skips the `Origin` check.** A browser attaches its
  cookie to every request, so changes made with a sign-in must come from
  Loomark's own origin (403 `origin_not_allowed`).
- **Every request names its account** in `X-Loomark-Account`, except
  `GET /api/account`. A mismatch is 409 `account_changed`, before any 403.
- **Scope.** A `read` token cannot change documents (403 `read_only_token`). A
  token can revoke itself, whatever its scope, and cannot otherwise manage
  tokens (403 `token_cannot_manage_tokens`).

| Request | Credential | Answer |
|---|---|---|
| `GET /api/account` | either | `{id, name}`, plus `token` for a CLI token |
| `GET /api/cli-tokens` | sign-in | `{tokens}`: usable tokens, newest first |
| `POST /api/cli-tokens` | sign-in | 201 `{secret, token}` from `{name, scope, expiresInDays}` |
| `DELETE /api/cli-tokens/:id` | sign-in, or that token itself | `{id}`, for a sign-in also when the account has no such token |

A token is `{id, name, scope, createdAt, expiresAt, lastUsedAt}`. An account can
have ten usable tokens (409 `token_limit_reached`), each lasting 1 to 365 days.
Clients branch on the error code, since one status has several meanings.

Invariants to keep:

- D1 stores only the secret's SHA-256. The secret appears once, in the creation
  answer, and never in a URL or log.
- A row that has not expired is a usable token; revoking deletes the row. Each
  request looks it up in D1. Do not cache the result or read it through
  `withSession`, which may use a replica: revocation would no longer be immediate.
- Do not enable Better Auth's `bearer` plugin. It would accept `Authorization`
  as an unrestricted session.
- In the browser, the secret lives only in the open
  [CLI tokens panel](../internal/cli_token_panel/panel.mbt). An answer counts only
  for the visit that asked, so a late one cannot show a secret after the panel
  closed or the account changed.
- The panel also closes, discarding the secret, when the browser restores a
  page it had kept, as Back does.
- A change is never retried. When its outcome is unknown, the panel lists the
  tokens again, so a token whose secret was lost shows up and can be revoked.
- `lastUsedAt` is precise to the hour and only informs people. Failing to record
  it does not fail the request.

---

## 7. Synced Folders

[`apps/loomark-cli`](../../loomark-cli/HELP.md) keeps a folder of Markdown files
and an account the same. It uses the API above and
[`sync-store/protocol`](../../../modules/sync-store/protocol), and nothing of the
browser's replicas. The reasons for its rules are in the designs of
[the sync](../../../docs/archive/2026-12-25-loomark-cli-sync-design.md) and of
[the paths](../../../docs/archive/2026-12-26-loomark-document-path-design.md).

- [`decide`](../../loomark-cli/folder/rules.mbt) compares three texts: the file,
  the cloud, and what both last agreed on. It has no I/O.
  `compare_paths` beside it does the same with three paths. When both sides moved
  a document, the cloud wins, because no text is lost.
- [`synchronize`](../../loomark-cli/folder/sync.mbt) applies both to every document.
  It knows the disk and the server only as the traits `Folder` and `Cloud`, so
  the [simulation](../../loomark-cli/folder/simulation_wbtest.mbt) runs the same
  code against made-up ones, cut off after any change.

A run goes in this order:

1. Finish what an earlier run left: a move of a file, or a change without an answer.
2. Find files that have another name now. If something is missing here, a file with
   the path and the text of a cloud document is that document, for example after
   `git pull`. Only then are the files that are left compared with the missing ones.
3. Documents whose file is gone, or that were deleted in the cloud, by text alone.
   This frees places. A file that comes back is written where it was.
4. The paths of the other documents, then their texts. A document waits until the
   place it goes to is free. If documents wait for each other in a ring, one file
   gets another name for a moment, which is not sent.
5. Cloud documents that have no file here yet. A file at the path of one becomes
   that document, and a different text is kept as a Recovery. Those without a path
   come last. They are linked to a file with the same text, or named after their
   heading.
6. The files that are left, as new documents.

Invariants to keep:

- A file counts as deleted only when it is known to be missing, and a document
  only when the server answers `deleted: true`. What cannot be read is neither.
- The order of writing is: copy or Recovery, then the file, then the record of
  the document. A run can stop between any two.
- A change is recorded before it is sent. If its answer is lost, the next run
  does not send it again. The text in the cloud tells whether it arrived. If it
  did not, the current file counts.
- Where a file goes is recorded before it is moved. Otherwise, after a run that was
  cut short, an edited file would look deleted.
- A move says nothing about the text, so the agreed revision stays. Taking the new
  one would hide an edit from another device.
- [`place_of`](../../loomark-cli/folder/places.mbt) finds every place for a file
  that comes from the cloud. It takes the spelling that the disk has and follows no
  links, so nothing is written outside the folder. A move never overwrites a file.
- Sync adds a number only to a name that it makes from a heading. For any other path
  that is taken, it reports the file here that
  is in the way as `path_taken`, and the texts go on.
- Only the folder itself holds `.loomark.json`; everything else that a device
  remembers is under `${XDG_DATA_HOME:-~/.local/share}/loomark`. A folder whose
  `.loomark.json` is missing or has another ctime is refused, because its missing
  files would count as deleted.

---

## 8. Testing the Sync Stack

From `apps/loomark`:

```bash
# Run server test suites with local D1 simulation
npm run test:server
npm run typecheck:server

# Run targeted MoonBit package tests
moon test --target js \
  -p dowdiness/loomark/server/internal/access \
  dowdiness/loomark_doc/cli_token \
  dowdiness/sync_store/protocol
```

The CLI has its own tests, and `./scripts/test-loomark-sync-e2e.sh` runs the
built CLI with a browser and two folders:

```bash
moon test --target native apps/loomark-cli/folder
```

Integration tests verify Worker lifecycle, request replay, conflicts, and multi-account isolation against local D1 and Better Auth mock sessions without requiring live Google credentials.
