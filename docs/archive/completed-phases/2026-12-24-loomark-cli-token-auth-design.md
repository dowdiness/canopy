# Loomark CLI tokens and the cookie/Bearer boundary

**Status:** Completed. Current contracts live in
[sync-and-account.md](../../../apps/loomark/docs/sync-and-account.md#6-api-access-and-cli-tokens).

## GitHub Issue

Canonical issue: <https://github.com/dowdiness/canopy/issues/1562>
(parent [#1490](https://github.com/dowdiness/canopy/issues/1490), follow-up
[#1563](https://github.com/dowdiness/canopy/issues/1563))

This document records design decisions. The code is the authority on how they
are carried out.

## 1. Why

A headless CLI should be able to read and write the documents an account has
synced to D1. Two things prevent it today. The only credential is the browser's
cookie, and every change must carry a matching `Origin`, a check that means
nothing for a caller that is not a browser.

The `Origin` check exists because a browser attaches its cookie to every
request, wanted or not. A caller attaches a Bearer token on purpose, so a token
does not need the check. Only a **verified** token is exempt, not every request
that has an `Authorization` header.

Constraints from existing code:

- The [client](../../../modules/sync-store/browser/fetch.mbt) treats 401 and 409
  `account_changed` alike, as a changed account, and an unknown 403 as
  `Unavailable`, which it retries.
- The [production check](../../../scripts/check-loomark-production.mjs) relies on
  `GET /api/account` answering 401 `sign_in_required` without a credential.
- [`index.ts`](../../../apps/loomark/server/index.ts) marks every API response
  `no-store`, turns internal errors into 503, and returns renewed session
  cookies even on failure. All three stay.
- Better Auth's `bearer` plugin stays out. It would turn `Authorization` into
  an unrestricted session. The library-owned `/api/auth/*` keeps reading only
  the cookie; the precedence rule in §3 is for our own endpoints.

## 2. Responsibilities

### Alternatives compared

Four different designs were built outside the repository and run against the
same requests, database and 46-row expectation table.

| Design | Idea |
|---|---|
| A | TypeScript authenticates and authorizes; MoonBit receives an owner string |
| B | One MoonBit entry point; an exhaustive `match` on caller and action is the whole policy |
| C | Authentication hands out capability values (reader, writer, token admin) that the store requires |
| D | Each SQL statement contains its own authorization condition |

All four passed every row, so the comparison turned on what a mistake costs.

| | A | B | C | D |
|---|---|---|---|---|
| Adding a destructive action without considering access | 404, but two lists of actions to maintain | **compile error in the policy** | compile error in dispatch | **a read token and a foreign Origin both deleted every document** |
| Policy testable without I/O | in TypeScript | yes, also on native | partly | no |
| D1 round trips for a Bearer write | 2 | 2 | 2 | 1 |
| Write whose token is revoked right after lookup | completes | completes | completes | strictly ordered |
| Lines specific to the design | 63 | 100 | 161 | 156 |

**B was chosen, with one strength of C added.** B alone let code reach the
executor without asking the policy. `authorize` therefore returns an
`AuthorizedAction`, which no other package can construct and which the executor
requires.

D saves a round trip and removes the race with revocation. But SQL does not say
why it refused, so the reason needs a second policy outside the SQL, and the two
can disagree. What B leaves is that a request accepted just before a revocation
may still complete. Every request looked up after the row is gone is refused.

Better Auth's API Key plugin was considered too. It brings refills, remaining
counts and per-key rate limits that nobody uses, and its session emulation is
the opposite of separating the cookie from the token.

### Packages

| Location | Responsibility |
|---|---|
| `modules/loomark-doc/cli_token/` | What a token is: `CliToken`, `Scope`, `Secret`, `TokenRequest` and their JSON. Shared by the server, the browser and the CLI, on every target |
| `server/internal/access/` | What is asked (`Action`), who asks (`Caller`), whether it is allowed (`authorize`), and why not (`Refusal`). Pure: no HTTP, D1, clock or randomness |
| `server/internal/cli_tokens/` | `find_usable` turns a secret into its account; `AccountTokens` lists, creates and revokes one account's tokens |
| `server/internal/document_store/` | One account's documents, in `protocol` types |
| `server/api/` | The only entry from JavaScript: identify, authorize, perform, answer |
| `server/index.ts` | Assets, Better Auth, the sign-in lookup, 503, `Set-Cookie`, `no-store` |

TypeScript passes MoonBit a function that looks up the sign-in. MoonBit decides
whether to call it: only for a known action without an `Authorization` header.
Passing an already resolved session also worked, but TypeScript then needed the
same precedence rule, and unknown paths renewed the session.

The cost is that a signed-out `GET /api/account` now loads the compiled MoonBit
server, once per Worker isolate. That took about 75 ms of CPU on a busy
development machine. Signed-in visitors already paid it when listing documents.

## 3. Access model

### Names

1. One concept has one word in code, database, wire format, UI and documents.
   A refusal has the name of its error code.
2. Names say who wants what, not which HTTP mechanism carries it.
3. Booleans read as statements (`if from_same_origin`).
4. Variables, parameters and functions do not contain the application's name.
   Existing tables, `X-Loomark-Account` and the token prefix are external
   identifiers and keep it.

`Caller` is `SignedIn` or `TokenHolder` rather than "browser" or "CLI", because
the server verifies a sign-in or a token, not a kind of program. `Instant` is
separate from `ChangeTime`, which is a document attribute from a device's clock.

### The Authorization header decides the credential

| `Authorization` | Cookie | Result |
|---|---|---|
| absent | valid | `SignedIn` |
| absent | absent or invalid | 401 `sign_in_required` |
| usable token | any | `TokenHolder`; the cookie is not looked at |
| revoked, expired or unknown token | any | 401 `invalid_token` |
| empty, `Basic`, malformed or repeated | any | 401 `invalid_token`, without a D1 lookup |

The question is whether the header is present, not whether it is valid.
Otherwise a revoked token would silently gain everything the cookie may do.

### Order of decisions

1. The action: 404 `not_found` or 405 `method_not_allowed`. No session or D1 lookup.
2. The caller: 401.
3. The account: 409 `account_changed` unless `X-Loomark-Account` names the
   caller's account. `ShowAccount` is exempt, since it is how a caller learns it.
4. The table below: 403.
5. Content type, body, cursor and size: 400, 413 or 415.

| Action | `SignedIn` | `TokenHolder`, `read_write` | `TokenHolder`, `read` |
|---|---|---|---|
| `ShowAccount`, `ReadDocuments` | yes | yes | yes |
| `ChangeDocument` | from our own origin | yes | `read_only_token` |
| `ListCliTokens` | yes | `token_cannot_manage_tokens` | `token_cannot_manage_tokens` |
| `ChangeCliTokens` | from our own origin | `token_cannot_manage_tokens` | `token_cannot_manage_tokens` |

A missing or foreign `Origin` is `origin_not_allowed`. The table is one `match`
without `_` on the action, so a new kind of action does not compile until it has
a row. A new case inside an existing kind inherits that kind's access.

409 comes before 403 because a read token for the wrong account would otherwise
be told it is read-only, and its owner would create a stronger token for the
wrong account.

Existing answers change in three cases, and no caller in this repository relies
on the old ones. An invalid document ID or unsupported method is now 404 or 405
even when signed out or naming another account. `/api/account` and
`/api/documents` answer 405 instead of 404 for unsupported methods. So does an
unsupported method on an invalid document ID.

As before, a refused request from a signed-in browser may still renew its
session. It changes no document or token.

401 carries `WWW-Authenticate` and 405 carries `Allow`, as RFC 9110 requires.
The existing answers had neither. `Allow` is written beside the routes it lists,
in the one `match` that recognizes them.

### Account lookup with a token

`GET /api/account` answers "whose credential is this?" for both kinds. For a
token it adds a `token` field to the existing `{"id", "name"}`, so a CLI learns
its account, scope and expiry in one request.

## 4. Tokens and storage

The table is
[`0005_cli_tokens.sql`](../../../apps/loomark/server/migrations/0005_cli_tokens.sql).
It only adds a table, so the previous Worker is unaffected between migration and
promotion.

**A row that has not expired is a usable token.** Revoking deletes the row.
The issue proposed `revoked_at`; nobody would read it, forgetting
`revoked_at IS NULL` would be an authentication hole, and the rows would grow
without limit.

| | Decision | Reason |
|---|---|---|
| Form | `loomark_` and 64 lowercase hex digits | Secret scanners can find it; a double click selects it |
| Randomness | 32 bytes from `@env.rand` | Uses `crypto.getRandomValues` |
| Stored | SHA-256 of the whole text | 256 random bits gain nothing from a slow hash or salt |
| Public ID | 16 separate random bytes | Reveals nothing about the secret |
| Expiry | 1 to 365 days, always chosen | The API has no hidden default; the UI starts at 90 |
| Allowance | 10 usable tokens per account | Creation clears expired rows and counts in one batch |

`AccountTokens` carries its account, as `AccountDocuments` does, so no query can
forget it. `find_usable` is the one query without an account, because finding
the account is its purpose.

Stored times must be whole, non-negative and exactly representable. SQLite's
`INTEGER` also holds text and fractions, and text compares as later than any
number, so an unreadable row is a 503 and never a token without an expiry.

Every request looks the token up in D1 and nothing caches the result. D1 serves
queries from the primary unless the Sessions API is used, so this lookup must
not use `withSession`.

`last_used_at` helps people find tokens to revoke. It is precise to the hour,
counts only allowed requests, and never fails the request it accompanies.

The secret appears once, in the answer to its creation. It is never in a URL or
a log.

## 5. HTTP API

| Request | Credential | Success |
|---|---|---|
| `GET /api/account` | either | 200, as above |
| `GET /api/cli-tokens` | sign-in | 200 `{"tokens": [Token…]}`, usable tokens, newest first |
| `POST /api/cli-tokens` | sign-in, own origin | 201 `{"secret", "token": Token}` |
| `DELETE /api/cli-tokens/:id` | sign-in, own origin | 200 `{"id"}` |

`Token` is `{id, name, scope, createdAt, expiresAt, lastUsedAt}`, with times in
milliseconds and `lastUsedAt` null until first use. Creation takes exactly
`{"name", "scope", "expiresInDays"}` in at most 1 KiB. A name is 1 to 64
characters without control characters, and may repeat.

New codes are `invalid_token` (401), `read_only_token` and
`token_cannot_manage_tokens` (403), and `token_limit_reached` (409).

Revoking promises only that the account has no token with that ID afterwards.
Repeating it, or naming another account's token, is therefore 200 too and
changes nothing. The one caller had no use for telling these apart.

Creation is not retried automatically: a retry after a lost answer would leave
two usable tokens. The UI reloads the list instead, and shows ID and creation
time so a person can revoke the token whose secret was lost.

Token management requires `X-Loomark-Account` too. Otherwise a tab still showing
one account could create a long-lived token for another.

### Accepted risks

- Someone who takes over a session can create a token that outlives sign-out by
  up to 365 days. The limit and the list make this noticeable; creation does not
  ask for a new sign-in.
- Signing out does not revoke tokens. Deleting the account does.
- There is no dedicated rate limit, as guessing 256 random bits is infeasible.

## 6. Web UI

The issue closes with the UI, since without it a token can only be created from
developer tools.

- **Place:** opened from the signed-in part of
  [`account_view.mbt`](../../../apps/loomark/app/account_view.mbt), and absent in
  every other state.
- **Requests:** added to
  [`account_http`](../../../apps/loomark/internal/account_http/account_http.mbt),
  naming the `AccountId` that the sign-in state holds. The document sync state
  machine does not learn about tokens.
- **State:** [`cli_token_panel`](../../../apps/loomark/internal/cli_token_panel/panel.mbt).
  Each opening is a new visit for one account. One request runs at a time, so
  answers cannot overtake each other.
- **Secret:** held only by the visit that created it. Dismissing it, closing the
  panel, signing out or changing account discards it. It never reaches
  IndexedDB, notifications or logs.
- **Late answers:** an answer counts only for the visit that asked. Otherwise one
  account's secret could appear after another signed in.
- **401 and 409 `account_changed`:** join the existing account check and discard
  the list and secret.

Tests delay the creation answer, then close the view or change the account, and
check that the secret does not appear.

A name may contain characters that are invisible or change text direction. The
list therefore isolates each name (`<bdi>`) and always shows ID and creation
time beside it.

### Notes for #1563

- `loomark login` reads the token from standard input or a prompt, never from an
  argument, and checks it with `GET /api/account`.
- `DeliveryResult` has no lasting refusal. Mapping `read_only_token` to
  `Unavailable` would leave a write pending and failing on every run, so the CLI
  must check `token.scope` first or gain such a result.
- 401 becomes `SignedOut` for the account check and `AccountChanged` for
  documents. Both stop syncing; the message should depend on `invalid_token`.
- `loomark login` rejects text that is not exactly a token before sending it.
  Local workerd printed a whole `Authorization` value that had a trailing
  non-breaking space; whether production does is unknown.
- `loomark logout` only forgets the local secret, and should say so.

### Out of scope

Per-document access, a separate delete scope, token renewal, device flow, audit
log, organization tokens, and tokens that revoke themselves.

## 7. Acceptance Criteria

- [x] The policy table, the reading of the Authorization header and action parsing
      are tested without I/O; the precedence over the cookie through the Worker.
- [x] Every refusal's status and code is pinned, and access refusals are tested to
      leave documents, receipts and tokens unchanged.
- [x] Existing receipts, page boundaries and malformed rows behave as before the
      store was simplified.
- [x] A signed-in user can create, copy once, list and revoke tokens in the UI.
- [x] A late answer never shows a secret after closing the view or changing account.
- [x] This plan is archived and its lasting contracts live in
      [sync-and-account.md](../../../apps/loomark/docs/sync-and-account.md).

Latency against production D1 has not been measured.
