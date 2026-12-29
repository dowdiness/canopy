# Loomark deletes documents through per-document persistence lanes

**Date:** 2026-08-31

**Status:** Accepted

**Issue:** [#1306](https://github.com/dowdiness/canopy/issues/1306)

**Partially supersedes:** [Loomark persists authoritative Sources and derives names on demand](2026-08-29-loomark-source-repository.md)

**Consent UI amendment:** [#1428](https://github.com/dowdiness/canopy/pull/1428)
clarifies the interaction requirements in the
[Loomark vocabulary and behaviour contract](../../apps/loomark/CONTEXT.md).
Per-document persistence ordering is unchanged.

## Context

Loomark must permanently delete any valid document without first opening it,
without allowing an older Autosave to recreate it in the same tab, and without
blocking unrelated document editing. Deleting the open document also needs a
deterministic fallback.

The earlier repository returned a precomputed complete snapshot from each
write, assumed one write in flight, and created a persisted `# Untitled\n`
Source when no valid Source existed. Those choices could not represent
concurrent per-document persistence, page-local recent fallback, or an
ephemeral New document after deleting the final Source.

## Decision

Source records remain the independently authoritative Saved-document records,
and deletion requires no local name catalog. A `source/v1` value contains only Document ID and exact Saved text.
Earlier three-field values are preserved as unsupported records rather than
guessed or migrated. Reload reconstructs `SavedDocuments` in lexical Document
ID order; no persisted recency metadata exists. (Amended 2026-11-18: every Document
now carries a required Change time, taken from the device clock when its text
changes and saved in the Source value as `changed_at`; Replicas and the server
keep the same value with their text. The Document index is ordered by Change
time, most recent first, then Document ID, so no in-memory recency list exists.
Data written before Change time existed is rewritten once, in the IndexedDB
upgrade to version 2, with the epoch as its Change time; a value without
`changed_at` is unsupported, as the earlier `change_order` values are.)
Selection and save acknowledgment do not change a Document's Change time.

A repository with zero valid Sources is a normal `SavedDocuments` value. It does
not create a Source as a repair. The application opens an ephemeral New
document and reserves its identity without writing Browser storage. Deleting
the open document opens the first available Document in page-local recent order,
or a New document when none remains, while preserving the current Editor mode.

The Application Model owns pure per-document persistence lanes. Operations for
different Document IDs may proceed independently; operations for one Document
ID are ordered. A confirmed Delete waits for an already-running Autosave for the
same target to settle, regardless of save success, and then becomes the final
operation for that target. It prevents later same-tab Autosaves from being
issued.

Repository effects return acknowledged document changes such as a stored Source
or deleted Document ID, not a precomputed replacement `SavedDocuments` value.
The reducer applies each acknowledged change to the latest immutable
`SavedDocuments`, so completion order cannot erase an unrelated document's
acknowledged change.
Delete requests carry an identity separate from the editor `Activation`.
Unknown Document IDs fail before IndexedDB work.

Consent behavior follows the
[Loomark vocabulary and behaviour contract](../../apps/loomark/CONTEXT.md).
The confirmation modal obtains consent only; opening or cancelling it does not
start deletion. Pending, failure, and retry state live in the Application Model
rather than in the modal. Consent presentation and routing remain independent
of text composition, saving, lead acceptance, and per-document persistence
ordering.

A non-open Pending deletion is shown on its Recent documents entry while the
open document remains editable. If the target is open, it remains visible but
cannot be edited or switched away from until the deletion settles. Failure
preserves the Source, `SavedDocuments`, text, Preview, selection, and
confirmation data needed for retry. A subsequent text change supersedes the
failed deletion, even if the author later undoes that edit. Saving changes
before sign-in must not delete the newly edited document. For synchronized
documents, account recovery and remote selection cannot replay a failed local
deletion while the working copy is editable. Documents owns the retry so it can
mark the target pending before persistence starts. A previously scheduled
Autosave cannot clear that failure. The lane records this ownership when the
deletion enters the queue, even behind another save. Once the deletion commits,
persistence owns retries for subsequent receipts.

Until that commit, deletion is reversible. If deletion or the preceding write
fails, persistence retains only the live changes still missing from storage,
including Undo and any save receipt received during deletion. Account recovery
can retry that live write, never the deletion. An eligible edit that clears
a failed deletion can also resume conflict recovery without a write when Undo
has already restored the durable text.

Rabbita `Store::delete` reports exactly one typed outcome after transaction
commit or failure. A successful completion applies the deletion to the latest
in-memory snapshot and removes the record; a failure preserves the Source and
restores the target to retryable availability. Loomark does not duplicate that
lifecycle with a watchdog, probe, or Unknown outcome. A reload performs a full
scan and reconstructs durable truth.

A tab that is still writing in a document keeps it when another tab deletes it
([Sync and account](../../apps/loomark/docs/sync-and-account.md)). Malformed,
unsupported, and otherwise unavailable records are not Delete document targets
and remain preserved.

## Consequences

- Delete does not require Trash, a durable tombstone, a persisted Catalog, or a
  mutable repository actor.
- Empty repositories, New-document promotion, Change time order, and
  acknowledged document changes are part of this contract.
- The Raw input task updates text and in-memory order only; serialization,
  IndexedDB, and list-content preparation remain outside it.
- Same-document persistence is serialized without serializing unrelated
  documents.
- A pending deletion blocks only its target; unrelated Documents remain
  editable and retain independent persistence lanes.
- Consent presentation and routing can change without changing save/delete
  operation ordering.

## Rejected alternatives

A persisted replacement Source for the final deletion was rejected because an
unedited New document is not yet a Loomark document. Global write
serialization was rejected because unrelated document saving and deletion are
independent. Aggregate-state completion was rejected because concurrent
acknowledgments can overwrite one another. Durable tombstones and tab locks were
rejected because cross-tab coordination remains out of scope. Keeping an alert
dialog open for the transaction lifetime was rejected because it would
unnecessarily block unrelated editing.
