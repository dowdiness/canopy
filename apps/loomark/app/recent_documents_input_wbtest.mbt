///|
fn input_for(
  documents : @documents.Model,
) -> Array[@recent_documents.Seed[@documents.Key]] {
  recent_document_seeds({ ..test_editing(), documents, }, []).to_array()
}

///|
test "empty imported document remains listed after failed save and deletes locally" {
  let documents = @documents.Model(test_snapshot())
  let transition = expect_document_update(
    documents,
    @documents.Msg::Imported(document_id("empty"), "", test_change_time(0.0)),
  )
  let documents = transition.model
  let decisions = transition.effects
  guard decisions is [@documents.Action::PersistSource(operation)] else {
    fail("import save")
  }
  let transition = expect_document_update(
    documents,
    @documents.Msg::SaveFailed(operation, WriteFailed),
  )
  let documents = transition.model
  let seeds = input_for(documents)
  assert_true(
    seeds.exists(seed => {
      seed.docid() == source_key("empty") && seed.source() == ""
    }),
  )
  let transition = expect_document_delete(documents, source_key("empty"))
  let documents = transition.model
  let decisions = transition.effects
  assert_true(decisions.is_empty())
  assert_true(
    !input_for(documents).exists(seed => seed.docid() == source_key("empty")),
  )
}

///|
test "edited New returning empty stays listed before and after lead acceptance" {
  let documents = @documents.Model(test_snapshot())
  let transition = documents.create(document_id("new"), test_change_time(0.0))
  let documents = transition.model
  let transition = expect_document_edit(documents, source_key("new"), "first")
  let documents = transition.model
  let transition = expect_document_edit(documents, source_key("new"), "")
  let documents = transition.model
  assert_true(
    input_for(documents).exists(seed => {
      seed.docid() == source_key("new") && seed.source() == "first"
    }),
  )
  let revision = pending_revision(documents, source_key("new"))
  let transition = expect_document_update(
    documents,
    @documents.Msg::ApplyPendingEdit(source_key("new"), revision),
  )
  let documents = transition.model
  assert_true(
    input_for(documents).exists(seed => {
      seed.docid() == source_key("new") && seed.source() == ""
    }),
  )
}

///|
test "untouched New is excluded while loaded saved empty is admitted" {
  let saved = @source_repository.SavedDocuments::from_documents([
    documents_test_document("empty", ""),
  ]).unwrap()
  let documents = @documents.Model(saved)
  let transition = documents.create(document_id("new"), test_change_time(0.0))
  let documents = transition.model
  let seeds = input_for(documents)
  assert_true(
    seeds.exists(seed => {
      seed.docid() == source_key("empty") && seed.source() == ""
    }),
  )
  assert_false(seeds.exists(seed => seed.docid() == source_key("new")))
}

///|
test "loaded saved rows retain lexical order" {
  let saved = @source_repository.SavedDocuments::from_documents([
    documents_test_document("z", "z"),
    documents_test_document("a", "a"),
  ]).unwrap()
  let seeds = input_for(@documents.Model(saved))
  assert_true(
    seeds.map(seed => seed.docid()) == [source_key("a"), source_key("z")],
  )
}

///|
test "adapter preserves accepted sources and page-local row order" {
  let documents = @documents.Model(test_snapshot())
  guard documents.edit(source_key("two"), "second", test_change_time(1.0))
    is @documents.Edit::Changed(transition) else {
    fail("edit two")
  }
  let documents = transition.model
  let two_revision = pending_revision(documents, source_key("two"))
  let transition = expect_document_update(
    documents,
    @documents.Msg::ApplyPendingEdit(source_key("two"), two_revision),
  )
  let documents = transition.model
  guard documents.edit(source_key("one"), "first", test_change_time(2.0))
    is @documents.Edit::Changed(transition) else {
    fail("edit one")
  }
  let documents = transition.model
  let one_revision = pending_revision(documents, source_key("one"))
  let transition = expect_document_update(
    documents,
    @documents.Msg::ApplyPendingEdit(source_key("one"), one_revision),
  )
  let documents = transition.model
  let seeds = input_for(documents)
  assert_true(
    seeds.map(seed => seed.docid()) == [source_key("one"), source_key("two")],
  )
  assert_eq(seeds.map(seed => seed.source()), ["first", "second"])
}

///|
test "returning after switching documents searches even the previous pending edit" {
  let editing = test_editing()
  let documents = expect_document_edit(
      editing.documents,
      source_key("two"),
      "revised",
    ).model
  let editing = { ..editing, documents, }
  let model = test_model(Editing(editing), @sync.State())
  assert_true(input_for(documents).any(s => s.source() == "two"))
  assert_true(
    index_seeds(model, editing).any(s => {
      s.key == source_key("two") && s.text == "revised"
    }),
  )
}

///|
test "adapter selects the Editing Document by ID" {
  let seeds = input_for(test_editing().documents)
  let one = seeds
    .iter()
    .find_first(seed => seed.docid() == source_key("one"))
    .unwrap()
  let two = seeds
    .iter()
    .find_first(seed => seed.docid() == source_key("two"))
    .unwrap()
  assert_true(one.selection() is @recent_documents.Selection::Editing)
  assert_true(two.selection() is @recent_documents.Selection::Selectable)
}

///|
test "local and remote documents share one Change time order" {
  fn at(id : String, time : Double) -> @source_repository.Document {
    @source_repository.Document::create(
      document_id(id),
      id,
      test_change_time(time),
    )
  }

  let saved = @source_repository.SavedDocuments::from_documents([
    at("older local", 10.0),
    at("newer local", 30.0),
  ]).unwrap()
  let account = @source_repository.AccountId::parse("account") catch {
    _ => abort("account")
  }
  fn remote(id : String, time : Double) -> @source_repository.RemoteEntry {
    @source_repository.RemoteEntry::Present(
      document_id(id),
      @source_repository.SavedRevision::parse(1.0) catch {
        _ => abort("rev")
      },
      id,
      test_change_time(time),
    )
  }

  let other = @source_repository.AccountId::parse("other") catch {
    _ => abort("account")
  }
  let snapshot = saved
    .apply_replica(
      @source_repository.DocumentReplica(other, at("middle remote", 20)),
    )
    .apply_replica(@source_repository.DocumentReplica(account, at("known", 50)))
  let remote_seeds = remote_document_seeds(
    Some({
      account,
      entries: [
        remote("middle remote", 20.0),
        remote("newest remote", 40.0),
        remote("known", 50.0),
      ],
      excluded: @documents.Model(snapshot).catalog_exclusions(account),
      can_activate: true,
    }),
  )
  let seeds = recent_document_seeds(
    { ..test_editing(), documents: @documents.Model(saved), },
    remote_seeds,
  ).to_array()
  assert_eq(seeds.map(seed => seed.source()), [
    "newest remote", "newer local", "middle remote", "older local",
  ])
}

///|
test "URL membership matches the index for remote, hidden and deleting replicas" {
  let account = @source_repository.AccountId::parse("owner")
  let other = @source_repository.AccountId::parse("other")
  let id = document_id("one")
  let revision = @source_repository.SavedRevision::parse(1)
  let entry = @source_repository.RemoteEntry::Present(
    id,
    revision,
    "remote",
    test_change_time(1),
  )
  let sync = discovered_sync(account, entry)
  let saved = test_synced_snapshot(account)
  let deleting = saved.apply_replica_write(
    saved.replica(account, id).unwrap().request_deletion(),
  )
  let live = @documents.Model(saved).project_account(account)
  let key = @documents.Key::replica(account, id)
  let pending = expect_document_delete(live, key).model
  for
    (documents, expected) in [
      (@documents.Model(test_synced_snapshot(other)), true),
      (live, true),
      (pending, true),
      (live.hide_accounts(), false),
      (@documents.Model(deleting).project_account(account), false),
    ] {
    let editing = { ..test_editing(), documents, }
    let model = test_model(Editing(editing), sync)
    let rows = listed_documents(model, editing).filter(row => {
      row.1.docid() == key
    })
    assert_eq(rows.length(), if expected { 1 } else { 0 })
    assert_eq(is_listed(model, editing, key), expected)
    assert_false(is_listed(model, editing, @documents.Key::replica(other, id)))
  }
}

///|
test "recent rows agree with activation and settled text during edits and deletion" {
  let editing = test_editing()
  let one = source_key("one")
  let pending = expect_document_delete(editing.documents, source_key("two"))
  guard pending.effects is [DeleteSource(op)] else { fail("deletion") }
  let failed = expect_document_update(
      pending.model,
      DeleteFailed(op, WriteFailed),
    ).model
  let composing = expect_document_update(
      editing.documents,
      CompositionStarted(one),
    ).model
  let changed = expect_document_edit(editing.documents, one, "new").model
  let created = editing.documents.create(
      document_id("new"),
      test_change_time(1.0),
    ).model
  for
    documents in [
      editing.documents,
      pending.model,
      failed,
      composing,
      changed,
      created,
    ] {
    let current = { ..editing, documents, }
    for row in recent_document_seeds(current, []).to_array() {
      let key = row.docid()
      let (selected, _) = test_root_update(
        test_model(Editing(current), @sync.State()),
        DocumentSelected(key),
      )
      assert_eq(
        row.selection() is Selectable,
        selected.page is Editing(after) &&
        after.activation.key == key &&
        after.activation.generation != current.activation.generation,
      )
      assert_eq(documents.settled_text(key), Some(row.source()))
    }
    assert_eq(documents.settled_text(source_key("new")), None)
  }
}
