///|
/// The ways to wait for a document, as the columns of the table in the design.
priv enum Way {
  Link
  FromIndex
  Beside
  InsidePage
}

///|
let ways : Array[Way] = [Link, FromIndex, Beside, InsidePage]

///|
/// Document 1 is mounted, and this one is asked for.
fn Way::ask(self : Self, id : DocumentId) -> Session77 {
  match self {
    Link => {
      let session = Session77::start()
      session.send(DocumentSelected(test_id(1)))
      session.visit(id)
      session
    }
    FromIndex => {
      let session = Session77::start()
      session.visit(id)
      session
    }
    Beside => {
      let session = Session77::start()
      session.send(DocumentSelected(test_id(1)))
      session.send(DocumentSelected(id))
      session
    }
    InsidePage => {
      let session = Session77::start(place=Embedded(None))
      session.send(DocumentSelected(id))
      session
    }
  }
}

///|
fn Way::at_rest(self : Self) -> Place {
  match self {
    InsidePage => Embedded(None)
    Link | FromIndex | Beside => Editor(Stay)
  }
}

///|
test "a document on this device opens at once" {
  for way in ways {
    for id in [test_id(1), test_id(2)] {
      let session = way.ask(id)
      assert_true(session.model.place == way.at_rest())
      assert_true(session.model.mounted() == Some(id))
    }
  }
}

///|
test "a document in the cloud is read once, and opens when it is here" {
  for way in ways {
    let session = way.ask(far)
    let waiting : Place = match way {
      Link => Editor(Linked(AtDocument(far)))
      FromIndex => Index(Some(far))
      Beside => Editor(Chosen(far))
      InsidePage => Embedded(Some(far))
    }
    assert_true(session.model.place == waiting)
    assert_true(session.model.mounted() == Some(test_id(1)))
    session.send(ViewportChanged(1024.0))
    assert_eq(session.reads, 1)
    session.downloaded()
    assert_true(session.model.place == way.at_rest())
    assert_eq(session.model.active_text(), "# Far")
  }
}

///|
test "only the person reads a document again that could not be read" {
  for way in ways {
    let session = way.ask(far)
    session.answer(ReadCompleted(far, session.read, Unavailable))
    session.send(ViewportChanged(1024.0))
    assert_eq(session.reads, 1)
    let failed : Place = match way {
      Link | FromIndex => Index(Some(far))
      Beside => Editor(Chosen(far))
      InsidePage => Embedded(Some(far))
    }
    assert_true(session.model.place == failed)
    assert_eq(session.model.failed_download(), Some(far))
    session.send(DownloadRequested(far))
    assert_eq(session.reads, 2)
    session.downloaded()
    assert_true(session.model.place == way.at_rest())
    assert_true(session.model.mounted() == Some(far))
  }
}

///|
test "going back and forward to a document reads it again" {
  let session = Session77::start()
  session.visit(far)
  session.answer(ReadCompleted(far, session.read, Unavailable))
  session.send(UrlChanged(test_url("https://loomark.test/#/")))
  session.visit(far)
  assert_eq(session.reads, 2)
}

///|
test "a document that does not exist, or that nobody can tell, is given up" {
  for way in ways {
    let session = way.ask(test_id(404))
    let place : Place = match way {
      Link | FromIndex => Index(None)
      Beside | InsidePage => way.at_rest()
    }
    assert_true(session.model.place == place)
    assert_true(session.model.mounted() == Some(test_id(1)))
    // The URL still names it when nobody can tell.
    let session = way.ask(far)
    session.send(VisibilityChanged(false))
    session.answer(AccountResolved(session.check, AccountUnavailable))
    session.send(DocumentSelected(test_id(1)))
    let unknown = test_id(404)
    let place : Place = match way {
      Link | FromIndex => {
        session.visit(unknown)
        Index(Some(unknown))
      }
      Beside | InsidePage => {
        session.send(DocumentSelected(unknown))
        way.at_rest()
      }
    }
    assert_true(session.model.place == place)
  }
}

///|
test "the browser history follows the URL" {
  let one : Route = AtDocument(test_id(1))
  let two : Route = AtDocument(test_id(2))
  for
    row in [
      (None, None, none),
      (Some(one), Some(one), none),
      (Some(Route::AtIndex), Some(one), @browser.push_document(one.href())),
      (Some(one), Some(two), @browser.replace_document(two.href())),
      (Some(one), Some(Route::AtIndex), @nav.replace_url("#/")),
    ] {
    let (before, after, expected) = row
    assert_eq(
      @debug.to_string(history(before, after)),
      @debug.to_string(expected),
    )
  }
}

///|
fn Session77::composes(self : Self, starts : Bool) -> Unit {
  guard self.model.page is Editing({ generation, .. }) else { return }
  self.send(
    if starts {
      CompositionStarted(generation)
    } else {
      CompositionEnded(generation)
    },
  )
}

///|
test "going back during IME composition or a question takes effect afterwards" {
  for is_asked in [true, false] {
    let session = Session77::start()
    session.send(DocumentSelected(test_id(1)))
    if is_asked {
      session.send(DeleteRequested(test_id(2)))
    } else {
      session.composes(true)
    }
    session.send(NotesRequested(false))
    session.send(UrlChanged(test_url("https://loomark.test/#/")))
    assert_true(session.model.place == Editor(Linked(AtIndex)))
    // A second click does not go back further.
    let (_, command) = update(
      session.model,
      NotesRequested(true),
      test_emit(),
      test_editor(),
    )
    assert_false(@debug.to_string(command).contains("Nav"))
    if is_asked {
      session.send(DeleteCancelled)
    } else {
      session.composes(false)
    }
    assert_true(session.model.place == Index(None))
  }
}

///|
test "an import that cannot be read lets the link open that waited" {
  let session = Session77::start()
  session.visit(far)
  let epoch = session.model.navigation_epoch
  session.send(ImportFilesSelected([some_file()]))
  session.downloaded()
  assert_true(session.model.place == Index(Some(far)))
  session.send(ImportReadCompleted(epoch, Ok(b"\xff")))
  assert_true(session.model.shows(far))
}

///|
test "an import that opens ends the waiting for a link" {
  let session = Session77::start()
  session.visit(far)
  let epoch = session.model.navigation_epoch
  session.send(ImportFilesSelected([some_file()]))
  session.send(ImportReadCompleted(epoch, Ok(b"# New")))
  session.downloaded()
  assert_true(session.model.place == Editor(Stay))
  assert_eq(session.model.active_text(), "# New")
}

///|
/// Whether the index announces this deletion after the event.
fn Session77::announces(self : Self, msg : Msg, id : DocumentId) -> Bool raise {
  let index = self.model.index
  self.send(msg)
  guard self.model.page is Editing(editing) else { fail("no document") }
  let seeds = index_seeds(self.model, editing)
  let announced = index.removed(
    seeds[:],
    key=id,
    announcement="Document deleted",
  )
  let silent = [index, index.listing(seeds[:]), index.covered()]
  if !silent.contains(self.model.index) {
    assert_true(self.model.index == announced)
    return true
  }
  false
}

///|
test "the index announces what was deleted here, once it is gone" {
  let written = Sync(@sync_store.Msg::from_response(Written(test_id(2), Done)))
  // From a card, or from the list beside the index.
  for ask in [IndexDeleteRequested(test_id(2)), DeleteRequested(test_id(2))] {
    let session = Session77::start()
    session.send(ask)
    assert_false(session.announces(DeleteConfirmed(test_id(2)), test_id(2)))
    assert_true(session.announces(written, test_id(2)))
    assert_false(session.announces(ViewportChanged(1024.0), test_id(2)))
  }
  // Behind the Editor there is nobody to tell.
  let session = Session77::start()
  session.send(DocumentSelected(test_id(1)))
  session.send(DeleteRequested(test_id(2)))
  session.send(DeleteConfirmed(test_id(2)))
  assert_false(session.announces(written, test_id(2)))
}

///|
test "signing out or a deletion elsewhere is not announced as a deletion" {
  let session = Session77::start()
  // It was only in the cloud, where another device deleted it.
  session.send(VisibilityChanged(false))
  let account = @sync_core.AccountResult::Resolved(test_account(1), "Alice")
  session.answer(AccountResolved(session.check, account))
  let deleted = Sync(
    @sync_store.Msg::from_response(
      DiscoveryCompleted(
        list_request(session.model),
        Discovered([Deleted(far, test_rev(2.0))]),
      ),
    ),
  )
  assert_true(session.model.workspace.is_listed(far))
  assert_false(session.announces(deleted, far))
  assert_false(session.model.workspace.is_listed(far))
  // Signing out hides what is still being deleted.
  let session = Session77::start()
  session.visit(far)
  session.downloaded()
  session.answer(Written(far, Done))
  session.send(UrlChanged(test_url("https://loomark.test/#/")))
  session.send(IndexDeleteRequested(far))
  session.send(DeleteConfirmed(far))
  assert_true(session.model.workspace.is_listed(far))
  assert_false(session.announces(LogoutRequested, far))
  assert_false(session.model.workspace.is_listed(far))
  let written = Sync(@sync_store.Msg::from_response(Written(far, Done)))
  assert_false(session.announces(written, far))
}

///|
test "a deletion that also opens a document leaves nothing to say on the index" {
  let session = Session77::start()
  session.send(CreateRequested)
  guard! session.model.page is Editing({ generation, target: Draft(id), .. })
  session.send(TextChanged(generation, ReplaceAll("new"), test_time(3000.0)))
  session.send(UrlChanged(test_url("https://loomark.test/#/")))
  session.send(IndexDeleteRequested(id))
  let link = "https://loomark.test/" + document_href(test_id(1))
  session.send(UrlChanged(test_url(link)))
  session.send(DeleteConfirmed(id))
  assert_true(session.model.shows(test_id(1)))
  assert_true(session.model.index == session.model.index.covered())
}

///|
test "the deletion of a document that was never stored is announced at once" {
  let session = Session77::start()
  session.send(CreateRequested)
  guard session.model.page is Editing({ generation, .. }) &&
    session.model.mounted() is Some(id) else {
    fail("no new document")
  }
  session.send(TextChanged(generation, ReplaceAll("new"), test_time(3000.0)))
  session.send(UrlChanged(test_url("https://loomark.test/#/")))
  session.send(IndexDeleteRequested(id))
  assert_true(session.announces(DeleteConfirmed(id), id))
}

///|
test "a stored deletion is announced before the cloud confirms it" {
  let session = Session77::start()
  session.visit(far)
  session.downloaded()
  session.answer(Written(far, Done))
  session.send(UrlChanged(test_url("https://loomark.test/#/")))
  session.send(IndexDeleteRequested(far))
  session.send(DeleteConfirmed(far))
  let written = Sync(@sync_store.Msg::from_response(Written(far, Done)))
  assert_true(session.announces(written, far))
  assert_true(session.model.workspace.find(far) is Some(_))
}

///|
test "going elsewhere ends a sign-in that is being started" {
  let session = Session77::start()
  session.send(LogoutRequested)
  session.answer(LogoutCompleted(true))
  session.send(DocumentSelected(test_id(1)))
  guard session.model.sign_in.view(sign_in_readiness(session.model))
    is Available(begin) else {
    fail("signing in is not offered")
  }
  session.send(SignIn(Invoke(begin)))
  assert_true(session.model.sign_in.blocks_editing())
  // Not the echo of the URL that is shown already.
  session.visit(test_id(1))
  assert_true(session.model.sign_in.blocks_editing())
  session.visit(test_id(2))
  assert_false(session.model.sign_in.blocks_editing())
  assert_true(session.model.shows(test_id(2)))
  // Going back to the index ends it too, since it can only be cancelled in the
  // Editor.
  for
    msg in [
      NotesRequested(false),
      UrlChanged(test_url("https://loomark.test/#/")),
    ] {
    let session = { ..session, model: session.model, }
    session.send(SignIn(Invoke(begin)))
    assert_true(session.model.sign_in.blocks_editing())
    session.send(msg)
    assert_false(session.model.sign_in.blocks_editing())
  }
}

///|
test "a link goes on when the document that was being composed is deleted" {
  // Document 71 is known to nobody, so the link leads back to the index.
  let session = Session77::start()
  session.send(DocumentSelected(test_id(1)))
  session.send(DeleteRequested(test_id(1)))
  guard session.model.page is Editing(editing) else { fail("no document") }
  session.model = {
    ..session.model,
    page: Editing({ ..editing, composing: true, }),
  }
  session.visit(test_id(71))
  session.send(DeleteConfirmed(test_id(1)))
  assert_true(session.model.place == Index(None))
  assert_true(session.model.mounted() == Some(test_id(2)))
}

///|
test "going back to the index changes the history once and opens nothing" {
  // The link waits for an import, or leads nowhere.
  for id in [far, test_id(404)] {
    let session = Session77::start()
    session.send(DocumentSelected(test_id(1)))
    session.send(VisibilityChanged(false))
    session.visit(id)
    session.send(ImportFilesSelected([some_file()]))
    session.sign_in()
    if id == far {
      session.downloaded()
    }
    assert_true(session.model.place == Editor(Linked(AtDocument(id))))
    let (model, command) = update(
      session.model,
      NotesRequested(true),
      test_emit(),
      test_editor(),
    )
    let commands = @debug.to_string(command)
    assert_eq(commands.split("Nav").count(), 2, msg=commands)
    assert_true(commands.contains("NavBack"))
    assert_true(model.place == Index(None))
    assert_true(model.mounted() == Some(test_id(1)))
    assert_false(model.expects_import())
  }
}
