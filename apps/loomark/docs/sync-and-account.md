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
3. [Replica Persistence and State Machine](#3-replica-persistence-and-state-machine)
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

## 3. Replica Persistence and State Machine

In addition to standard local `source/v1` records, the client repository manages account-scoped `replica/` records in IndexedDB:

- **Record Layout:** Replicas use a length-prefixed string format containing a compact JSON header (revision, IDs, state flags) followed by raw, unescaped text. This avoids the CPU and memory cost of JSON-encoding large documents on every autosave.
- **Causal State Machine:** Replicas follow an explicit lifecycle:
  $$\text{Live} \ (\text{Ready} \mid \text{Sending} \mid \text{Available} \mid \text{Diverged}) \longrightarrow \text{Deleting} \longrightarrow \text{Tombstone}$$
- **Atomic Promotion:** Starting sync converts a local-only `source/v1` document into a `replica/` record in a single IndexedDB transaction.
- **Save Admission:** Typing never triggers immediate serialization. Edits accumulate until Loomark's autosave heuristics (250 ms quiet time, a non-restarting 2,000 ms maximum-wait timer when it can be processed, or tab hide) declare the window eligible. At most one IndexedDB replica write runs at any time; newer edits coalesce behind it.

Returning text back to its acknowledged baseline cancels an obsolete failed save and restores the clean state without making unnecessary writes.

---

## 4. Conflict Handling and Divergence Recovery

When both the local device and the server receive independent edits, Loomark never silently overwrites either side. Instead, it branches:

1. **Divergence Detection:** After an HTTP 409, or when the list shows a newer revision, the client reads the document. It is a conflict if the cloud text differs both from the local text and from the last text both sides agreed on. If the cloud still has the agreed text, as after a move, only the revision is new: the client takes it over and sends the edit. While the answer to a sent change is missing, that text counts as a conflict too, since somebody may have taken the change back.
2. **Atomic Fork:** The client generates a fresh UUID, forks the local edits into a new local-only recovery document, and advances the original identity to track the server's branch.
3. **Zero Interruption:** While the fork transaction runs in IndexedDB, the active editor enters a private `Forking` state. Selection, text composition, and native undo history stay fully mounted and uninterrupted. Subsequent edits flow into ordinary persistence once the fork commits.

### Synchronized Deletions

Deleting a synced document enters a durable `Deleting` state:
- An open target remains visible with editing disabled, while a non-open target shows progress in Recent documents, until deletion commits to local IndexedDB.
- A newer revision that arrives before the deletion is stored on the device is not applied. It would cancel sending the deletion, and the document would stay in the cloud.
- An outstanding save can still succeed or be rejected while the deletion is pending. If the local deletion fails, Loomark keeps that outcome with the last admitted edit. Autosave resumes once the edit is eligible and IME composition has ended, whichever event came first.
- The background sync engine resolves any outstanding save before delivering an HTTP `DELETE` to the server.
- Once acknowledged, the client replaces the record with a lightweight, text-free `Tombstone` to prevent stale peer devices from resurrecting the document.

---

## 5. Network Protocol and Invariants

- **Idempotent Operations:** Every mutation, delivery, and remote fetch carries an opaque typed attempt ID. Rabbita commands round-trip this ID unchanged, ensuring late or out-of-order HTTP responses cannot corrupt state.
- **Decoupled Catalog:** The remote catalog (document listing) is transient and stored in memory, not in IndexedDB. It stores a lightweight 80-character Markdown lead rather than full document bodies.
- **Lazy Remote Reads:** Clicking a remote-only document fetches its body on demand. The editor only activates the document after its initial replica successfully writes to IndexedDB. Syncing another document does not cancel the selection.
- **Read retries:** A response below the requested revision, or a conflict read no newer than the baseline, leaves the read available for retry. Loomark ignores late responses from superseded attempts.
- **Oversized text (HTTP 413):** Loomark remembers the last rejected text in memory per account and document. It skips uploads of that text, including after Undo or a failed deletion. Different text can sync, and remote reads, conflict recovery and deletion can still proceed. A successful delivery, removal or completed recovery fork clears the rejection. Reloading the page also clears it.
- **Reused operation ID (HTTP 422):** Loomark retires the rejected ID. A pending deletion remains a deletion and gets a new ID even if the document had unsynced edits. An unexpected 413 on DELETE keeps the original operation available for retry without immediately resending it.
- **Interrupted delivery:** When the outcome is uncertain, Loomark retries the same operation ID with the same text on reconnection. Text typed since then follows once the answer is known.
- **Paths:** A document can have a path, such as `notes/plan.md`: where its file is in the synced folders. The list and the document carry it, as `null` when there is none. A `PUT` sends the text, the path, or, for a new document only, both; the server keeps what is not sent. A move raises the revision but not the Change time. Two documents of an account cannot have the same path, ignoring the case of ASCII letters. The server answers 409 `revision_conflict` to a taken path, and a deleted document gives its path up. [`DocumentPath`](../../../modules/sync-store/protocol/ids.mbt) is the only place that decides which paths are valid. The browser ignores paths, and nothing sends one yet.
- **Stored operations:** IndexedDB keeps `PendingOp` as it is. Add a new case instead of changing an existing one, or stored documents no longer decode and disappear.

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
