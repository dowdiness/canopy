# One document, three copies: the sync core without special machines

**Status:** Complete (2026-12-26; what it does now is described in [sync-and-account.md](../../apps/loomark/docs/sync-and-account.md) §3 to §5)
**Changed since:** "Opening" (§4, rule 6 of §4, and `opening` in §3) by [what the person waits for](2026-12-26-loomark-one-opening-design.md)
**Builds on:** [the sync state design](2026-12-26-loomark-sync-state-design.md) (facts, one rule for the next step)

## 1. Problem

After the first rewrite, four things in the browser's sync core were there for history, not for the problem:

1. `sync-store/runner`, which nothing used. Removed.
2. A Recovery document and its original were one transaction, with an effect, an answer, a map of pairs and shared failure handling of their own.
3. Opening a document of the cloud was a second state machine beside the one for ordinary documents.
4. Storage had two kinds of keys, and a document moved between them. `PendingOp` repeated `Operation`, and a save on revision 0 meant "create".

## 2. How this design was found

Five prototypes with different central ideas were built against one shared simulation (`simulation_wbtest.mbt`), and all five passed it. So the choice rests on special cases and on what users of the core would notice.

| Idea | Core lines (before: 1,421) | Taken | Not taken, and why |
|---|---|---|---|
| Facts, `opening` beside the documents | 1,283 | A Recovery document is an ordinary one; its original waits for it | "No text yet" was an empty text, which needed two exceptions |
| One map, three copies | 1,200 | The state, one `Write`, a failure remembered as the record that failed | Conflict inside one record: three exceptions and a repair at start |
| A log of operations | 1,242 | | What is stored means whatever the code of the fold says |
| Store and syncer apart | 1,381 | An answer older than the list is never used | 40 lines fewer, 329 lines of glue |
| Processes (`async`) | 974 | Its test cases | Facts change while a process waits, and nothing in the types shows it |

One write with everything that differs, for all documents at once, would need no waiting at all. It was rejected because one document that cannot be stored would stop all others from being stored.

## 3. State

`docs` holds every document that is known, also those that only the cloud has. A document is:

- `wanted`: the record as the person has it. Absent for a document that only the cloud has, and for one that is not opened yet.
- `stored`: the record that is on this device for certain.
- `cloud`: the newest that is known of the cloud: unknown, listed (revision and first lines), or read (a text, a deletion, or missing).
- `writing` and `asking`: the one write and the one request, each idle, running or failed. A failed write keeps the record that could not be written, a running request its number.
- `refused_text`: the text that the server called too large.
- `typing`: the number of the timer that the last edit started, until it elapses.
- `waits_for`: the Recovery document that got the text which was here.

The record is what storage holds: ID, text, Change time, whether it is being deleted, and for a document of an account the account, the baseline (last agreed revision and text) and the operation that is being sent. Nothing else is remembered. What the screen shows is a comparison.

The workspace also has the session, the state of the list, and `opening`, the ID of the document that the person waits for.

## 4. The next step

`advance(id)` is called after every fact that may matter. Its rules, in this order:

1. **Compare.** If the person is not typing, the cloud is newer than the baseline, its text is read, and nothing is being sent: the same text, or the agreed text, only moves the baseline. Otherwise a text that was not sent goes to a new Recovery document, and the original takes the cloud's text. A document that was deleted here comes back with the cloud's text; before the deletion is stored, nothing is compared, since it may still be undone. An unchanged document is left alone, and the update is offered. For the document being opened, `wanted` simply is what was read.
2. **Wait.** While `waits_for` names a document that the person has and that was never stored, the rules below do not apply to this one. The record on the device is all that keeps the text. When the other document is stored, or deleted, this one goes on. At a conflict only the Recovery document continues at once.
3. **Decide.** If the person is not typing, nothing is newer or being sent, no write is under way or failed, and the cloud lacks what the person wants, an operation with a new ID becomes part of the record. A text that was refused, and a document at the highest revision, have nothing to send.
4. **Write.** If the person is not typing, and the record differs from `stored` and is not the one that just failed, write it. A document that is deleted here and gone in the cloud is removed the same way, as is one whose opening was given up.
5. **Ask.** Send the operation if `stored` has it. Without an operation, read if the cloud has something newer that was not read. A document that only the cloud has is read only to be opened.
6. **Open.** If the person waits for it and `wanted` is stored, it is open.

An edit changes `wanted` and starts a timer; only the timer of the last edit counts. Without `typing`, the end of a write would start the next one, and with it the next request, in the middle of a word. A hidden page, a retry, a deletion and an accepted update end the waiting for the timer; they and an account check forget failures and call the rule.

### Answers

- Every read, change and account check has a number, and an answer to another number is ignored. Signing out also ends an account check.
- A list only tells newer revisions. If it does so during a read, that read is given up and started again, since its answer may be older.
- A read that is still older than the list is no answer: the document waits like after a network failure. The same holds for a read after a refused change that shows only what both sides had agreed on. So a server that contradicts itself is not asked in a loop.
- "Another account is signed in" says nothing about whether an earlier attempt was accepted, so the operation keeps its ID. After "rejected" it gets a new one.
- When another account signs in, what only the list told is forgotten.
- A write that failed takes back an operation that was decided with it, and a deletion that was not stored yet; the person is told about the latter.

### Opening

Cancelling makes `wanted` and what was read absent again; if the record is already on its way to the device, rule 4 removes it, and if that fails, the next account check tries again. An account check, a sign-out and a cancel all end an opening that is under way. The application's URL says what the person waits for, and it asks again. An opening that failed stays failed until the person tries again, whatever the list says meanwhile. While a document is being opened, it is shown as one that only the cloud has.

## 5. Requirements

| | Held by |
|---|---|
| R1 no typed text is lost | rules 2 and 4: the only record with a text changes after the text is stored elsewhere |
| R2 stored before sent, same ID until answered | rule 5 |
| R3 revision only with its text | the type of `baseline` and of a read |
| R4 equal is no conflict, different keeps both | rule 1 |
| R5 deletions | rules 1, 3 and 4 |
| R6 offline, accounts, sign-out | rules 1, 3 and 5 need the document's account to be signed in |
| R7 opening | the same rules, and "Opening" above |
| R8 what the screen shows | comparisons |
| R9 typing | an edit copies nothing (persistent map); one write per document, and none while typing |
| R10 nothing waits without a reason | every end of a write, request, timer and check calls the rule; the first storing of a document calls it for those that wait |

Two rules exist for one case only: a waiting original shows how its Recovery document is stored, and "retry" on it retries both.

## 6. Storage

One key per document, its ID, and one form, the JSON of the record with its `Operation`. The wire form is made separately by `encode_operation`, so the two can still change apart.

IndexedDB goes from version 3 to 4. The upgrade first reads all records and then converts each once, in the transaction of the upgrade; only the browser package knows the old forms. A record that does not decode, or whose ID is taken, stays under its old key. A page that still runs the old version can no longer open the storage and shows "Not saved"; the same holds after going back to an older Worker, so `production.md` says to fix forward.

The CLI's folder record is published and has no upgrade step. It keeps its form; the type moves into the CLI, which is now its only user.

## 7. What changes for people

- Typing in a document with an offered update makes a Recovery document at the next pause. Before, "Conflicting changes" was shown until the next read did the same.
- An opening that is cancelled while its text is being stored leaves nothing on the device. Before, the document appeared after a restart.
- After a crash between the two writes of a conflict, two Recovery documents can have the same text.
- Both messages about a deletion that could not be stored become one.

## 8. Verification

- The shared simulation, with failed writes and crashes between writes.
- The orders of events that random runs miss, collected from the prototypes, in one file, each with a mistake that it catches.
- The conversion: every old form and a record that does not decode in the unit tests, and an upgrade in a real browser.
- Loomark's own tests, the E2E suites, and the Quint replays.
