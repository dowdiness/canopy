# What the person waits for: one place, one URL

**Status:** Complete (2026-12-26; what it does now is described in [sync-and-account.md](../../apps/loomark/docs/sync-and-account.md) §5)
**Issue:** [#1599](https://github.com/dowdiness/canopy/issues/1599)
**Changed since:** the state of the application by [where the person is](2026-12-27-loomark-place-design.md)
**Changes:** "Opening" in [the design with three copies](2026-12-26-loomark-document-copies-design.md)

## 1. Problem

After the sync core was rebuilt, two parts of the program still knew which document the person waits for: the application, in its URL and screen, and the core, in `opening`. Every change of mind and every account check had to be told to both. When it was not, a document chosen in the sidebar was forgotten.

The core had to know it because a document was hidden until its text was stored. That rule needed its own state, its own cancelling (including the removal of a text already on its way to the device), and exceptions in the rules for ordinary documents.

## 2. Decision

- **The application knows what the person waits for.** The core only downloads a document. When the text arrives, the document is an ordinary one: the person has it, and it is not stored yet. That state existed already, for a new document.
- **So a document opens before it is stored.** The editor shows "Saving on this device", or "Not saved" if that fails, as for every other text. Nothing is lost if the page is closed: the cloud has the text.
- **Choosing something else does not stop the download.** The document is then on the device, unless the list shows a newer text first: nobody waits for that one. Stopping it would need the state that was removed, to save one record.
- **An account check does not start a download again.** The answer belongs to the account that is signed in, or it is ignored, because signing in as somebody else forgets what only the cloud had.
- **A failed download is tried again only by the person,** as before.
- **The editor leaves a document of another account** once somebody else is signed in. Signing out alone changes nothing on the screen. So a text that arrives during an account check needs no rule of its own.

## 3. One URL

A document had three URLs: `#/d/<ID>`, one for a document of this device only, and one with its account. The first form is enough: the device and the list say where the document is. Links with the other two forms no longer open. Loomark does not translate them.

The old form told, without asking the account, that a missing document was only ever on this device. Now such a link waits for the account and the list before it goes to the index.

## 4. Smaller duplicates

- A request for the list has a number, like every other request, and a list that is being read again says nothing yet about a missing document.
- The number of an account check is part of the session (`Checking`, `SignedIn`), so there is no check without a session that waits for it.
- `SaveState` is saved, saving or failed, for one document and for all together. "Not started" was a blank document, which the application knows already, and "changed but not being written yet" was never shown differently from "saving".
- The browser sends no moves. The answer to one has no rule of its own beyond the one the type requires.
