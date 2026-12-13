///|
#derive(Debug)
priv enum NavigationEvent {
  Start
  OnlyB
  DirectA
  DirectB
  Recheck
  OtherAccount
  Tombstone
  CardA
  SidebarA
  CardB
  SidebarB
  New
  Fail
  Retry
  Complete
  Delete
  DeleteNoId
  RetryCreation
  Missing
  Back
  Forward
  Notes
}

///|
priv enum NavigationCommand {
  Stay
  Push
  Replace
  GoBack
  PushIndex
}

///|
priv enum NavigationView {
  Index
  Loading
  Failed
  CreationFailed
  RetryAtIndex
  Editor
}

///|
priv enum NavigationUrl {
  Home
  A
  B
  Draft
}

///|
/// Feed Rabbita's URL notification back only after checking the command
/// that caused it. Browser traversal itself issues no app command.
fn replay_navigation(
  trace : Array[
    (NavigationEvent, NavigationCommand, NavigationView, NavigationUrl),
  ],
  report~ : Bool = false,
) -> Unit raise {
  let account = sync_test_account("account")
  let id = document_id("remote")
  let a = @documents.Key::replica(account, id)
  let single = trace[0].0 is OnlyB
  let b = source_key(if single { "one" } else { "two" })
  let body = @source_repository.RemoteDocument::Present(
    @source_repository.SavedRevision::parse(1),
    @source_repository.Content("remote", test_change_time(0)),
  )
  let snapshot = if single {
    @source_repository.SavedDocuments::from_documents([
      documents_test_document("one", "one"),
    ]).unwrap()
  } else {
    test_snapshot()
  }
  let editing = {
    ..test_editing(),
    documents: @documents.Model(snapshot).project_account(account),
  }
  let initial = test_model(
    Editing(editing),
    if single {
      @sync.State()
    } else {
      discovered_sync(account, body.entry(id).unwrap())
    },
  )
  let mut model = return_to_index(initial, editing)
  let mut attempt : @sync.OpenAttempt? = None
  let slots = [false]
  let mut position = 0
  let mut drafts = 0
  fn url(href : String) -> @url.Url raise {
    @url.parse("https://loomark.test/" + href)
  }
  let checked = trace.map(row => {
    let (event, expected, view, dest) = row
    if event is New || event is RetryCreation {
      drafts += 1
    }
    let draft = "draft-\{drafts}"
    let key = match dest {
      A => a
      B => b
      Draft => source_key(draft)
      Home => source_key("one")
    }
    let href = match dest {
      Home => "#/"
      _ => document_href(key)
    }
    let saved = model.page.saved_documents().unwrap()
    let mut commands = ""
    let mut sent = false
    fn send(msg : Msg) -> Unit {
      sent = true
      let fresh = if event is DeleteNoId { None } else { Some(draft) }
      let (next, cmd) = test_root_update(model, msg, id=fresh)
      commands += @debug.to_string(cmd)
      model = next
    }
    match event {
      Start | OnlyB => ()
      DirectA => {
        model = {
          ..test_model(Loading(false, NewDocument), @sync.State()),
          screen: startup_screen(Some(url(href))),
        }
        send(Opened(Ready(snapshot, snapshot.find(document_id("one")))))
        guard model.sync().session() is Resolving(request) else {
          fail("lookup")
        }
        let result = @sync.AccountResult::Resolved(account, "Writer")
        let (sync, discovery) = model.sync().resolved(request, result).0.begin_discovery()
        send(Sync(AccountResolved(request, result)))
        assert_false(commands.contains("DocumentGet"))
        assert_eq(model.sync(), sync)
        let entry = body.entry(id).unwrap()
        let observed = sync.discovered(
            account,
            discovery.unwrap(),
            Some([entry]),
          ).0
        guard observed.select(id).advance_selection(None) is (_, Fetch(open)) else {
          fail("GET")
        }
        attempt = Some(open)
        send(
          Sync(
            DiscoveryCompleted(account, discovery.unwrap(), Discovered([entry])),
          ),
        )
        assert_eq(commands.split("DocumentGet").count() - 1, 1, msg=commands)
      }
      Recheck | OtherAccount => {
        let old = attempt.unwrap()
        send(VisibilityChanged(false))
        guard model.sync().session() is Resolving(request) else {
          fail("recheck")
        }
        let stale = Msg::Sync(OpenCompleted(old, Found(body)))
        let (early, ignored) = test_root_update(model, stale)
        assert_eq(early.replication, model.replication)
        assert_false(@debug.to_string(ignored).contains("IndexedDBApply"))
        let result = @sync.AccountResult::Resolved(
          if event is OtherAccount {
            sync_test_account("other")
          } else {
            account
          },
          "Writer",
        )
        if view is Loading {
          let sync = model.sync().resolved(request, result).0
          guard sync.select(id).advance_selection(None) is (_, Fetch(open)) else {
            fail("resume")
          }
          assert_true(old != open)
          attempt = Some(open)
        }
        send(Sync(AccountResolved(request, result)))
        assert_eq(
          commands.split("DocumentGet").count() - 1,
          if view is Loading {
            1
          } else {
            0
          },
        )
        let resumed = model
        send(stale)
        assert_eq(model.replication, resumed.replication)
        assert_false(commands.contains("IndexedDBApply"))
      }
      Tombstone =>
        send(
          Sync(
            OpenCompleted(
              attempt.unwrap(),
              Found(Deleted(@source_repository.SavedRevision::parse(2))),
            ),
          ),
        )
      DirectB => {
        model = {
          ..initial,
          screen: startup_screen(Some(url(document_href(b)))),
        }
        send(ViewportChanged(1024))
      }
      CardA | CardB => send(UrlRequested(Internal(url(href))))
      New if model.screen is Writing(_) => send(CreateRequested)
      New => send(UrlRequested(Internal(url("#/new"))))
      SidebarA => send(DocumentSelected(a))
      SidebarB => send(DocumentSelected(b))
      Fail => send(Sync(OpenCompleted(attempt.unwrap(), Unavailable)))
      Retry => {
        guard selection_activity(model) is Retryable(action) else {
          fail("missing retry")
        }
        guard model.replication.retry_selection(saved, action).1
          is Network(OpenRemote(next)) else {
          fail("expected GET")
        }
        attempt = Some(next)
        send(UrlRequested(Internal(url(document_href(a)))))
      }
      Complete => {
        let open = attempt.unwrap()
        if model.sync().has_selection() {
          guard model.replication.opened(saved, open, body).1
            is Some(Persist(write)) else {
            fail("expected write")
          }
          send(Sync(OpenCompleted(open, Found(body))))
          assert_true(model.screen is Browsing(_))
          send(Sync(ReplicaWriteCompleted(write, Ok(()))))
        } else {
          send(Sync(OpenCompleted(open, Found(body))))
          assert_true(
            model.page.saved_documents().unwrap().replica(account, id) is None,
          )
        }
      }
      Delete | DeleteNoId => {
        guard model.page is Editing(editing) &&
          editing.activation.key is Source(source) else {
          fail("mounted source")
        }
        let mounted = editing.activation.key
        guard expect_document_delete(editing.documents, mounted).effects
          is [DeleteSource(op)] else {
          fail("delete source")
        }
        if event is DeleteNoId {
          send(DeleteRequested(mounted))
        } else {
          send(IndexDeleteRequested(mounted))
        }
        send(DeleteConfirmed(mounted))
        send(DocumentDeleted(op, source))
        if event is Delete {
          assert_true(
            model.page is Editing(page) &&
            page.activation.key != mounted &&
            page.documents.text(mounted) is None,
          )
        }
      }
      RetryCreation => {
        send(RetryOpeningNewCreation)
        assert_true(
          model.page is Editing(page) &&
          page.activation.key == source_key(draft) &&
          page.documents.text(b) is None,
        )
      }
      Missing => send(UrlChanged(url(document_href(source_key("missing")))))
      Notes => send(NotesRequested(slots[position]))
      Back => position -= 1
      Forward => position += 1
    }
    let nav = match expected {
      Stay => None
      Push => Some(@browser.push_document(href))
      PushIndex => Some(@nav.push_url(href))
      Replace if dest is Home => Some(@nav.replace_url(href))
      Replace => Some(@browser.replace_document(href))
      GoBack => Some(@nav.back())
    }
    if nav is Some(cmd) {
      assert_true(commands.contains(@debug.to_string(cmd)), msg=commands)
      match expected {
        Push | PushIndex => {
          position += 1
          while slots.length() > position {
            ignore(slots.pop())
          }
          slots.push(expected is Push)
        }
        GoBack => position -= 1
        Replace if dest is Home => slots[position] = false
        _ => ()
      }
    }
    if nav is Some(_) || event is Back || event is Forward {
      if dest is A {
        guard model.replication.select(saved, id).1
          is Some(Network(OpenRemote(open))) else {
          fail("expected open")
        }
        attempt = Some(open)
      }
      send(UrlChanged(url(href)))
    }
    assert_eq(!sent, event is (Start | OnlyB))
    let nav_count = if nav is Some(_) { 1 } else { 0 }
    assert_eq(commands.split("Nav").count() - 1, nav_count, msg=commands)
    match view {
      CreationFailed | RetryAtIndex => {
        assert_true(model.page is OpeningNew(_, NewDocument))
        if view is RetryAtIndex {
          assert_true(model.screen is Browsing({ position: AtIndex, .. }))
        }
      }
      Index =>
        assert_true(
          model.screen is Browsing({ position: AtIndex, .. }) &&
          !model.sync().has_selection(),
        )
      Loading | Failed => {
        assert_true(
          model.screen is Browsing({ position: OpeningLink(position), .. }) &&
          position == a,
        )
        guard selected_card(model) is Some((card, retry)) else {
          fail("no card")
        }
        assert_eq(card, a)
        assert_eq(retry is Some(_), view is Failed)
      }
      Editor => {
        assert_true(model.screen == Writing(AtDocument(key)))
        assert_true(model.page is Editing(page) && page.activation.key == key)
      }
    }
    event
  })
  if report {
    println(
      "edge navigation " + checked.map(e => @debug.to_string(e)).join(" "),
    )
  }
}
