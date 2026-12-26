# Where the person is: one value instead of repairs

**Status:** Complete (2026-12-27; what it does now is described in [sync-and-account.md](../../apps/loomark/docs/sync-and-account.md) §5)
**Issue:** [#1602](https://github.com/dowdiness/canopy/issues/1602)
**Follows:** [one place knows what the person waits for](2026-12-26-loomark-one-opening-design.md)

## 1. Problem

The sync core is one comparison of facts. The application around it is not. Where the person is, is spread over fields that can disagree:

| Field | Says |
|---|---|
| `screen` | index or Editor in front, and the document in the URL |
| `opening` | the document that the person waits for |
| `Browsing.card_deletion` and `EditingDocument.delete_target` | the document whose deletion is being confirmed, twice |

After every event, `settle_account`, `settle_opening` and `settle_screen` repair what does not fit. Most defects that two reviews of #1600 found in the application were such combinations, for example a confirmation that nobody could see and that blocked every opening.

## 2. The state

```moonbit
/// What a URL of Loomark names.
enum Route { AtIndex; AtDocument(DocumentId) }

/// Where the person is.
enum Place {
  /// Inside another page, without URLs. With a document, it is waited for.
  Embedded(DocumentId?)
  /// The index is in front. With a document, its link is waited for or failed.
  Index(DocumentId?)
  /// The Editor is in front.
  Editor(Next)
}

enum Next {
  Stay
  /// Chosen beside the text. The document and its URL stay until this one is ready.
  Chosen(DocumentId)
  /// The URL names something that the Editor does not show yet.
  Linked(Route)
}
```

The URL is computed, not stored:

| Place | URL |
|---|---|
| `Embedded(_)` | none |
| `Index(None)`, `Index(Some(id))` | `#/`, `#/d/<id>` |
| `Editor(Stay)`, `Editor(Chosen(_))` | the mounted document |
| `Editor(Linked(route))` | `route` |

If the last document is deleted and no new one can be created, nothing is mounted (`OpeningNew`). The place is then `Linked` with the deleted document, which the URL still names. So `Stay` and `Chosen` always have a mounted document. The types do not enforce this. Separate places for each page would, but they need three more types. The random test in §8 checks it instead.

Two more facts stay beside the place:

- `confirming : Confirmation?`: the one document whose deletion is being confirmed, and whether a card or the sidebar asked, since cancelling returns the focus there.
- `imports : Array[Int32]`: for each file still being read, the `navigation_epoch` in which it was chosen. It replaces `imports_pending`. Several files can be read at once, and each opens in the order of completion unless the person went elsewhere meanwhile. An import can still open exactly if `imports` contains the present epoch.

### What can no longer be written

- A wait for one document while a link names another.
- An embedded Loomark with a URL.
- An Editor whose URL names another document without a reason.
- Two confirmations, or one that only the index knows.

## 3. One decision

After every event, one function applies these rules in order. It replaces the three `settle_` functions and the calls of `reconcile_active`. Running after every event is essential, since answers arrive late.

The event itself does what the person asked for at once. Following a link or a retry starts the download also during IME composition or a confirmation, and only opening waits for the end of those. Choosing a document beside the text is not possible then, as now.

1. A confirmation ends if its document is not listed any more, or is already being deleted.
2. What is waited for goes on, by the table below. This rests while nothing is mounted, during IME composition, during a confirmation, and while an import can still open.
3. The mounted document is left if it is gone or being deleted, or, after IME composition, if it belongs to another account than the one signed in now. The next local document takes its place, or else a blank one. If none can be created, `Stay` and `Chosen` become `Linked` with the document that was left. Otherwise the place does not change. Signing out alone changes nothing.

Rule 2 comes before rule 3, so that a document that is ready is opened directly and not after a blank one. A document that is lost in this sense takes its IME composition with it, and the epoch advances, so that no import opens afterwards. Neither may hold up rule 2 then.

| The document waited for | `Linked(AtDocument)` | `Index(Some)` | `Chosen`, `Embedded(Some)` |
|---|---|---|---|
| is listed and mounted already | `Stay` | `Editor(Stay)` | stop waiting |
| is listed and on this device | mount, `Stay` | mount, `Editor(Stay)` | mount, stop waiting |
| is only in the cloud, not asked for | download | download | download |
| is being read, or is being deleted, or the account or list is being checked | wait | wait | wait |
| could not be read | `Index(Some)` | card offers a retry | menu offers a retry |
| nobody can say whether it exists | `Index(Some)` | wait | stop waiting |
| does not exist | `Index(None)` | `Index(None)` | stop waiting |

A document of another account is not listed, so it counts as one that does not exist.

`Linked(AtIndex)` becomes `Index(None)`. Whenever the index itself takes the place of the Editor, the focus goes to the card of the mounted document.

Only the person repeats a failed download: by choosing the document again, by the retry, or by following its link again.

New, an example and an import that opens end every wait: the place becomes `Editor(Stay)`, or `Embedded(None)`. "Retry creating" only turns `Linked` into `Stay`. If the person went back to the index before, the new document appears behind it, as now.

The epoch also advances when the person navigates, chooses a document, creates one or starts IME composition.

## 4. History

An embedded Loomark does not hear of the URL. The URL that the place already has does nothing, which covers the echo of our own changes. Any other URL sets the place: `Linked` if a document is mounted and the Editor is in front, or `Stay` if it names the mounted document, and `Index` otherwise.

A URL that names nothing in Loomark sets the place like the index, and the event replaces it by `#/`. The table below does not decide this case.

The arrow back to the index calls back or pushes `#/`, and sets the place to `Linked(AtIndex)` at once. So nothing that was waited for can open before the resulting `UrlChanged`, which is an echo then. A second click while the Editor still waits to leave does not go back further.

Every other change of the history follows from the URL before the event and the URL after the decision. For `UrlChanged`, "before" is the new URL.

| Before → after | Command |
|---|---|
| the same | none |
| index → document | push |
| document → anything else | replace |

This includes a conflict copy that takes the place of the mounted document, also during IME composition.

## 5. Deletions on the index

The index announces "Document deleted" and moves the focus to the neighbouring card if a document was listed and being deleted before the event, and afterwards is gone or stored as deleted under an account that is visible. Nobody has to remember it. Signing out, another account, or a deletion on another device do not count.

## 6. Two ways to open stay

Opening from the index, by a card or by the sidebar beside it, changes the URL at once. Opening from the Editor changes it when the document is ready. An earlier plan made both change it at once. That is rejected: when a document chosen beside the text cannot be read, the person has to be able to go on with the one they have. `Index` and `Chosen` are this difference.

## 7. What changes for people

1. The sidebar shows that a chosen document is loading, until it opens or fails. The product description asks for it already, but only the index does it.
2. Following a link or going back to the index ends a sign-in that is being started, as choosing a document in the sidebar does. The echo of our own URL change does not.
3. If a file cannot be imported, a document that the URL names opens after all. Until then its card keeps showing that it is loading. A document chosen without a URL is given up when a file is chosen, as now.
4. Going back while the deletion dialog is open takes effect when the dialog is answered. Today the index appears behind the dialog.
5. After a deletion from the sidebar beside the index, the focus moves to the neighbouring card and the deletion is announced. Today this happens only for a deletion from a card.
6. If a link in the Editor names a document that does not exist, the index that appears focuses the card of the mounted document, as after going back.

Everything else, above all the browser history, stays as it is.

## 8. Verification

- The unit tests, the Quint replay (its histories must not change) and the E2E suites that exist.
- New first: a test per cell of the table in §3 and per row of §4, and one that takes random events through the application. After each event it checks that the browser's URL, the place and the mounted document agree, and at the end that no wait goes on without a reason. Mistakes put in on purpose must be caught.
- Named cases from the review: two imports that finish in the other order, Back and Forward to a failed document, a link to the index during IME composition, signing out during a deletion, and creation that fails after the last deletion.
- An independent review by another model.

## 9. Also cleaned up

- `Store::commit`, `Store::apply` and the `ids` of the Rabbita adapter, which nothing uses, are removed.
- `Checking(0)`, which says "nobody was asked yet" by a number, becomes `Checking(None)`, as in `SignedIn(.., check~ : Int32?)`.
