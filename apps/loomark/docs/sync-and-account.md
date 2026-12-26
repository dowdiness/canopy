# Sync, Authentication, and Replica Storage

Loomark pairs local-first IndexedDB persistence with an optional cloud sync service powered by Cloudflare Workers, D1, and Google OAuth (via Better Auth).

- For a high-level product introduction and philosophy, see the [Loomark README](../README.md).
- For client-side UI and DOM architecture, see [architecture.md](architecture.md).
- For deployment and production verification, see [production.md](production.md).
- For the full document map, see [Documentation Index](README.md).

This guide details how Loomark coordinates authentication, background replication, causal consistency, and divergence recovery without disrupting active editing.

---

## Table of Contents

1. [System Boundary and Responsibilities](#1-system-boundary-and-responsibilities)
2. [Google Sign-In and Page Departure Lifecycle](#2-google-sign-in-and-page-departure-lifecycle)
3. [Document State and the Next Step](#3-document-state-and-the-next-step)
4. [Conflict Handling and Divergence Recovery](#4-conflict-handling-and-divergence-recovery)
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
only saving failures, sync failures, conflicts, pending remote deletion, and
available recovery or update actions. A sync failure says **Saved on this device.
Sync failed.** only when the current text is locally stored; otherwise it says
**Sync failed.** Replica persistence failures retain **Retry saving** even after
logout or when account lookup is unavailable. Account lookup failures retain
**Check account connection** without presenting the user as signed out.

Sign-in shows **Signing in…** with **Cancel sign-in** until
navigation begins. During account lookup the account control is disabled;
logout failures retain the account name and **Retry sign-out**.

When a user clicks **Login with Google**, Loomark guarantees that local work is safely committed before navigating away:

1. **Local Saving:** Pending edits are flushed to IndexedDB across both Source and Replica lanes, without waiting for remote sync. If saving fails, navigation aborts, the editor stays interactive, and a retry button appears. If the user continues typing while departure is pending, the new edits immediately cancel departure to avoid losing keystrokes.
2. **Cancellation:** Until browser navigation physically starts, clicking **Cancel sign-in** abandons the OAuth flow and returns focus to the editor (or preview tab). Any background save already in flight continues quietly.
3. **Dispatch:** Once the browser initiates the redirect to Google, subsequent edits or delayed account checks cannot cancel navigation.
4. **BFCache & Restoration:** If the user returns from Google via the browser's Back/Forward cache (`pageshow.persisted`), Loomark releases the departure lock and refreshes the user session without reloading or resetting the active editor.

[Sign-in](../internal/sign_in/sign_in.mbt) owns progression and available
operations; [app integration](../app/sign_in.mbt) connects its decisions to
storage, authentication, and browser actions. Cancellation ends the user's
intent, not an outstanding authorization request: its eventual response must
still be consumed, but cannot navigate without a current sign-in waiting for it.

`internal/sync.Session` is the single source of truth for user sessions, checked via `/api/account`. Logging out transitions through `Revoking` (or `LogoutUnconfirmed` on network uncertainty). A confirmed logout hides remote account documents immediately but preserves all local documents and keeps the active editor open.

---

## 3. Document State and the Next Step

[`modules/sync-store/core`](../../../modules/sync-store/core) decides everything about storing and synchronizing. It holds facts about each document (`Doc` in `types.mbt`):

- **What the person wants:** the text, its Change time, and whether they deleted it.
- **What the device has:** the stored record, and the write that is under way. There is at most one write per document.
- **What the cloud has:** the baseline, which is the last revision and text both sides agreed on; the change that was decided on but has no answer yet (`pending`); and a newer version that waits to be accepted.
- **Why the next step waits:** the person is typing, a write failed, the network gave no answer, a request is on its way, or a newer revision has to be read first.

An event, such as an edit or an answer, only updates facts. [`next_step.mbt`](../../../modules/sync-store/core/next_step.mbt) alone then starts the next local write and the next request of a document; only opening a document that is not on this device yet starts its own. What the screen shows (`Saved`, `Sending`, `UpdateAvailable` and so on) is computed from the facts and never stored.

- **Stored record:** `StoredDoc` is what storage keeps: the text, the Change time, a deletion flag, and for a document of an account the baseline and the pending change. `codec.mbt` writes it as JSON under `doc/` or, per account, `replica/`. The form cannot change, or stored documents no longer decode.
- **Store before sending:** A change is stored as `pending` before it is sent, so a restart sends the same operation again. If that write fails, the change is not sent.
- **Atomic Promotion:** Starting sync replaces the local-only record with the account's record in one IndexedDB transaction.
- **Autosave:** Edits are stored 300 ms after the last one, or when the page is hidden. An edit during a write is stored after it. Returning to the stored text also restores its Change time, so nothing is written.
- **Retries:** A failed write or a missing answer is tried again at the autosave after the next edit, when the person asks for it, or when the account is checked again, and never in a loop.

---

## 4. Conflict Handling and Divergence Recovery

When both the local device and the server receive independent edits, Loomark never silently overwrites either side. Instead, it branches:

1. **Divergence Detection:** After an HTTP 409, or when the list shows a newer revision, the client reads the document. It is a conflict if the cloud text differs both from the local text and from the last text both sides agreed on. If the cloud still has the agreed text, as after a move, only the revision is new: the client takes it over and sends the edit. While a change has no answer, the document is not read: the text in the cloud may be that change, or somebody may have taken it back. The change is sent again first, and its answer tells.
2. **Atomic Fork:** The client generates a fresh UUID, forks the local edits into a new local-only recovery document, and advances the original identity to track the server's branch.
3. **Zero Interruption:** The editor continues in the recovery document at once. Selection, text composition, and native undo history stay mounted. Until the transaction has stored both documents, they are only stored together, and the original is not read again.

### Synchronized Deletions

Deleting a synced document only changes what the person wants. The same steps then store it and send it:

- The editor moves on to another document at once. Recent documents show the deletion until it is stored on this device. If that fails, the document stays, and the person is told.
- A change that has no answer yet is resolved before the deletion is sent.
- If the server refuses the deletion because the document has a newer revision, the document is read. The deletion is sent again when the text is still the one that was deleted here. A document that somebody edited comes back with their text, and edits that were never sent are kept in a recovery document.
- Once the cloud does not have the document any more, the client removes the record from the device.

---

## 5. Network Protocol and Invariants

- **Idempotent Operations:** Every change carries an operation ID, which the server answers in the same way however often it is sent. A document has at most one request on its way, and an answer nobody waits for is ignored.
- **Decoupled Catalog:** The remote catalog (document listing) is transient and stored in memory, not in IndexedDB. It stores a lightweight 80-character Markdown lead rather than full document bodies.
- **Lazy Remote Reads:** Clicking a remote-only document fetches its body on demand. The document joins the workspace, and the editor opens it, once it is stored on this device. Syncing another document does not cancel the selection.
- **Late reads:** A read of an older revision than the known one is ignored. An answer that arrives after signing out still tells whether a change was accepted, but a text that was read is not used.
- **Oversized text (HTTP 413):** Sync of the document pauses while it has the refused text. A different text is sent. A deletion can always proceed.
- **Reused operation ID (HTTP 422):** Loomark retires the rejected ID and sends the change under a new one. A pending deletion remains a deletion.
- **Interrupted delivery:** When the outcome is uncertain, Loomark retries the same operation ID with the same text on reconnection. Text typed since then follows once the answer is known.
- **Paths:** A document can have a path, such as `notes/plan.md`: where its file is in the synced folders. The list and the document carry it, as `null` when there is none. A `PUT` sends the text, the path, or, for a new document only, both; the server keeps what is not sent. A move raises the revision but not the Change time. Two documents of an account cannot have the same path, ignoring the case of ASCII letters. The server answers 409 `revision_conflict` to a taken path, and a deleted document gives its path up. [`DocumentPath`](../../../modules/sync-store/protocol/ids.mbt) is the only place that decides which paths are valid. The browser ignores paths, and nothing sends one yet.
- **Stored changes:** A device stores the change it is about to send as a `PendingOp`: a text or a deletion. Its JSON cannot change, or stored documents no longer decode and disappear. `Operation` is what the server is asked, and is free to change with the server.

---

## 6. API Access and CLI Tokens

A request comes either from a signed-in browser or from the holder of a
[CLI token](../CONTEXT.md#5-multi-device-synchronization--conflict-recovery).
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
browser's replicas. The reasons for its rules are in the
[design](../../../docs/archive/2026-12-25-loomark-cli-sync-design.md).

- [`decide`](../../loomark-cli/folder/rules.mbt) compares three texts: the file,
  the cloud, and what both last agreed on. It has no I/O.
- [`synchronize`](../../loomark-cli/folder/sync.mbt) applies it to every document.
  It knows the disk and the server only as the traits `Folder` and `Cloud`, so
  the [simulation](../../loomark-cli/folder/simulation_wbtest.mbt) runs the same
  code against made-up ones, cut off after any change.

Invariants to keep:

- A file counts as deleted only when it is known to be missing, and a document
  only when the server answers `deleted: true`. What cannot be read is neither.
- The order of writing is: copy or Recovery, then the file, then the record of
  the document. A run can stop between any two.
- A change is recorded before it is sent. If its answer is lost, the next run
  does not send it again. The text in the cloud tells whether it arrived. If it
  did not, the current file counts.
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
NEW_MOON_MOD=0 moon test --target js \
  -p dowdiness/loomark/server/internal/access \
  dowdiness/loomark_doc/cli_token \
  dowdiness/sync_store/protocol
```

The CLI has its own tests, and `./scripts/test-loomark-sync-e2e.sh` runs the
built CLI with a browser and two folders:

```bash
NEW_MOON_MOD=0 moon test --target native apps/loomark-cli/folder
```

Integration tests verify Worker lifecycle, request replay, conflict branching, and multi-account isolation against local D1 and Better Auth mock sessions without requiring live Google credentials.
