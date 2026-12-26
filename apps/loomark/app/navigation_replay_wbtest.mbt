///|
#derive(Debug)
priv enum NavigationEvent {
  Start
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
fn stored_source_doc(
  id : DocumentId,
  text : String,
  changed_at : Double,
) -> @sync_core.StoredDoc {
  @sync_core.StoredDoc::on_device(
    id,
    text,
    @sync_core.ChangeTime::parse(changed_at) catch {
      _ => abort("invalid test changed_at")
    },
  )
}

///|
fn navigation_stored(
  one : DocumentId,
  two : DocumentId,
) -> (Array[@sync_core.StoredDoc], DocumentId?) {
  (
    [
      stored_source_doc(one, "one", 2000.0),
      stored_source_doc(two, "two", 1000.0),
    ],
    Some(one),
  )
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
  let editor = test_editor()
  let emit = test_emit()
  let acct = test_account(1)
  let other_acct = test_account(2)
  let one = test_id(1)
  let two = test_id(2)
  let a = test_id(99)
  let b = two
  let stored = navigation_stored(one, two)
  let entry = @sync_core.RemoteEntry::Present(
    a,
    test_rev(1.0),
    "remote",
    test_time(0.0),
    path=None,
  )
  let remote_doc = @sync_core.RemoteDocument::Present(
    test_rev(1.0),
    "remote",
    test_time(0.0),
    path=None,
  )
  let (booted, _) = initial_state(
    emit,
    false,
    NewDocument,
    Browsing({ position: AtIndex, card_deletion: None, }),
    initial_hint=stored.1,
  )
  let (booted, _) = update(
    booted,
    Sync(@sync_store.Msg::from_response(Opened(Ok(stored.0)))),
    emit,
    editor,
  )
  let (booted, _) = update(
    booted,
    Sync(
      @sync_store.Msg::from_response(AccountResolved(Resolved(acct, "Writer"))),
    ),
    emit,
    editor,
  )
  let (initial, _) = update(
    booted,
    Sync(
      @sync_store.Msg::from_response(
        DiscoveryCompleted(acct, Discovered([entry])),
      ),
    ),
    emit,
    editor,
  )
  let mut model = initial
  let slots = [false]
  let mut position = 0
  let mut drafts = 0
  let mut last_open_gen : Int32 = 0
  fn url(href : String) -> @url.Url raise {
    @url.parse("https://loomark.test/" + href)
  }
  let checked = trace.map(row => {
    let (event, expected, view, dest) = row
    if event is New {
      drafts += 1
    }
    let draft = test_id(100 + drafts)
    let key = match dest {
      A => a
      B => b
      Draft => draft
      Home => one
    }
    let href = match dest {
      Home => "#/"
      _ => document_href(model.workspace, key)
    }
    let mut commands = ""
    let log : Array[@sync_core.IoEffect] = []
    let mut sent = false
    fn send(msg : Msg) -> Unit {
      sent = true
      let (next, cmd, emitted_io) = update_with_io(
        model,
        msg,
        emit,
        editor,
        fresh_id=() => Some(draft),
        now=() => test_time(5000.0 + drafts.to_double()),
      )
      for eff in emitted_io {
        if eff is FetchRemote(_, _, Some(g)) {
          last_open_gen = g
        }
      }
      log.append(emitted_io)
      model = next
      commands = commands + @debug.to_string(cmd)
    }
    match event {
      Start => ()
      DirectA => {
        let (cold, _) = initial_state(
          emit,
          false,
          NewDocument,
          startup_screen(Some(url(href))),
          initial_hint=stored.1,
        )
        model = cold
        send(Sync(@sync_store.Msg::from_response(Opened(Ok(stored.0)))))
        send(
          Sync(
            @sync_store.Msg::from_response(
              AccountResolved(Resolved(acct, "Writer")),
            ),
          ),
        )
        assert_false(log.iter().any(e => e is FetchRemote(_, _, _)))
        send(
          Sync(
            @sync_store.Msg::from_response(
              DiscoveryCompleted(acct, Discovered([entry])),
            ),
          ),
        )
        assert_eq(log.filter(e => e is FetchRemote(_, _, _)).length(), 1)
      }
      Recheck => {
        let stale_gen = last_open_gen
        send(VisibilityChanged(false))
        send(
          Sync(
            @sync_store.Msg::from_response(
              AccountResolved(Resolved(acct, "Writer")),
            ),
          ),
        )
        assert_eq(
          log.filter(e => e is FetchRemote(_, _, _)).length(),
          if view is Loading {
            1
          } else {
            0
          },
        )
        assert_false(log.iter().any(e => e is SaveDoc(_, _)))
        if view is Loading {
          let resumed = model
          send(
            Sync(
              @sync_store.Msg::from_response(
                RemoteFetched(acct, a, Found(remote_doc), Some(stale_gen)),
              ),
            ),
          )
          assert_eq(model.workspace, resumed.workspace)
        }
      }
      OtherAccount => {
        send(VisibilityChanged(false))
        send(
          Sync(
            @sync_store.Msg::from_response(
              AccountResolved(Resolved(other_acct, "Writer")),
            ),
          ),
        )
        send(
          Sync(
            @sync_store.Msg::from_response(
              DiscoveryCompleted(other_acct, Discovered([])),
            ),
          ),
        )
      }
      Tombstone =>
        send(
          Sync(
            @sync_store.Msg::from_response(
              RemoteFetched(
                acct,
                a,
                Found(Deleted(test_rev(2.0))),
                Some(last_open_gen),
              ),
            ),
          ),
        )
      DirectB => {
        model = {
          ..initial,
          screen: startup_screen(Some(url(document_href(initial.workspace, b)))),
        }
        send(ViewportChanged(1024.0))
      }
      CardA | CardB => send(UrlRequested(Internal(url(href))))
      New if model.screen is Writing(_) => send(CreateRequested)
      New => send(UrlRequested(Internal(url("#/new"))))
      SidebarA => send(DocumentSelected(a))
      SidebarB => send(DocumentSelected(b))
      Fail =>
        send(
          Sync(
            @sync_store.Msg::from_response(
              RemoteFetched(acct, a, Unavailable, Some(last_open_gen)),
            ),
          ),
        )
      Retry =>
        send(UrlRequested(Internal(url(document_href(model.workspace, a)))))
      Complete => {
        send(
          Sync(
            @sync_store.Msg::from_response(
              RemoteFetched(acct, a, Found(remote_doc), Some(last_open_gen)),
            ),
          ),
        )
        if model.workspace.remote_open() is Committing({ id: cid, .. }, rid) {
          send(Sync(@sync_store.Msg::from_response(DocSaved(rid, cid, true))))
        }
      }
      Delete => {
        guard model.page is Editing(editing) else { fail("mounted doc") }
        let mounted = editing.id()
        send(IndexDeleteRequested(mounted))
        send(DeleteConfirmed(mounted))
        send(Sync(@sync_store.Msg::from_response(DocDeleted(1, mounted, true))))
        assert_true(
          model.page is Editing(page) &&
          page.id() != mounted &&
          model.workspace.find(mounted) is None,
        )
      }
      Missing =>
        send(UrlChanged(url(document_href(model.workspace, test_id(404)))))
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
      send(UrlChanged(url(href)))
    }
    assert_eq(!sent, event is Start)
    let nav_count = if nav is Some(_) { 1 } else { 0 }
    assert_eq(commands.split("Nav").count() - 1, nav_count, msg=commands)
    match view {
      Index =>
        assert_true(
          model.screen is Browsing({ position: AtIndex, .. }) &&
          model.workspace.remote_open() is Idle,
        )
      Loading | Failed => {
        assert_true(
          model.screen is Browsing({ position: OpeningLink(pos, _), .. }) &&
          pos == a,
        )
        if view is Loading {
          assert_true(
            model.workspace.remote_open()
            is (Fetching(oid) | Committing({ id: oid, .. }, _)) &&
            oid == a,
          )
        } else {
          assert_true(model.workspace.remote_open() is Failed(id) && id == a)
        }
      }
      Editor => {
        assert_true(model.screen == Writing(AtDocument(key)))
        assert_true(model.page is Editing(page) && page.id() == key)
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
