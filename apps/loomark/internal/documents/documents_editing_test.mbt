///|
fn editing_fixture_id(value : String) -> @source_repository.DocumentId {
  @source_repository.DocumentId::parse(value) catch {
    _ => abort("valid editing fixture identity")
  }
}

///|
fn editing_fixture_document(
  id : String,
  text : String,
) -> @source_repository.Document {
  @source_repository.Document::create(
    editing_fixture_id(id),
    text,
    test_change_time(0.0),
  )
}

///|
fn editing_fixture_model() -> @documents.Model {
  @documents.Model(
    @source_repository.SavedDocuments::from_documents([
      editing_fixture_document("a0000000-0000-4000-8000-000000000011", "one"),
      editing_fixture_document("a0000000-0000-4000-8000-000000000012", "two"),
    ]).unwrap(),
  )
}

///|
fn editing_fixture_key(id : String) -> @documents.Key {
  @documents.Key::source(editing_fixture_id(id))
}

///|
fn editing_recent_text(
  model : @documents.Model,
  key : @documents.Key,
) -> String? {
  let entries = model.recent()
  entries
  .exact_view()
  .search_by(entry => entry.key == key)
  .map(index => entries[index].source)
}

///|
fn editing_applied(outcome : @documents.Update) -> @documents.Transition raise {
  match outcome {
    Applied(transition) => transition
    Unchanged | Superseded => fail("expected an applied document update")
  }
}

///|
test "editing updates text immediately but publishes Recent after the quiet callback" {
  let key = editing_fixture_key("a0000000-0000-4000-8000-000000000011")
  let (documents, _) = match
    editing_fixture_model().edit(key, "changed", test_change_time(0.0)) {
    Changed(transition) => (transition.model, transition.effects)
    SameText => fail("unexpected unchanged edit")
  }
  assert_eq(documents.text(key), Some("changed"))
  assert_eq(editing_recent_text(documents, key), Some("one"))
  guard documents.pending_edits() is [(pending_key, stale_revision)] &&
    pending_key == key else {
    fail("expected a pending edit")
  }

  let (documents, _) = match
    documents.edit(key, "newer", test_change_time(0.0)) {
    Changed(transition) => (transition.model, transition.effects)
    SameText => fail("unexpected unchanged edit")
  }
  assert_eq(documents.text(key), Some("newer"))
  assert_true(
    documents.update(ApplyPendingEdit(key, stale_revision)) is Superseded,
  )
  assert_eq(documents.text(key), Some("newer"))
  assert_eq(editing_recent_text(documents, key), Some("one"))
  guard documents.pending_edits() is [(pending_key, revision)] &&
    pending_key == key else {
    fail("newer edit must remain pending")
  }
  let applied = editing_applied(
    documents.update(ApplyPendingEdit(key, revision)),
  )
  assert_eq(applied.model.text(key), Some("newer"))
  assert_eq(editing_recent_text(applied.model, key), Some("newer"))
  assert_true(applied.model.pending_edits().is_empty())
}

///|
test "index text excludes IME composition and includes the committed edit before the lead settles" {
  let key = editing_fixture_key("a0000000-0000-4000-8000-000000000011")
  let composing = editing_applied(
      editing_fixture_model().update(CompositionStarted(key)),
    ).model
  guard composing.edit(key, "かな", test_change_time(1.0)) is Changed(edit) else {
    fail("expected a composition edit")
  }
  let row = (model : @documents.Model) => {
    model.recent().iter().find_first(r => r.key == key).unwrap()
  }
  assert_eq(row(edit.model).index_text, "one")
  let committed = editing_applied(edit.model.update(CompositionEnded(key))).model
  assert_eq(row(committed).index_text, "かな")
}

///|
test "the first composition in a new document never publishes provisional text" {
  let id = editing_fixture_id("a0000000-0000-4000-8000-000000000013")
  let key = @documents.Key::source(id)
  let created = editing_fixture_model().create(id, test_change_time(0.0)).model
  let composing = editing_applied(created.update(CompositionStarted(key))).model
  guard composing.edit(key, "か", test_change_time(1.0)) is Changed(edit) else {
    fail("expected first edit")
  }
  assert_eq(edit.model.recent()[0].index_text, "")
  assert_eq(editing_recent_text(edit.model, key), Some(""))
  let committed = editing_applied(edit.model.update(CompositionEnded(key))).model
  assert_eq(committed.recent()[0].index_text, "か")
}

///|
test "returning exactly to saved text cancels pending work and Recent lead" {
  let key = editing_fixture_key("a0000000-0000-4000-8000-000000000011")
  let (documents, _) = match
    editing_fixture_model().edit(key, "changed", test_change_time(0.0)) {
    Changed(transition) => (transition.model, transition.effects)
    SameText => fail("unexpected unchanged edit")
  }
  let (documents, effects) = match
    documents.edit(key, "one", test_change_time(0.0)) {
    Changed(transition) => (transition.model, transition.effects)
    SameText => fail("unexpected unchanged edit")
  }
  assert_true(effects.is_empty())
  assert_eq(documents.text(key), Some("one"))
  assert_true(documents.save_status(key) is Some(Clean))
  assert_true(documents.pending_edits().is_empty())
  assert_eq(editing_recent_text(documents, key), Some("one"))
}

///|
test "first edit to New establishes a public Recent entry" {
  let id = editing_fixture_id("a0000000-0000-4000-8000-000000000013")
  let documents = @documents.Model(
    @source_repository.SavedDocuments::from_documents([]).unwrap(),
  )
  let created = documents.create(id, test_change_time(0.0))
  let key = @documents.Key::source(id)
  assert_eq(
    created.model.document(key).map(document => document.text()),
    Some(""),
  )
  assert_eq(editing_recent_text(created.model, key), None)
  assert_true(created.effects.is_empty())
  assert_eq(created.model.snapshot(), documents.snapshot())
  let (documents, _) = match
    created.model.edit(key, "first", test_change_time(0.0)) {
    Changed(transition) => (transition.model, transition.effects)
    SameText => fail("unexpected unchanged edit")
  }
  assert_eq(documents.text(key), Some("first"))
  assert_eq(editing_recent_text(documents, key), Some("first"))
}

///|
test "an edited New remains a fallback before saving and after a failed save" {
  let excluded = editing_fixture_key("a0000000-0000-4000-8000-000000000011")
  let id = editing_fixture_id("a0000000-0000-4000-8000-000000000013")
  let key = @documents.Key::source(id)
  let created = editing_fixture_model().create(id, test_change_time(1.0)).model
  assert_eq(
    created.next_document(excluded).map(target => target.key),
    Some(editing_fixture_key("a0000000-0000-4000-8000-000000000012")),
  )
  guard created.edit(key, "draft", test_change_time(2.0)) is Changed(edited) else {
    fail("expected first edit")
  }
  let retained = edited.model.discard_untouched(key)
  assert_eq(retained.next_document(excluded).unwrap().key, key)
  let saving = editing_applied(retained.update(VisibilityFlushAll))
  guard saving.effects is [PersistSource(operation)] else { fail("save") }
  let failed = editing_applied(
    saving.model.update(SaveFailed(operation, WriteFailed)),
  )
  let retained = failed.model.discard_untouched(key)
  let target = retained.next_document(excluded).unwrap()
  assert_eq(target.key, key)
  assert_eq(target.document.text(), "draft")
  assert_eq(retained.text(key), Some("draft"))
  assert_true(retained.save_status(key) is Some(SaveFailed(WriteFailed)))
}

///|
test "repeated New releases only the previous untouched document" {
  let first = editing_fixture_id("a0000000-0000-4000-8000-000000000013")
  let second = editing_fixture_id("a0000000-0000-4000-8000-000000000014")
  let initial = editing_fixture_model()
  let created = initial.create(first, test_change_time(1.0)).model
  let next = created.create(second, test_change_time(2.0)).model
  let switched = next.discard_untouched(@documents.Key::source(first))
  assert_eq(switched.text(@documents.Key::source(first)), None)
  assert_eq(switched.text(@documents.Key::source(second)), Some(""))
  assert_true(
    switched.discard_untouched(@documents.Key::source(second)) == initial,
  )
}

///|
test "empty Import is immediately visible and requests persistence" {
  let id = editing_fixture_id("a0000000-0000-4000-8000-000000000014")
  let key = @documents.Key::source(id)
  let created = editing_applied(
    @documents.Model(
      @source_repository.SavedDocuments::from_documents([]).unwrap(),
    ).update(Imported(id, "", test_change_time(0.0))),
  )
  guard created.effects is [PersistSource(operation)] else {
    fail("empty Import must persist immediately")
  }
  assert_eq(operation.key, key)
  assert_eq(operation.document.text(), "")
  assert_eq(created.model.text(key), Some(""))
  assert_eq(created.model.document(key), Some(operation.document))
  assert_true(created.model.save_status(key) is Some(Unsaved))
  assert_eq(editing_recent_text(created.model, key), Some(""))
  assert_eq(created.model.snapshot().find(id), None)
  assert_true(created.model.discard_untouched(key) == created.model)
}

///|
test "saved activation remains resumable while an ephemeral New does not" {
  let original_id = editing_fixture_id("a0000000-0000-4000-8000-000000000011")
  let original_key = @documents.Key::source(original_id)
  let (documents, _) = match
    editing_fixture_model().edit(original_key, "one!", test_change_time(0.0)) {
    Changed(transition) => (transition.model, transition.effects)
    SameText => fail("unexpected unchanged edit")
  }
  assert_eq(
    documents.document(original_key).map(document => document.text()),
    Some("one!"),
  )
  assert_true(
    documents.selectable_document(original_key).unwrap().resume_hint is Some(_),
  )
  assert_eq(
    documents.snapshot().find(original_id).map(document => document.text()),
    Some("one"),
  )

  let new_id = editing_fixture_id("a0000000-0000-4000-8000-000000000015")
  let documents = documents.create(new_id, test_change_time(0.0)).model
  let new_key = @documents.Key::source(new_id)
  assert_eq(
    documents.document(new_key).map(document => document.text()),
    Some(""),
  )
  assert_true(
    documents.selectable_document(new_key).unwrap().resume_hint is None,
  )
}

///|
test "duplicate text edit is SameText" {
  let key = editing_fixture_key("a0000000-0000-4000-8000-000000000011")
  let (documents, _) = match
    editing_fixture_model().edit(key, "one!", test_change_time(0.0)) {
    Changed(transition) => (transition.model, transition.effects)
    SameText => fail("unexpected unchanged edit")
  }
  assert_true(documents.edit(key, "one!", test_change_time(0.0)) is SameText)
}

///|
test "creation rejects saved and ephemeral identities without replacing their documents" {
  let existing_id = editing_fixture_id("a0000000-0000-4000-8000-000000000011")
  let new_id = editing_fixture_id("a0000000-0000-4000-8000-000000000016")
  let documents = editing_fixture_model().create(new_id, test_change_time(0.0)).model
  for id in [existing_id, new_id] {
    let refusal = try {
      ignore(documents.create(id, test_change_time(0.0)))
      None
    } catch {
      error => Some(error)
    }
    assert_eq(
      refusal,
      Some(
        @documents.CreateError::DocumentAlreadyExists(
          @documents.Key::source(id),
        ),
      ),
    )
  }
  assert_eq(documents.text(@documents.Key::source(existing_id)), Some("one"))
  assert_eq(documents.text(@documents.Key::source(new_id)), Some(""))
}

///|
test "an edit takes its Change time, and returning to the saved text restores the saved one" {
  let id = "a0000000-0000-4000-8000-000000000011"
  let key = editing_fixture_key(id)
  fn change_time(model : @documents.Model) -> @source_repository.ChangeTime? {
    let entries = model.recent()
    entries
    .exact_view()
    .search_by(entry => entry.key == key)
    .map(index => entries[index].index_key.0)
  }

  guard editing_fixture_model().edit(key, "changed", test_change_time(5.0))
    is Changed({ model: changed, .. }) else {
    fail("expected the edit to change the text")
  }
  assert_eq(change_time(changed), Some(test_change_time(5.0)))
  guard changed.edit(key, "one", test_change_time(9.0))
    is Changed({ model: reverted, effects, }) else {
    fail("expected the revert to change the text")
  }
  assert_eq(change_time(reverted), Some(test_change_time(0.0)))
  assert_true(effects.is_empty())
}

///|
fn test_change_time(value : Double) -> @source_repository.ChangeTime {
  @source_repository.ChangeTime::parse(value) catch {
    _ => abort("change time")
  }
}

///|
test "the fallback document is the first one in the Document index" {
  let document = (id : String, time : Double) => {
    @source_repository.Document::create(
      editing_fixture_id(id),
      id,
      test_change_time(time),
    )
  }
  let a = "a0000000-0000-4000-8000-000000000011"
  let b = "a0000000-0000-4000-8000-000000000012"
  let c = "a0000000-0000-4000-8000-000000000013"
  let model = @documents.Model(
    @source_repository.SavedDocuments::from_documents([
      document(a, 9.0),
      document(b, 1.0),
      document(c, 5.0),
    ]).unwrap(),
  )
  assert_eq(
    model.next_document(editing_fixture_key(a)).map(target => target.key),
    Some(editing_fixture_key(c)),
  )
  guard model.delete(editing_fixture_key(c)) is Accepted(deleting) else {
    fail("expected pending deletion")
  }
  assert_eq(
    deleting.model
    .next_document(editing_fixture_key(a))
    .map(target => target.key),
    Some(editing_fixture_key(b)),
  )
}
