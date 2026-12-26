# Where the person is: one value instead of repairs

**Status:** Proposed
**Follows:** [one place knows what the person waits for](../archive/2026-12-26-loomark-one-opening-design.md)

## 1. Problem

The sync core is one comparison of facts. The application around it is not. Where the person is, is spread over fields that can disagree:

| Field | Says |
|---|---|
| `screen` | index or Editor in front, and the document in the URL |
| `opening` | the document that the person waits for |
| `navigation_epoch` | whether an imported file may still open |
| `Browsing.card_deletion` and `EditingDocument.delete_target` | the document whose deletion is being confirmed, twice |

After every event, `settle_account`, `settle_opening` and `settle_screen` repair what does not fit. Most defects that two reviews of #1600 found in the application were such combinations, for example a confirmation that nobody could see and that blocked every opening.

## 2. The state

```moonbit
/// Where the person is. The URL follows from it and from the mounted document.
enum Place {
  /// Inside another page, without URLs.
  Embedded(DocumentId?)
  /// The index is in front. With a document, its link is being opened or failed.
  Index(DocumentId?)
  /// The Editor is in front.
  Editor(Next)
}

enum Next {
  Stay
  /// Chosen beside the text. The document and its URL stay until this one is ready.
  Chosen(DocumentId)
  /// The browser went somewhere else, and the Editor cannot leave yet.
  Linked(Route)
}
```

| Place | URL |
|---|---|
| `Embedded(_)` | none |
| `Index(None)`, `Index(Some(id))` | `#/`, `#/d/<id>` |
| `Editor(Stay)`, `Editor(Chosen(_))` | the mounted document |
| `Editor(Linked(route))` | `route` |

`Place` replaces `screen` and `opening`. Two more fields stay beside it, because they are other facts:

- `import : Int32?`: the file that was chosen last, until something else is chosen. It replaces `navigation_epoch`. While it is there, no document opens by itself. If the file cannot be read, a link that waited goes on.
- `confirming : Confirmation?`: the one document whose deletion is being confirmed, and whether a card or the sidebar asked, since the focus returns there. What the index announces and focuses after a deletion follows from comparing the list before and after an event, so nobody has to remember it.

### What can no longer be written

- A wait for one document while a link names another.
- An embedded Loomark with a URL.
- An Editor whose own URL names another document without a reason.
- Two confirmations, or one that only the index knows.

## 3. One decision

One pure function takes the place, the mounted document and the facts of the core, and returns the next place and what to do: wait, download, mount, or change the history. It runs after every event, as answers arrive late. That part is essential. It replaces the three `settle_` functions. Its rules, in this order:

1. A confirmation whose document is not listed any more ends.
2. During IME composition or a confirmation, nothing moves.
3. A mounted document of another account than the one signed in now is left.
4. A document that is waited for is mounted when it is here, downloaded when only the cloud has it, and otherwise waited for. If it does not exist, `Index(Some)` becomes `Index(None)`, and `Chosen` becomes `Stay`. If it cannot be read, `Linked` becomes `Index(Some)`, whose card offers a retry.

## 4. Two ways to open stay

An index card changes the URL at once, and the sidebar when the document is ready. An earlier plan made both change it at once. That is rejected: when a document chosen in the sidebar cannot be read, the person has to be able to go on with the one they have. `Index` and `Chosen` are this difference.

## 5. What changes for people

- The sidebar shows that a chosen document is loading. The product description asks for it already, but only the index does it.
- Following a link ends a sign-in that is being started, as choosing a document in the sidebar does.
- If a file cannot be imported, a link that waited before it opens after all.

Everything else, above all the browser history, stays as it is.

## 6. Also removed

`Store::commit`, `Store::apply` and the `ids` of the Rabbita adapter, which nothing uses.

Not changed: `Checking(0)` before the first account check. Another way to say "nobody was asked yet" would add a case that every reader of the session has to handle.

## 7. Verification

- The unit tests, the Quint replay (its histories must not change) and the E2E suites that exist.
- New first: a test per row of the table in §2, and one that takes random events through the application and checks after each that the URL, the place and the mounted document agree, and at the end that no wait goes on without a reason. Mistakes put in on purpose must be caught.
- An independent review by another model.
