# Loomark Product Vocabulary & Behavior Contract

Loomark is a quiet, local-first browser Markdown text editor. This document is the canonical glossary describing its accepted product language, UI states, and behavioral invariants.

Before proposing UI changes, refactoring state machines, or adding features, ensure your changes comply with the terms and contracts defined here.

---

## Table of Contents

1. [Document Identity & Content](#1-document-identity--content)
2. [Editor Modes & Presentation](#2-editor-modes--presentation)
3. [Recent Documents & Navigation](#3-recent-documents--navigation)
4. [Storage, Durability & Autosave](#4-storage-durability--autosave)
5. [Multi-Device Synchronization & Conflict Recovery](#5-multi-device-synchronization--conflict-recovery)
6. [Document Operations (Import, Export, Deletion)](#6-document-operations-import-export-deletion)

---

## 1. Document Identity & Content

**Loomark document**:
The Markdown entity edited in Loomark. It has an identity and text.
_Avoid_: file, buffer, session

**New document**:
The temporary empty editor opened in the current Editor mode. It becomes a
Loomark document when the user first changes its text; leaving it untouched does
not add it to Recent documents.
More actions contains operations rather than routine saving explanations; the
untouched New document is never described as already saved.
The native Text area shows a "Start writing…" hint while the New document is
untouched. This is presentation, never Document text. A saved empty document
does not show the hint.
_Avoid_: blank record, draft

**Welcome document**:
The Welcome example that Loomark creates at startup when the repository holds
no Loomark documents; the Document index then opens with it as its only card.
It is stored as soon as it is created, like an Example, so it appears in Recent
documents. Like every example, it opens at its beginning rather than at its
end. Deleting the final document still leaves a New document; only a later
startup with nothing stored opens Welcome again. Loomark embedded in another
page opens a New document instead, since the embedding page introduces it.
_Avoid_: onboarding, tutorial

**Editing Document**:
The Loomark document currently shown in the Editor and owning its TextArea and
Preview. A requested Document switch does not change the Editing Document until
the requested document is ready and activated.
_Avoid_: active document, open document, selected document

**Selection target**:
The Loomark document requested by a Document switch. It may differ temporarily
from the Editing Document while the requested document is being prepared.
_Avoid_: Editing Document, active document

**Document text**:
The current Markdown text. Text input updates it immediately.
_Avoid_: canonical source, draft text, surface, surface text

**Document lead**:
The first readable content, together with a structured description of subsequent
readable content, used to recognize a Loomark document without naming it.
Normally extracted from parser-recognized Markdown, it falls back to non-empty
source lines as Plain content rather than treating present text as empty.
_Avoid_: summary, title, document name, Preview

**Derived name**:
The in-app name derived from Document text. An empty string means that the
Loomark document has no name. A presentation may show `Unnamed document` as a
placeholder, but that placeholder is not the name. `Untitled` is reserved for
the Export filename fallback. The Document lead remains recognition content,
not a name.

**Plain content**:
A readable Document lead shown without the distinct form of a heading, task,
quote, code, or list. Its readable text remains while its source block receives
no other specialized presentation.
_Avoid_: ordinary content, paragraph

---

## 2. Editor Modes & Presentation

**Focus Mode**:
An explicit, page-local writing presentation, off on every launch or reload.
The icon-only toggle stays at the bottom-right of the available viewport and,
like the view controls, is hidden while an on-screen keyboard is detected and
the textarea has focus, so a mistaken detection cannot remove the only exit.
Toggling only switches the presentation; it never focuses the textarea, so it
cannot summon an on-screen keyboard. Its accessible label and tooltip name
`Focus Mode` or `Exit Focus Mode`, and its pressed state exposes whether it is on.
Entering hides Recent documents, the top toolbar, view controls, and routine
save feedback without changing the current Text, Preview, or Split mode.
Leaving restores the controls and sidebar visibility. Text, selection, and native
Undo history survive the transition. Escape exits, except during IME composition.
The toggle cannot change modes during composition or a blocking document action.
While the textarea has focus, surrounding writing groups fade; normal mode
never applies this dimming. Blurring the textarea restores full readability
without leaving Focus Mode. Autosave continues, and failure notices and
exceptional durability/sync actions remain available.
Routine controls fade out and back in over 180 ms, and the toggle icons
crossfade without moving. Controls become inert as soon as Focus Mode starts,
not after the fade. Reversing a transition retargets it rather than queuing
another animation. Reduced motion uses immediate switching. Sidebar and editor
pane layout changes remain immediate; text is not translated or scaled.

**Editor mode**:
The current way to edit, inspect, or combine views of the selected Document
text. A Document switch keeps the current mode, while reopening Loomark starts
in Text mode; modes never own a second text authority or a separate browser undo
history.
_Avoid_: layout, workspace

**Reading position**:
The text the user is reading: the caret's paragraph while the caret is in view,
otherwise the text at the top of the pane. Changing the editor mode keeps it at
the same height on screen until the user scrolls, clicks, or types in a pane, or
the text changes. In Split mode the pane being read is the one last used, and the other pane shows
the same text at the same height.
_Avoid_: scroll position, scroll sync

**Text mode**:
The editor mode that shows the textarea and hides Preview.
The writing area disables browser spellchecking so dictionary suggestions do not
mark document text with red underlines. Autocomplete and autocorrect remain off;
native IME composition is unchanged.
Outside Focus Mode, Text and Preview share the same edge fade and subtle blur
beneath the fixed top and bottom controls. Each bar owns its blurred background;
the editor has no separate decorative overlay. Document spacing stays inside the
scrollable content rather than an empty outer frame. Native scroll padding keeps
the current writing line clear of the controls and faded edges without changing
text, selection, composition, or Undo. Manual reading scrolls are not pulled back
to the caret. Compact Split retains a minimum usable writing pane when notices
reduce the available height.
The editor follows changes in the browser's available height, excluding pinch
magnification. It requests native content resizing where supported. The bottom
bar and its reserved space are removed when visual-viewport occlusion or a
window-size-adjusted height estimate indicates a keyboard. Panning alone does
not restore the bar.
No bottom overlay remains while the bar and Focus Mode toggle are hidden;
writing reserves bottom space only while a footer stays visible, such as
`Not saved`. The top toolbar (outside Focus Mode) and failure notices remain
available. Exceptional
durability/sync actions remain visible in Focus Mode even with a keyboard.
The bottom bar returns when the visible height recovers. Ordinary window-height
changes and hardware-keyboard focus alone do not hide it. Keyboard detection
under content resizing is best-effort, not a browser-provided visibility signal;
its limitations are described in [Mobile Viewport](docs/architecture.md#mobile-viewport).
Width or height changes keep the visible
textarea's active selection endpoint readable, including when a resize control
has focus, without replacing the textarea or changing text, selection, focus,
IME composition, or native Undo. Pinch zoom remains browser-owned and does not
cause the editor to reflow around the zoomed viewport. Keyboard and window height
changes still resize the editor while zoomed; a recovered height cannot leave
the previous keyboard-sized frame or an obsolete top offset in place.
_Avoid_: source mode, raw mode

**Preview**:
A read-only parse-derived view of Document text. It may lag behind Document text
and never determines editing or saving.
_Avoid_: rendered document, accepted text

**Preview mode**:
The editor mode that shows Preview while preserving the hidden textarea and its
browser-owned editing state.
_Avoid_: reading mode

**Split mode**:
The editor mode that shows the textarea and the same Preview together with a
resizable divider.
_Avoid_: dual editor, two-pane editor

**Preview preparation**:
Creating at most one syntax Parser for the selected document after Preview or
Split is selected. A Document switch discards it; a target in Text mode does
not create another Parser. Returning to Text retains a healthy Parser and keeps
it current without producing hidden Preview output.
_Avoid_: warm-up, preloading

**Preview refresh**:
Reading one coherent syntax snapshot, lowering it directly to MarkdownIR, and
replacing Preview from the latest committed Document text while Preview or
Split is requested. After the Parser transition, lowering waits for a 24 ms
candidate-text quiet window so rapid changes normally produce one visible
update. Returning from Text requests one refresh when the retained Preview is
older than current Document text.
_Avoid_: projection refresh, render loop

**Stale Preview**:
The last successful Preview of the selected Loomark document retained after a
newer refresh fails. Loomark marks it as stale; it never becomes Document text
or carries over to another document.
_Avoid_: fallback document, recovered text

**Character count**:
A quiet writing measure beside the Editor-mode control on wide screens. It
counts the Document text that Recent documents last settled on, so it may lag
typing by the same short pause. Every visible character counts, including
Markdown markers and punctuation; spaces and line breaks do not, and combining
marks, variation selectors, and joined emoji count with the character they
modify. It is absent for empty text and on compact screens, where save
attention owns the footer. It is presentation, not a save status.
_Avoid_: word count, statistics, progress

**Appearance**:
Loomark follows the system light or dark preference with the same warm paper
hue. Text uses a duospaced writing face with IBM Plex Sans JP for Japanese, and
Preview a reading serif with BIZ UDMincho; system fonts cover scripts they
lack. Each Japanese face is one file, cached by versioned file name. The
writing face loads as the app starts for every visitor unless the browser asks
to save data or another page embeds Loomark; Preview's faces load for a Japanese document while the page is
idle, after the writing face, before Preview opens. A face that arrives late
replaces the system font everywhere at once, and Writing focus re-measures.
Printing from Preview prints the reading page without controls. Appearance
never changes
Document text, and Preview adds no quotation marks or code delimiters that the
text does not contain.
_Avoid_: theme, skin

**Writing caret**:
The drawn caret in the Text area, with or without Focus Mode, while it is
focused and editable with a collapsed selection, including the caret inside an
IME composition: a thin bar that clears the neighbouring glyphs. It fades in when it appears, glides briefly
when moved through unchanged text, as by arrow keys or a click, keeps pace with
each typed or deleted character, moves with the text when scrolling or
reflowing, and breathes in and out after a pause instead of flashing, settling
solid after about ten still seconds. It is presentation over the native
textarea: text, selection, IME composition, and native Undo stay browser-owned.
The native caret returns for a selection range, including a converted IME
clause, and in forced colors. Reduced motion removes the glide.
_Avoid_: cursor, pointer

**Japanese document**:
A Loomark document whose text contains kana and whose East Asian characters
outnumber its other words, judged from the same settled text as the Character
count. Its Text and Preview declare Japanese content for assistive technology
and Japanese typography: Preview keeps kana and kanji upright, marks emphasis
with emphasis dots, and widens line spacing. The interface language is
unchanged.
_Avoid_: locale, translation

---

## 3. Recent Documents & Navigation

**Recent documents**:
The place for choosing a Loomark document from the Editor as one continuous,
ungrouped list, most recently changed first by Change time. A Document text
change immediately moves its document to the first position, even before
Autosave succeeds; reopening orders documents by their saved Change time.
It starts closed on every launch or reload, on both wide and narrow screens.
On wide screens it shifts the editor as it opens or closes. The sidebar spans the
viewport height. The same top-left icon opens and closes it at a fixed position;
there is no separate × control. One open-or-closed state continues across
breakpoint changes for the current page lifetime and is not persisted. New
document uses the existing square-pen icon in the top-right toolbar. On narrow
screens the sidebar fills the width and makes the editor inert until closed;
selecting a document there closes it. Each entry shows the Document lead using
its heading, task, quote,
code, list, or Plain content form. Every heading level uses the same form; lists
retain their bullets or numbering, and fenced and indented code use a restrained
background and monospaced text without syntax highlighting. The current parser
has no frontmatter extension, so YAML-like text is Plain content rather than
skipped metadata. An entry does not fetch or display an image thumbnail or
change time. When the first content is an image with alt text, the alt text
becomes Plain content without loading the image. Inline Markdown is flattened to
readable text, and links do not become separate actions. After the primary
content, subsequent readable content becomes one description that preserves
meaningful line breaks, indentation, list bullets or numbering, and code spacing
without retaining a Markdown block tree. The primary content and description
may each occupy up to two visual lines. Both also have finite text budgets
independent of document size; visual clipping alone is not the limit. Omitted
content is not retained in the lead or exposed in full through an accessible
label or tooltip. Truncation preserves Unicode text boundaries and meaningful
structure within the budget, and remains distinguishable from Empty content.
The numeric budgets and the exact visible and accessible omission wording must
be finalized through browser comparison before the production extractor API is
accepted. Task checkboxes are read-only. An unsaved document has a small warning
mark with an accessible `Not saved` label rather than visible status text. A
document whose text is empty has no visible placeholder, while its selectable
entry retains an accessible `Empty document` label. When no saved documents
exist, the list shows `No documents yet` rather than unexplained blank space.
The selected document uses an explicit row highlight with a subtle tinted
background and no edge bar; exact visual values remain provisional. A selected cold
target shows a small loading indicator with an accessible `Loading document`
label while the current document remains visible. Merely opening a document does
not move it. While typing, an entry keeps its previous Document lead until a
lead
from the newer text replaces it after a short pause; a document entering Recent
documents for the first time uses its current text for its first lead.
_Avoid_: Document list, catalog, title list, file browser

**Document index**:
The screen Loomark opens at startup for choosing, finding, and starting Loomark
documents. It shows every Loomark document in Recent documents as a card, most
recently changed first by Change time, packed into as many columns of at least
250px as the width allows. Cards keep reading order: left to right, then top to
bottom, each placed in the column that ends highest. A card shows the Document
lead with the same forms and extractor as Recent documents; its primary content
may occupy up to three visual lines and its description up to six, and a long
code or text lead may span two columns when that leaves no tall gap beneath a
neighbour. Cards are sized from their rendered text, never from an estimate,
so a card is shown only once its height is known. Like Recent documents, a card
shows no image thumbnail or change time, marks an Unsaved document with the
`Not saved` warning mark, and shows Loading and Pending deletion states. A
document whose text is empty keeps a short card with no placeholder text and an
accessible `Empty document` label.

The header holds a Search field and a New button; the screen is named `Notes`
for assistive technology only, and shows no document count. Search narrows the
cards, case-insensitively, to documents whose Document text contains the query,
marks the matching text, and counts `n of m` while a query is entered; a document known only from the remote catalog is matched
against its preview text. A search with no match says `No documents contain
“query”` and offers `Clear search`, which empties the field and keeps focus in
it. Search is never persisted.

Arrow keys move focus to the nearest card in their direction, Home and End to
the first and last card, `/` to Search, and `N` opens a New document; Tab and
screen readers follow recency order, and only one card is a Tab stop. Choosing a
card performs a Document switch into the Editor. On returning, a changed
document's card moves to the first position with movement easing (immediately
under reduced motion), keeps focus, is briefly highlighted, and is announced;
an unchanged document's card keeps its place and focus. If the edit no longer
matches the search, keep the query, skip the movement highlight and announcement,
and focus the first remaining match or Search when no match remains.

Each card offers Delete document with the same trash button, availability, and
Delete confirmation as its Recent documents entry; the button sits on the card
beside its link rather than inside it, so choosing the card and deleting it stay
separate targets. Only the button of the card holding the Tab stop is in Tab
order, directly after that card. While Pending deletion, the card stays in place
with its progress and cannot be chosen. Once deleted, the remaining cards move
to their new places with movement easing (immediately under reduced motion),
focus moves to the card that now holds the deleted card's place in reading
order, or the previous card when it was last, or Search when none remains, and
the deletion is announced. Deleting from the Document index opens no document;
deleting the last one leaves the Document index showing `No documents yet` with
New. A failed deletion keeps the card and its focus, and reports the failure as
Recent documents does.

The Document index is not shown at startup when Loomark is embedded in another
page (a New document opens), or when the URL names a document (that document
opens). An empty repository opens it too, with the Welcome document as its
only card.
_Avoid_: Document list, catalog, dashboard, home screen, file browser

**Index navigation**:
Moving between the Document index and the Editor through browser history. The
Document index and each opened document have their own URL fragment, and a
document URL names its Document ID. Opening a document from the Document index
adds one history entry. A Document switch or another choice after a failed open
replaces the document entry.
Back restores the Document index's search, scroll position, and focused card;
Forward performs a Document switch to the document again. The Editor also offers
an explicit `Notes` control. It goes Back when the entry came from the index,
even after reload. For a direct link it opens the index in a new history entry.
Escape keeps its existing meanings in the Editor and never leaves it. An
untouched New document left this way is discarded, as on any other Document
switch. A URL naming a document that does not exist, or no longer exists, opens
the Document index without a notice. A synced link waits for the matching
account. A saved copy opens without waiting for the remote list. If the account
or list cannot be checked, the index remains usable and the link survives for
retry. A later navigation supersedes the link, even during startup.
Leaving the Editor waits for IME composition to end, like a Document switch, and
for a Delete confirmation to be answered.
_Avoid_: routing, back button, close document

**Document switch**:
Choosing another Loomark document without waiting for the current document to
finish saving. The current document remains visible until its IME input has
ended and the latest selected target is ready, then that target appears once
with a fresh browser undo history.
After activation, keyboard focus moves to the visible TextArea, or to the
selected Editor-mode control in Preview. Transient More actions content closes.
Closing More actions with Escape restores focus to its trigger.
_Avoid_: save-and-open, handoff

---

## 4. Storage, Durability & Autosave

**Saved text**:
The most recent Document text successfully written to browser storage. It may
be older than the current Document text.
Outside Focus Mode, the editor footer names local durability beside its status
icon: "Saving on this device", "Saved on this device", or "Not saved". Untouched New has no
success indicator. On compact screens, an attention action or message takes
priority over the caption; the icon retains the complete accessible name.
This is a browser-storage status, not a sync or publication confirmation.
_Avoid_: edit history, backup

**Change time**:
The time of a Loomark document's latest Document text change, by the clock of
the device where the change was made. Every Loomark document has one: it is
taken when the text changes (or when the document is created or imported),
saved with the text, and carried unchanged with that text to the server and to
other devices, so every device orders documents the same way. Text that
becomes equal to a version Loomark already has, its Saved text or a revision
received from the server, takes that version's Change time. It orders Recent
documents and the Document index, most recently changed first; documents with
the same Change time follow Document ID order. Documents saved before Change
time existed were given the start of 1970 when Loomark upgraded their storage,
so they keep their earlier order until they next change.
Change time is ordering metadata: it is not displayed and is not part of
Document text or Export.
_Avoid_: updated at, modified date, timestamp

**Unsaved document**:
A Loomark document whose latest text has not reached browser storage. Loomark
keeps it in memory and marks it in Recent documents. Failed saves show "Not saved"
in both normal and Focus Mode, without a duplicate toast or manual save-retry
button. Subsequent eligible edits retry saving; returning to the app alone does
not guarantee a retry. Current text remains available to Export without waiting
for a successful save. Loomark does not prompt when the browser tab closes.
_Avoid_: conflicted document, invalid document

**Browser storage**:
The IndexedDB records used for Loomark's ordinary automatic saving. Loomark asks
the browser to retain them after the first save, but browser storage remains
separate from explicit Markdown Import, Export, and backup.
_Avoid_: archive, backup, file storage

**Autosave**:
Saving the current Document text after input is quiet for 250 ms and IME
composition has ended.
_Avoid_: periodic backup, manual save

**Recovery**:
The state shown for a Loomark document whose Browser storage record cannot be
opened safely. That document cannot become the Editing Document, but Loomark
preserves it as unavailable and opens another valid Loomark document or a New
document.
_Avoid_: automatic reset, save failure

---

## 5. Multi-Device Synchronization & Conflict Recovery

**Synced document**:
A Loomark document explicitly connected to the signed-in account. Its current
text is `Synced` only after that exact text has a remote durability
acknowledgment. Signing in does not turn existing local documents into Synced
documents; the person must choose `Sync` for each one.
_Avoid_: cloud file, shared document

**Update available**:
A newer remote revision retained beside an unchanged Editing Document. Loomark
does not apply it automatically. `Open update` is offered only while the action
still names the current account, Replica revision, and unedited working copy.
Opening it replaces the text once and starts a fresh native Undo history.
_Avoid_: live update, automatic merge

**Remote deletion**:
A server tombstone newer than the Editing Document's acknowledged revision.
Loomark keeps the current text visible until `Remove deleted document` is
chosen. The action expires if its account, revision, or working copy changes.
_Avoid_: local deletion, missing document

**Recovery document**:
A new local-only Loomark document created when local and remote text have both
diverged. It retains the local branch under a fresh identity while the original
identity follows the server branch. Creating it does not upload the recovery
text. If the conflicted document is being edited, its TextArea, IME composition,
selection, and native Undo continue under the recovery identity.
_Avoid_: merged document, conflict marker, backup

**Synced folder**:
A folder of Markdown files that `loomark sync` keeps the same as the documents
of one account, on one device. It is started once with `--start`, by a person
who has seen what would be sent. A document has the same path in every Synced
folder of the account, so moving its file moves it everywhere. A Synced folder
differs from the browser in three ways.
Every `.md` file in it is synced unless `.loomarkignore` names it, so there is
no choice per document. Deleting a file deletes the Synced document. A document
deleted elsewhere takes its unchanged file with it, without `Remove deleted
document`. Before a run deletes a document or a file, it keeps a copy on the
device. When both sides changed, the file takes the cloud text, and the local
text goes to a file named `<name>.recovery.md`, which is never synced.
_Avoid_: mirror, backup, workspace

**CLI token**:
A secret that lets a command-line tool act for an account without a browser
sign-in. It reaches Synced documents only, never documents kept solely in a
browser. The secret is shown once, when the token is created. A token expires on
the date chosen then, and works until it expires or is revoked. Only a signed-in
person can create, list, or revoke tokens, except that a token can revoke
itself, as `loomark logout` does. Signing out of the browser revokes none.
`CLI tokens` in More actions opens a dialog for all three. Clicking outside does
not close it, because closing discards a secret still on screen. Revoking asks
for confirmation in the token's own row.
_Avoid_: API key, access key, session, password

**Scope**:
What a CLI token may do with Synced documents: `read`, or `read_write`, which
includes deleting them.
_Avoid_: role, permission level

**Uncoordinated tabs**:
Separate browser tabs editing Loomark without shared operation ordering. A later
Browser storage write may overwrite Saved text or recreate a deleted document.
_Avoid_: synchronized tabs, collaborative sessions

---

## 6. Document Operations (Import, Export, Deletion)

**Import**:
Creating a new Loomark document from strictly decoded UTF-8 bytes. Loomark
consumes an initial UTF-8 BOM, normalizes CRLF and CR to LF, and preserves every
other decoded character. Empty files are valid. Filename, extension, and media
type do not affect admission or identity. Every accepted Import creates a new
identity, even for repeated content, and requests a save immediately. Concurrent
imports become the Editing Document in completion order unless the user has
navigated or started IME composition since the read began. In that case the
import stays available without interrupting the user. Deleting the Editing
Document counts as navigation when it actually disappears. Deleting
another document does not. A document that the URL names
waits while an Import can still open, and opens if the file cannot be imported.
Reads survive deletion of the last document and block Login until they finish.
_Avoid_: open file, replace, file sync

**Export**:
Downloading the current Document text exactly as shown, without waiting for
browser saving to finish. Its suggested filename is derived at download time
from the Document lead and is never a stored document name.
_Avoid_: backup, saved copy, publish

**Delete document**:
Permanently removing any one Loomark document without first opening it. Each
Recent documents entry and each Document index card exposes a direct icon-only trash button with a
target-specific accessible name and tooltip. With a hover-capable fine pointer
it appears while its entry or card is hovered or holds focus; touch screens always show
it with a 44px target, and keyboard focus always reveals it. Pointer or
keyboard activation opens Delete confirmation; there is no Actions, context, or overflow menu.
Deleting the Editing Document from the Editor opens the most recently changed
available working copy at deletion completion, or a New document when none
remains. This includes edited documents whose first save failed and imports
that finished during deletion. Deleting from the Document index keeps the
Document index. Loomark keeps no Trash.
_Avoid_: archive, trash, soft delete

**Delete confirmation**:
Approval to delete one saved or unsaved Loomark document, identified by the
bounded, duplicate-disambiguated label used for its Recent documents entry,
not a second rendering of the lead. An accepted delete request opens
confirmation and closes More actions without a separate IME-waiting state.
Cancellation restores focus to the requesting control and leaves
the document unchanged. Acceptance closes confirmation and supersedes the
target's pending Autosave without interrupting another document's Autosave.
See the [deletion decision](../../docs/decisions/2026-08-31-loomark-document-deletion.md)
for consent and persistence ordering.
_Avoid_: deletion warning, delete prompt

**Pending deletion**:
A confirmed Delete document awaiting Browser storage acknowledgment. A non-open
target shows its progress in Recent documents and on its Document index card
while editing or browsing continues; the editor
leaves an open target at once.
Failure restores the target to retryable availability.
_Avoid_: loading document, optimistic deletion
