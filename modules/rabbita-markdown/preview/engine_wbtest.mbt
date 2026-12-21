///|
fn replace_edit(
  source : String,
  start~ : Int32,
  delete_len~ : Int32,
  inserted~ : String,
) -> @text_area.TextEdit raise {
  @text_area.Changes(
    @text_change.ChangeSet::replace(
      old_length=source.length(),
      start~,
      end=start + delete_len,
      text=inserted,
    ),
  )
}

///|
test "PreviewEngine rejects an operation owned by an older activation" {
  let engine = PreviewEngine::PreviewEngine()
  assert_true(engine.activate_generation(1))
  guard engine.prepare_owned(1, "# First\n") is Some(Ok(first)) else {
    fail("current activation should prepare")
  }
  assert_true(engine.accept(first))
  let next_lazy_key_floor = engine.next_lazy_key
  assert_true(engine.activate_generation(2))
  guard engine.prepare_owned(1, "# Stale\n") is None else {
    fail("stale activation should not prepare")
  }
  guard engine.state is NoPair else {
    fail("stale preparation mutated the new activation")
  }
  guard engine.prepare_owned(2, "# Current\n") is Some(Ok(current)) else {
    fail("new activation should prepare")
  }
  assert_true(engine.accept(current))
  guard engine.accepted_render is Some(accepted) else {
    fail("new activation did not accept renderer state")
  }
  for key in accepted.lazy_keys {
    assert_true(key >= next_lazy_key_floor)
  }
  assert_true(engine.next_lazy_key > next_lazy_key_floor)
  assert_false(engine.discard_owned(1))
  guard engine.apply_owned(1, @text_area.ReplaceAll("# Stale\n"), "# Stale\n")
    is None else {
    fail("stale activation should not apply")
  }
  match engine.state {
    Healthy(source~, ..) => assert_eq(source, "# Current\n")
    NoPair | Broken => fail("stale operation changed current parser")
  }
  assert_false(engine.activate_generation(1))
}

///|
test "PreviewEngine stays uninitialized until preparation" {
  let engine = PreviewEngine::PreviewEngine()
  guard engine.state is NoPair else { abort("parser initialized too early") }
  assert_eq(
    engine.apply(@text_area.ReplaceAll("Text only"), "Text only"),
    Ok(()),
  )
  guard engine.state is NoPair else { abort("Text-only change created parser") }
}

///|
test "PreviewEngine prepares one semantic result and advances exact edits" {
  let engine = PreviewEngine::PreviewEngine()
  let initial = engine.prepare("Heading\n")
  guard initial is Ok(initial) else { abort("initial preparation failed") }
  assert_true(engine.accept(initial))
  assert_true(!initial.empty)

  let change = replace_edit("Heading\n", start=0, delete_len=0, inserted="# ")
  assert_eq(engine.apply(change, "# Heading\n"), Ok(()))
  let refreshed = engine.refresh("# Heading\n")
  guard refreshed is Ok(refreshed) else { abort("refresh failed") }
  assert_true(engine.accept(refreshed))
  assert_true(!refreshed.empty)
  match engine.state {
    Healthy(source~, ..) => assert_eq(source, "# Heading\n")
    NoPair | Broken => abort("expected healthy Preview parser")
  }
}

///|
test "PreviewEngine transports its lazy keys across previous-block matches" {
  let source = "Alpha.\n\nBeta.\n\nGamma.\n"
  let engine = PreviewEngine::PreviewEngine()
  guard engine.prepare(source) is Ok(initial_output) else {
    abort("initial key transport preparation failed")
  }
  assert_true(engine.accept(initial_output))
  guard engine.accepted_render is Some(initial) else {
    abort("initial renderer state missing")
  }
  let initial_keys = initial.lazy_keys.copy()

  let position = source.find("Beta").unwrap()
  let updated = source[:position].to_owned() +
    "Z" +
    source[position + 1:].to_owned()
  let change = replace_edit(source, start=position, delete_len=1, inserted="Z")
  assert_eq(engine.apply(change, updated), Ok(()))
  guard engine.refresh(updated) is Ok(current_output) else {
    abort("updated key transport refresh failed")
  }
  assert_true(engine.accept(current_output))
  guard engine.accepted_render is Some(current) else {
    abort("updated renderer state missing")
  }
  assert_eq(current.lazy_keys[0], initial_keys[0])
  assert_true(current.lazy_keys[1] != initial_keys[1])
  assert_eq(current.lazy_keys[2], initial_keys[2])
}

///|
test "PreviewEngine keeps lazy keys across several edits between renders" {
  let source = "Alpha.\n\nBeta.\n\nGamma.\n"
  let engine = PreviewEngine::PreviewEngine()
  guard engine.prepare(source) is Ok(initial_output) else {
    abort("initial preparation failed")
  }
  assert_true(engine.accept(initial_output))
  guard engine.accepted_render is Some(initial) else {
    abort("initial renderer state missing")
  }
  let initial_keys = initial.lazy_keys.copy()

  // Two keystrokes land inside Beta before the next render.
  let position = source.find("Beta").unwrap()
  let first = source[:position].to_owned() +
    "Z" +
    source[position + 1:].to_owned()
  let first_change = replace_edit(
    source,
    start=position,
    delete_len=1,
    inserted="Z",
  )
  assert_eq(engine.apply(first_change, first), Ok(()))
  let second = first[:position + 1].to_owned() +
    "Y" +
    first[position + 2:].to_owned()
  let second_change = replace_edit(
    first,
    start=position + 1,
    delete_len=1,
    inserted="Y",
  )
  assert_eq(engine.apply(second_change, second), Ok(()))
  guard engine.refresh(second) is Ok(current_output) else {
    abort("refresh after two edits failed")
  }
  assert_true(engine.accept(current_output))
  guard engine.accepted_render is Some(current) else {
    abort("updated renderer state missing")
  }
  assert_eq(current.lazy_keys[0], initial_keys[0])
  assert_true(current.lazy_keys[1] != initial_keys[1])
  assert_eq(current.lazy_keys[2], initial_keys[2])
}

///|
test "PreviewEngine rejects a stale rendered candidate before acceptance" {
  let source = "Alpha.\n\nBeta.\n\nGamma.\n"
  let engine = PreviewEngine::PreviewEngine()
  guard engine.prepare(source) is Ok(initial_output) else {
    abort("initial candidate preparation failed")
  }
  assert_true(engine.accept(initial_output))
  guard engine.accepted_render is Some(initial) else {
    abort("initial candidate was not accepted")
  }
  let initial_keys = initial.lazy_keys.copy()

  let beta = source.find("Beta").unwrap()
  let first_source = source[:beta].to_owned() +
    "Z" +
    source[beta + 1:].to_owned()
  assert_eq(
    engine.apply(
      replace_edit(source, start=beta, delete_len=1, inserted="Z"),
      first_source,
    ),
    Ok(()),
  )
  guard engine.refresh(first_source) is Ok(stale_output) else {
    abort("stale candidate refresh failed")
  }

  let gamma = first_source.find("Gamma").unwrap()
  let current_source = first_source[:gamma].to_owned() +
    "D" +
    first_source[gamma + 1:].to_owned()
  assert_eq(
    engine.apply(
      replace_edit(first_source, start=gamma, delete_len=1, inserted="D"),
      current_source,
    ),
    Ok(()),
  )
  guard engine.refresh(current_source) is Ok(current_output) else {
    abort("current candidate refresh failed")
  }

  assert_false(engine.accept(stale_output))
  assert_true(engine.accept(current_output))
  guard engine.accepted_render is Some(current) else {
    abort("current candidate was not accepted")
  }
  for key in current.lazy_keys {
    assert_true(!initial_keys.contains(key))
  }
}

///|
test "PreviewEngine rejects duplicate and out-of-bounds previous indexes" {
  assert_false(previous_block_indexes_are_valid([Some(0), Some(0)][:], 2))
  assert_false(previous_block_indexes_are_valid([Some(0), Some(2)][:], 2))
  assert_true(previous_block_indexes_are_valid([Some(1), Some(0)][:], 2))
}

///|
test "PreviewEngine refreshes every lazy key after structural fallback" {
  let source = "Alpha.\n\nBeta.\n"
  let engine = PreviewEngine::PreviewEngine()
  guard engine.prepare(source) is Ok(initial_output) else {
    abort("structural fallback preparation failed")
  }
  assert_true(engine.accept(initial_output))
  guard engine.accepted_render is Some(initial) else {
    abort("initial renderer state missing")
  }
  let initial_keys = initial.lazy_keys.copy()
  let position = source.find("Beta").unwrap()
  let inserted = "Inserted.\n\n"
  let changed = source[:position].to_owned() +
    inserted +
    source[position:].to_owned()
  let change = replace_edit(source, start=position, delete_len=0, inserted~)
  assert_eq(engine.apply(change, changed), Ok(()))
  guard engine.refresh(changed) is Ok(current_output) else {
    abort("structural fallback refresh failed")
  }
  assert_true(engine.accept(current_output))
  guard engine.accepted_render is Some(current) else {
    abort("fallback renderer state missing")
  }
  assert_eq(current.lazy_keys.length(), 3)
  for key in current.lazy_keys {
    assert_true(!initial_keys.contains(key))
  }
}

///|
test "PreviewEngine publishes lazy task-list HTML after an edit" {
  let source = "- [ ] todo\n\nTail text.\n"
  let engine = PreviewEngine::PreviewEngine()
  guard engine.prepare(source) is Ok(initial) else {
    abort("initial task-list preparation failed")
  }
  assert_true(engine.accept(initial))
  let initial_html = @rabbita_testing.server_side_render(() => initial.html)
  assert_true(initial_html.contains("type=\"checkbox\""))
  assert_true(!initial_html.contains("checked"))

  let position = source.find("[ ]").unwrap() + 1
  let checked_source = source[:position].to_owned() +
    "x" +
    source[position + 1:].to_owned()
  let change = replace_edit(source, start=position, delete_len=1, inserted="x")
  assert_eq(engine.apply(change, checked_source), Ok(()))
  guard engine.refresh(checked_source) is Ok(checked) else {
    abort("checked task-list refresh failed")
  }
  assert_true(engine.accept(checked))
  let checked_html = @rabbita_testing.server_side_render(() => checked.html)
  assert_true(checked_html.contains("type=\"checkbox\""))
  assert_true(checked_html.contains("checked"))
  assert_true(!checked_html.contains("[x]"))
}

///|
test "PreviewEngine keeps a healthy parser for ReplaceAll" {
  let engine = PreviewEngine::PreviewEngine()
  guard engine.prepare("Before\n") is Ok(before) else {
    abort("initial preparation failed")
  }
  assert_true(engine.accept(before))
  assert_eq(
    engine.apply(@text_area.ReplaceAll("# After\n"), "# After\n"),
    Ok(()),
  )
  guard engine.refresh("# After\n") is Ok(result) else {
    abort("ReplaceAll refresh failed")
  }
  assert_true(!result.empty)
  let html = @rabbita_testing.server_side_render(() => result.html)
  assert_true(html.contains("After"))
  assert_false(html.contains("Before"))
  match engine.state {
    Healthy(source~, ..) => assert_eq(source, "# After\n")
    NoPair | Broken => abort("expected healthy Preview parser")
  }
}

///|
test "PreviewEngine handles full-range Changes and rejects wrong old_length" {
  let engine = PreviewEngine::PreviewEngine()
  let before = "Before\n"
  guard engine.prepare(before) is Ok(initial) else {
    abort("initial preparation failed")
  }
  assert_true(engine.accept(initial))
  let full_splice = replace_edit(
    before,
    start=0,
    delete_len=before.length(),
    inserted="# After\n",
  )
  assert_eq(engine.apply(full_splice, "# After\n"), Ok(()))
  guard engine.refresh("# After\n") is Ok(after) else {
    abort("full-range Changes refresh failed")
  }
  assert_true(engine.accept(after))
  let html = @rabbita_testing.server_side_render(() => after.html)
  assert_true(html.contains("After"))
  assert_false(html.contains("Before"))

  let wrong_length = @text_area.Changes(
    @text_change.ChangeSet::replace(old_length=1, start=0, end=1, text="X"),
  )
  assert_eq(engine.apply(wrong_length, "X"), Err(OutOfSync))
  guard engine.state is Broken else {
    abort("wrong old_length should mark parser Broken")
  }
}

///|
test "PreviewEngine discards a stale preparation parser before retry" {
  let engine = PreviewEngine::PreviewEngine()
  ignore(engine.prepare("stale\n"))
  engine.discard()
  guard engine.state is Broken else { abort("stale parser stayed active") }
  guard engine.refresh("latest\n") is Ok(_) else {
    abort("discarded parser was not replaced")
  }
  match engine.state {
    Healthy(source~, ..) => assert_eq(source, "latest\n")
    NoPair | Broken => abort("expected replacement Preview parser")
  }
}

///|
test "PreviewEngine replaces only an unusable parser on allowed refresh" {
  let engine = PreviewEngine::PreviewEngine()
  guard engine.prepare("Before\n") is Ok(initial_output) else {
    abort("replacement test preparation failed")
  }
  assert_true(engine.accept(initial_output))
  let replacement_key_floor = engine.next_lazy_key
  let inconsistent = replace_edit(
    "Before\n",
    start=0,
    delete_len=1,
    inserted="X",
  )
  guard engine.apply(inconsistent, "not-the-change") is Err(_) else {
    abort("inconsistent transition should fail")
  }
  guard engine.state is Broken else { abort("failed parser stayed active") }

  guard engine.refresh("latest\n") is Ok(result) else {
    abort("broken parser replacement failed")
  }
  assert_true(engine.accept(result))
  assert_true(!result.empty)
  match engine.state {
    Healthy(source~, ..) => assert_eq(source, "latest\n")
    NoPair | Broken => abort("expected replacement Preview parser")
  }
  guard engine.accepted_render is Some(accepted) else {
    abort("replacement Preview did not accept renderer state")
  }
  for key in accepted.lazy_keys {
    assert_true(key >= replacement_key_floor)
  }
  assert_true(engine.next_lazy_key > replacement_key_floor)
}

///|
test "PreviewEngine reports current block ranges after an edit shifts blocks" {
  let source = "Alpha.\n\n- one\n- two\n\nGamma.\n"
  let engine = PreviewEngine::PreviewEngine()
  guard engine.prepare(source) is Ok(initial) else {
    abort("initial preparation failed")
  }
  assert_true(engine.accept(initial))
  let updated = "Alpha beta.\n\n- one\n- two\n\nGamma.\n"
  let change = replace_edit(source, start=5, delete_len=0, inserted=" beta")
  assert_eq(engine.apply(change, updated), Ok(()))
  guard engine.refresh(updated) is Ok(refreshed) else {
    abort("refresh failed")
  }
  assert_eq(encode_source_ranges(initial.block_ranges), "0:7 8:20 21:28")
  // The list and paragraph after the edit are reused, yet their ranges move.
  assert_eq(encode_source_ranges(refreshed.block_ranges), "0:12 13:25 26:33")
}
