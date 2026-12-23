///|
fn pat(s : String) -> MatchPattern {
  MatchPattern::parse(s).unwrap()
}

///|
fn hash(s : String) -> SourceHash {
  SourceHash::parse(s).unwrap()
}

///|
test "MatchPattern and SourceHash reject empty strings at parse boundary" {
  assert_eq(MatchPattern::parse(""), None)
  assert_eq(SourceHash::parse(""), None)
  assert_eq(pat("abc").as_str(), "abc")
  assert_eq(hash("deadbeef").as_str(), "deadbeef")
}

///|
test "empty and headingless documents expose only doc scope" {
  let empty = Snapshot::parse("")
  inspect(empty.scopes().length(), content="1")
  let doc = empty.scopes()[0]
  assert_eq(doc.id, ScopeId::doc())
  assert_eq(doc.kind, Document)
  assert_eq(doc.lines, { start: 1, end: 1, })
  assert_eq(empty.read_scope(ScopeId::doc()).content, "")

  let plain = Snapshot::parse("Hello world\n\nSecond paragraph\n")
  inspect(plain.scopes().length(), content="1")
  assert_eq(plain.scopes()[0].lines, { start: 1, end: 3, })
}

///|
test "preamble and nested sections have accurate lines and distinct duplicate ids" {
  let md = "Intro line\n\n# Alpha\n\nBody A\n\n## Sub\n\nSub body\n\n# Alpha\n\nBody A\n"
  let snap = Snapshot::parse(md)
  let scopes = snap.scopes()
  assert_eq(scopes.length(), 5)
  assert_eq(scopes[0].kind, Document)
  assert_eq(scopes[0].lines, { start: 1, end: 13, })

  assert_eq(scopes[1].kind, Preamble)
  assert_eq(scopes[1].lines, { start: 1, end: 1, })
  let preamble_read = snap.read_scope(scopes[1].id)
  assert_eq(preamble_read.scope, scopes[1])
  assert_eq(preamble_read.content, "Intro line")

  assert_eq(scopes[2].kind, Section(depth=1, title="Alpha"))
  assert_eq(scopes[2].lines, { start: 3, end: 9, })

  assert_eq(scopes[3].kind, Section(depth=2, title="Sub"))
  assert_eq(scopes[3].lines, { start: 7, end: 9, })

  assert_eq(scopes[4].kind, Section(depth=1, title="Alpha"))
  assert_eq(scopes[4].lines, { start: 11, end: 13, })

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
  let bad_err = try {
    ignore(decode_utf8(bad_utf8))
    None
  } catch {
    err => Some(err)
  }
  assert_true(bad_err is Some(InvalidEncoding(..)))

  let with_nul : Bytes = [b'a', b'\x00', b'b']
  let nul_err = try {
    ignore(decode_utf8(with_nul))
    None
  } catch {
    err => Some(err)
  }
  assert_true(nul_err is Some(InvalidEncoding(..)))

  let crlf_bytes = @utf8.encode("# Title\r\n\r\nBody\r\n"[:])
  let snap = Snapshot::from_bytes(crlf_bytes)
  assert_eq(snap.source(), "# Title\r\n\r\nBody\r\n")
  let section_id = snap.scopes()[1].id
  let outcome = snap.apply_edit({
    expected_hash: snap.source_hash(),
    op: ReplaceExact(scope=section_id, old=pat("Body"), new="Updated"),
  })
  assert_eq(outcome.source, "# Title\r\n\r\nUpdated\r\n")
}

///|
fn capture_refusal(snap : Snapshot, request : EditRequest) -> EditRefusal? {
  try {
    ignore(snap.apply_edit(request))
    None
  } catch {
    err => Some(err)
  }
}

///|
test "stale source, unknown scope, no match, and overlapping matches" {
  let md = "# Sec\n\naaa\n\naaa\n"
  let snap = Snapshot::parse(md)
  let sec = snap.scopes()[1].id

  assert_eq(
    capture_refusal(snap, {
      expected_hash: hash("wrong-hash"),
      op: Replace(scope=sec, content="# Sec\n\nbbb"),
    }),
    Some(
      StaleSource(
        expected_hash=hash("wrong-hash"),
        actual_hash=snap.source_hash(),
      ),
    ),
  )

  assert_eq(
    capture_refusal(snap, {
      expected_hash: snap.source_hash(),
      op: Replace(scope=ScopeId::parse("deadbeef0000").unwrap(), content="x"),
    }),
    Some(UnknownScope(scope=ScopeId::parse("deadbeef0000").unwrap())),
  )

  assert_eq(
    capture_refusal(snap, {
      expected_hash: snap.source_hash(),
      op: ReplaceExact(scope=sec, old=pat("zzz"), new="yyy"),
    }),
    Some(NoMatch(scope=sec)),
  )

  assert_eq(
    capture_refusal(snap, {
      expected_hash: snap.source_hash(),
      op: ReplaceExact(scope=sec, old=pat("aa"), new="bb"),
    }),
    Some(
      MultipleMatches(scope=sec, lines=ReadOnlyArray::from_array([3, 3, 5, 5])),
    ),
  )
}

///|
test "section edit refuses heading removal, depth change, and sibling heading injection" {
  let md = "# One\n\nAlpha\n\n## Two\n\nBeta\n\n# Three\n\nGamma\n"
  let snap = Snapshot::parse(md)
  let two = snap.scopes()[2].id

  assert_true(
    capture_refusal(snap, {
      expected_hash: snap.source_hash(),
      op: Replace(scope=two, content="Just a paragraph"),
    })
    is Some(OuterStructureChanged(..)),
  )

  assert_true(
    capture_refusal(snap, {
      expected_hash: snap.source_hash(),
      op: Replace(scope=two, content="### Two\n\nBeta"),
    })
    is Some(OuterStructureChanged(..)),
  )

  assert_true(
    capture_refusal(snap, {
      expected_hash: snap.source_hash(),
      op: Replace(scope=two, content="## Two\n\nBeta\n\n## Injected\n\nOops"),
    })
    is Some(OuterStructureChanged(..)),
  )

  let ok = snap.apply_edit({
    expected_hash: snap.source_hash(),
    op: Replace(scope=two, content="## Two\n\nBeta\n\n### Child\n\nAllowed"),
  })
  assert_true(ok.source.contains("### Child"))
}

///|
test "preamble edit refuses introducing a heading" {
  let md = "Preamble text\n\n# First\n\nBody\n"
  let snap = Snapshot::parse(md)
  let preamble = snap.scopes()[1].id
  assert_true(
    capture_refusal(snap, {
      expected_hash: snap.source_hash(),
      op: Replace(scope=preamble, content="# Hijack\n\nPreamble text"),
    })
    is Some(OuterStructureChanged(..)),
  )
}

///|
test "unclosed code fence is rejected as new diagnostic, while pre-existing untouched fence is allowed" {
  let clean = Snapshot::parse("# A\n\nHello\n\n# B\n\nWorld\n")
  let sec_b = clean.scopes()[2].id
  match
    capture_refusal(clean, {
      expected_hash: clean.source_hash(),
      op: Replace(scope=sec_b, content="# B\n\n```moonbit\nlet x = 1"),
    }) {
    Some(NewDiagnostics(diagnostics~)) => {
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
  let outcome = pre_broken.apply_edit({
    expected_hash: pre_broken.source_hash(),
    op: ReplaceExact(scope=sec_a, old=pat("Hello"), new="Hello updated"),
  })
  assert_eq(outcome.diagnostics.length(), 1)
  assert_eq(
    outcome.source,
    "# A\n\nHello updated\n\n# B\n\n```moonbit\nlet x = 1\n",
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
  if self.preamble is Some(p) {
    parts.push(p)
  }
  for sec in self.sections {
    let (depth, title, body) = sec
    let hashes = String::make(depth, '#')
    parts.push("\{hashes} \{title}\n\n\{body}")
  }
  parts.join("\n\n") + "\n"
}

///|
impl @quickcheck.Arbitrary for DocFixture with fn arbitrary(size, rs) {
  let words = [
    "alpha", "beta", "gamma", "delta", "日本語", "テスト", "🚀rocket", "café",
    "line1\nline2",
  ]
  let pick_word = () => words[rs.next_positive_int() % words.length()]
  let preamble = if rs.next_positive_int() % 2 == 0 {
    Some("Intro " + pick_word())
  } else {
    None
  }
  let count = 1 + rs.next_positive_int() % (if size > 4 { 4 } else { 2 })
  let sections : Array[(Int32, String, String)] = []
  for i in 0..<count {
    let depth = 1 + rs.next_positive_int() % 3
    sections.push((depth, "Sec\{i} " + pick_word(), "Body\{i} " + pick_word()))
  }
  {
    preamble,
    sections,
    target_index: rs.next_positive_int() % count,
    replacement_body: "Edited " + pick_word(),
  }
}

///|
test "QuickCheck invariant 1: no-op round-trip preserves bytes and source_hash" {
  @qc.quick_check_fn(fn(fixture : DocFixture) -> Bool {
    let md = fixture.render()
    let snap = Snapshot::parse(md)
    try {
      for scope in snap.scopes() {
        let current = snap.read_scope(scope.id).content
        let outcome = snap.apply_edit({
          expected_hash: snap.source_hash(),
          op: Replace(scope=scope.id, content=current),
        })
        if outcome.source != md || outcome.source_hash != snap.source_hash() {
          return false
        }
      }
      true
    } catch {
      _ => false
    }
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
    let target = section_scopes[fixture.target_index % section_scopes.length()]
    guard target.kind is Section(depth~, title~) else { return false }
    let hashes = String::make(depth, '#')
    let new_content = "\{hashes} \{title}\n\n\{fixture.replacement_body}"
    let outcome = snap.apply_edit({
      expected_hash: snap.source_hash(),
      op: Replace(scope=target.id, content=new_content),
    }) catch {
      _ => return false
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
    match
      capture_refusal(snap, {
        expected_hash: snap.source_hash(),
        op: Replace(
          scope=ScopeId::doc(),
          content=md + "\n```moonbit\nlet broken = 1",
        ),
      }) {
      Some(NewDiagnostics(diagnostics~)) =>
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
    let target = section_scopes[fixture.target_index % section_scopes.length()]
    guard target.kind is Section(depth~, ..) else { return false }
    let hashes = String::make(depth, '#')
    let escaped = "\{hashes} Kept\n\nBody\n\n\{hashes} Escaped Sibling\n\nMore"
    capture_refusal(snap, {
      expected_hash: snap.source_hash(),
      op: Replace(scope=target.id, content=escaped),
    })
    is Some(OuterStructureChanged(..))
  })
}

///|
test "QuickCheck invariant 5: UTF-16 surrogate pairs and CJK survive round-trip and exact replace" {
  @qc.quick_check_fn(fn(fixture : DocFixture) -> Bool {
    let md = "# 日本語 🚀 タイトル\n\n" +
      fixture.render() +
      "\n## 末尾 🇯🇵\n\nUNIQUE_TOKEN_🎯\n"
    try {
      let snap = Snapshot::from_bytes(@utf8.encode(md[:]))
      let outcome = snap.apply_edit({
        expected_hash: snap.source_hash(),
        op: ReplaceExact(
          scope=ScopeId::doc(),
          old=pat("UNIQUE_TOKEN_🎯"),
          new="REPLACED_👨‍👩‍👧‍👦_完了",
        ),
      })
      outcome.source.contains("REPLACED_👨‍👩‍👧‍👦_完了") &&
      !outcome.source.contains("UNIQUE_TOKEN_🎯")
    } catch {
      _ => false
    }
  })
}
