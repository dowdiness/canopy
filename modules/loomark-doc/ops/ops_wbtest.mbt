///|
test "empty and headingless documents expose only doc scope" {
  let empty = Snapshot::parse("")
  inspect(empty.scopes().length(), content="1")
  let doc = empty.scopes()[0]
  assert_eq(doc.id, ScopeId("doc"))
  assert_eq(doc.kind, Document)
  assert_eq(doc.lines, { start: 1, end: 1 })
  assert_eq(empty.read_scope(ScopeId("doc")), Ok(""))

  let plain = Snapshot::parse("Hello world\n\nSecond paragraph\n")
  inspect(plain.scopes().length(), content="1")
  assert_eq(plain.scopes()[0].lines, { start: 1, end: 3 })
}

///|
test "preamble and nested sections have accurate lines and distinct duplicate ids" {
  let md = "Intro line\n\n# Alpha\n\nBody A\n\n## Sub\n\nSub body\n\n# Alpha\n\nBody A\n"
  let snap = Snapshot::parse(md)
  let scopes = snap.scopes()
  assert_eq(scopes.length(), 5)
  assert_eq(scopes[0].kind, Document)
  assert_eq(scopes[0].lines, { start: 1, end: 13 })

  assert_eq(scopes[1].kind, Preamble)
  assert_eq(scopes[1].lines, { start: 1, end: 1 })
  assert_eq(snap.read_scope(scopes[1].id), Ok("Intro line"))

  assert_eq(scopes[2].kind, Section(depth=1))
  assert_eq(scopes[2].title, Some("Alpha"))
  assert_eq(scopes[2].lines, { start: 3, end: 9 })

  assert_eq(scopes[3].kind, Section(depth=2))
  assert_eq(scopes[3].title, Some("Sub"))
  assert_eq(scopes[3].lines, { start: 7, end: 9 })

  assert_eq(scopes[4].kind, Section(depth=1))
  assert_eq(scopes[4].title, Some("Alpha"))
  assert_eq(scopes[4].lines, { start: 11, end: 13 })

  assert_true(scopes[2].id != scopes[4].id)
}

///|
test "duplicate identical sections still produce distinct ScopeIds" {
  let md = "# Same\n\nText\n\n# Same\n\nText\n"
  let snap = Snapshot::parse(md)
  let scopes = snap.scopes()
  assert_eq(scopes.length(), 3)
  assert_true(scopes[1].id != scopes[2].id)
}

///|
test "decode_utf8 rejects invalid UTF-8 and NUL bytes and preserves CRLF" {
  let bad_utf8 : Bytes = [b'\xFF', b'\xFE']
  assert_true(decode_utf8(bad_utf8) is Err(InvalidEncoding(..)))

  let with_nul : Bytes = [b'a', b'\x00', b'b']
  assert_true(decode_utf8(with_nul) is Err(InvalidEncoding(..)))

  let crlf_bytes = @utf8.encode("# Title\r\n\r\nBody\r\n"[:])
  let snap = match Snapshot::from_bytes(crlf_bytes) {
    Ok(s) => s
    Err(err) => fail("unexpected refusal: " + @debug.to_string(err))
  }
  assert_eq(snap.source(), "# Title\r\n\r\nBody\r\n")
  let section_id = snap.scopes()[1].id
  let outcome = match
    snap.apply_edit({
      expected_hash: snap.source_hash(),
      op: ReplaceExact(scope=section_id, old="Body", new="Updated"),
      intent: None,
    }) {
    Ok(o) => o
    Err(err) => fail("unexpected refusal: " + @debug.to_string(err))
  }
  assert_eq(outcome.source, "# Title\r\n\r\nUpdated\r\n")
}

///|
test "stale source, unknown scope, no match, and overlapping multiple matches" {
  let md = "# Sec\n\naaa\n\naaa\n"
  let snap = Snapshot::parse(md)
  let sec = snap.scopes()[1].id

  let stale = snap.apply_edit({
    expected_hash: "wrong-hash",
    op: Replace(scope=sec, content="# Sec\n\nbbb"),
    intent: None,
  })
  assert_eq(
    stale,
    Err(
      StaleSource(expected_hash="wrong-hash", actual_hash=snap.source_hash()),
    ),
  )

  let unknown = snap.apply_edit({
    expected_hash: snap.source_hash(),
    op: Replace(scope=ScopeId("deadbeef0000"), content="x"),
    intent: None,
  })
  assert_eq(unknown, Err(UnknownScope(scope=ScopeId("deadbeef0000"))))

  let no_match = snap.apply_edit({
    expected_hash: snap.source_hash(),
    op: ReplaceExact(scope=sec, old="zzz", new="yyy"),
    intent: None,
  })
  assert_eq(no_match, Err(NoMatch(scope=sec)))

  let overlap = snap.apply_edit({
    expected_hash: snap.source_hash(),
    op: ReplaceExact(scope=sec, old="aa", new="bb"),
    intent: None,
  })
  assert_eq(
    overlap,
    Err(MultipleMatches(scope=sec, lines=ReadOnlyArray::from_array([3, 3, 5, 5]))),
  )
}

///|
test "section edit refuses heading removal, depth change, and sibling heading injection" {
  let md = "# One\n\nAlpha\n\n## Two\n\nBeta\n\n# Three\n\nGamma\n"
  let snap = Snapshot::parse(md)
  let two = snap.scopes()[2].id

  let removed_heading = snap.apply_edit({
    expected_hash: snap.source_hash(),
    op: Replace(scope=two, content="Just a paragraph"),
    intent: None,
  })
  assert_true(removed_heading is Err(OuterStructureChanged(..)))

  let wrong_depth = snap.apply_edit({
    expected_hash: snap.source_hash(),
    op: Replace(scope=two, content="### Two\n\nBeta"),
    intent: None,
  })
  assert_true(wrong_depth is Err(OuterStructureChanged(..)))

  let injected_sibling = snap.apply_edit({
    expected_hash: snap.source_hash(),
    op: Replace(scope=two, content="## Two\n\nBeta\n\n## Injected\n\nOops"),
    intent: None,
  })
  assert_true(injected_sibling is Err(OuterStructureChanged(..)))

  let injected_child_ok = snap.apply_edit({
    expected_hash: snap.source_hash(),
    op: Replace(scope=two, content="## Two\n\nBeta\n\n### Child\n\nAllowed"),
    intent: None,
  })
  assert_true(injected_child_ok is Ok(_))
}

///|
test "preamble edit refuses introducing a heading" {
  let md = "Preamble text\n\n# First\n\nBody\n"
  let snap = Snapshot::parse(md)
  let preamble = snap.scopes()[1].id
  let res = snap.apply_edit({
    expected_hash: snap.source_hash(),
    op: Replace(scope=preamble, content="# Hijack\n\nPreamble text"),
    intent: None,
  })
  assert_true(res is Err(OuterStructureChanged(..)))
}

///|
test "unclosed code fence is rejected as new diagnostic, while pre-existing untouched fence is allowed" {
  let clean = Snapshot::parse("# A\n\nHello\n\n# B\n\nWorld\n")
  let sec_b = clean.scopes()[2].id
  let broken = clean.apply_edit({
    expected_hash: clean.source_hash(),
    op: Replace(scope=sec_b, content="# B\n\n```moonbit\nlet x = 1"),
    intent: None,
  })
  match broken {
    Err(NewDiagnostics(diagnostics~)) => {
      assert_eq(diagnostics.length(), 1)
      assert_eq(diagnostics[0].code, "unclosed_code_fence")
    }
    other => fail("expected NewDiagnostics, got: " + @debug.to_string(other))
  }

  let pre_broken = Snapshot::parse(
    "# A\n\nHello\n\n# B\n\n```moonbit\nlet x = 1\n",
  )
  assert_eq(pre_broken.diagnostics().length(), 1)
  let sec_a = pre_broken.scopes()[1].id
  let edit_a = pre_broken.apply_edit({
    expected_hash: pre_broken.source_hash(),
    op: ReplaceExact(scope=sec_a, old="Hello", new="Hello updated"),
    intent: None,
  })
  match edit_a {
    Ok(outcome) => {
      assert_eq(outcome.diagnostics.length(), 1)
      assert_eq(
        outcome.source,
        "# A\n\nHello updated\n\n# B\n\n```moonbit\nlet x = 1\n",
      )
    }
    Err(err) => fail("expected Ok for untouched pre-existing fence, got: " + @debug.to_string(err))
  }
}

///|
test "parse_edit_request_json validates flat spec and rejects invalid combinations" {
  let ok_replace = parse_edit_request_json(
    "{\"expected_hash\":\"abc\",\"scope\":\"doc\",\"content\":\"hi\"}",
  )
  assert_eq(
    ok_replace,
    Ok({
      expected_hash: "abc",
      op: Replace(scope=ScopeId("doc"), content="hi"),
      intent: None,
    }),
  )

  let ok_exact = parse_edit_request_json(
    "{\"expected_hash\":\"abc\",\"scope\":\"s1\",\"old\":\"a\",\"new\":\"b\"}",
    intent_override=Some("fix typo"),
  )
  assert_eq(
    ok_exact,
    Ok({
      expected_hash: "abc",
      op: ReplaceExact(scope=ScopeId("s1"), old="a", new="b"),
      intent: Some("fix typo"),
    }),
  )

  assert_true(
    parse_edit_request_json(
      "{\"expected_hash\":\"abc\",\"scope\":\"s1\",\"old\":\"\",\"new\":\"b\"}",
    )
    is Err(_),
  )
  assert_true(
    parse_edit_request_json(
      "{\"expected_hash\":\"abc\",\"scope\":\"s1\",\"content\":\"x\",\"old\":\"a\",\"new\":\"b\"}",
    )
    is Err(_),
  )
}

///|
#derive(Debug)
priv struct DocFixture {
  preamble : String?
  sections : Array[(Int32, String, String)]
  target_index : Int32
  replacement_body : String
}

///|
impl @shrink.Shrink for DocFixture

///|
fn DocFixture::render(self : DocFixture) -> String {
  let parts : Array[String] = []
  match self.preamble {
    Some(p) => parts.push(p)
    None => ()
  }
  for sec in self.sections {
    let (depth, title, body) = sec
    let hashes = String::make(depth, '#')
    parts.push("\{hashes} \{title}\n\n\{body}")
  }
  parts.join("\n\n") + "\n"
}

///|
impl @quickcheck.Arbitrary for DocFixture with arbitrary(size, rs) {
  let words = [
    "alpha", "beta", "gamma", "delta", "日本語", "テスト", "🚀rocket", "café",
    "line1\nline2",
  ]
  let pick_word = () => words[rs.next_positive_int() % words.length()]
  let has_preamble = rs.next_positive_int() % 2 == 0
  let preamble = if has_preamble {
    Some("Intro " + pick_word())
  } else {
    None
  }
  let count = 1 + rs.next_positive_int() % (if size > 4 { 4 } else { 2 })
  let sections : Array[(Int32, String, String)] = []
  for i in 0..<count {
    let depth = 1 + rs.next_positive_int() % 3
    let title = "Sec\{i} " + pick_word()
    let body = "Body\{i} " + pick_word()
    sections.push((depth, title, body))
  }
  let target_index = rs.next_positive_int() % count
  let replacement_body = "Edited " + pick_word()
  { preamble, sections, target_index, replacement_body }
}

///|
test "QuickCheck invariant 1: no-op round-trip preserves bytes and source_hash" {
  @qc.quick_check_fn(fn(fixture : DocFixture) -> Bool {
    let md = fixture.render()
    let snap = Snapshot::parse(md)
    for scope in snap.scopes() {
      let current = match snap.read_scope(scope.id) {
        Ok(s) => s
        Err(_) => return false
      }
      match
        snap.apply_edit({
          expected_hash: snap.source_hash(),
          op: Replace(scope=scope.id, content=current),
          intent: None,
        }) {
        Ok(outcome) =>
          if outcome.source != md || outcome.source_hash != snap.source_hash() {
            return false
          }
        Err(_) => return false
      }
    }
    true
  })
}

///|
test "QuickCheck invariant 2: body edit preserves outer scopes byte-for-byte" {
  @qc.quick_check_fn(fn(fixture : DocFixture) -> Bool {
    let md = fixture.render()
    let snap = Snapshot::parse(md)
    let section_scopes : Array[Scope] = []
    for scope in snap.scopes() {
      if scope.kind is Section(..) {
        section_scopes.push(scope)
      }
    }
    let idx = fixture.target_index % section_scopes.length()
    let target = section_scopes[idx]
    let depth = match target.kind {
      Section(depth~) => depth
      _ => return false
    }
    let title = target.title.unwrap_or("Title")
    let hashes = String::make(depth, '#')
    let new_content = "\{hashes} \{title}\n\n\{fixture.replacement_body}"
    let outcome = match
      snap.apply_edit({
        expected_hash: snap.source_hash(),
        op: Replace(scope=target.id, content=new_content),
        intent: None,
      }) {
      Ok(o) => o
      Err(_) => return false
    }
    let before_prefix = md[0:target.span_start].to_owned()
    let before_suffix = md[target.span_end:md.length()].to_owned()
    outcome.source.has_prefix(before_prefix[:]) &&
    outcome.source.has_suffix(before_suffix[:])
  })
}

///|
test "QuickCheck invariant 3: unclosed code fence is always refused" {
  @qc.quick_check_fn(fn(fixture : DocFixture) -> Bool {
    let md = fixture.render()
    let snap = Snapshot::parse(md)
    let broken_doc = md + "\n```moonbit\nlet broken = 1"
    match
      snap.apply_edit({
        expected_hash: snap.source_hash(),
        op: Replace(scope=ScopeId("doc"), content=broken_doc),
        intent: None,
      }) {
      Err(NewDiagnostics(diagnostics~)) =>
        diagnostics.iter().any(d => d.code == "unclosed_code_fence")
      _ => false
    }
  })
}

///|
test "QuickCheck invariant 4: heading hierarchy escape is always refused" {
  @qc.quick_check_fn(fn(fixture : DocFixture) -> Bool {
    let md = fixture.render()
    let snap = Snapshot::parse(md)
    let section_scopes : Array[Scope] = []
    for scope in snap.scopes() {
      if scope.kind is Section(..) {
        section_scopes.push(scope)
      }
    }
    let idx = fixture.target_index % section_scopes.length()
    let target = section_scopes[idx]
    let depth = match target.kind {
      Section(depth~) => depth
      _ => return false
    }
    let hashes = String::make(depth, '#')
    let escaped = "\{hashes} Kept\n\nBody\n\n\{hashes} Escaped Sibling\n\nMore"
    match
      snap.apply_edit({
        expected_hash: snap.source_hash(),
        op: Replace(scope=target.id, content=escaped),
        intent: None,
      }) {
      Err(OuterStructureChanged(..)) => true
      _ => false
    }
  })
}

///|
test "QuickCheck invariant 5: UTF-16 surrogate pairs and CJK survive round-trip and exact replace" {
  @qc.quick_check_fn(fn(fixture : DocFixture) -> Bool {
    let md = "# 日本語 🚀 タイトル\n\n" +
      fixture.render() +
      "\n## 末尾 🇯🇵\n\nUNIQUE_TOKEN_🎯\n"
    let bytes = @utf8.encode(md[:])
    let snap = match Snapshot::from_bytes(bytes) {
      Ok(s) => s
      Err(_) => return false
    }
    let outcome = match
      snap.apply_edit({
        expected_hash: snap.source_hash(),
        op: ReplaceExact(
          scope=ScopeId("doc"),
          old="UNIQUE_TOKEN_🎯",
          new="REPLACED_👨‍👩‍👧‍👦_完了",
        ),
        intent: None,
      }) {
      Ok(o) => o
      Err(_) => return false
    }
    outcome.source.contains("REPLACED_👨‍👩‍👧‍👦_完了") &&
    !outcome.source.contains("UNIQUE_TOKEN_🎯")
  })
}
