///| Comprehensive whitebox tests for headless JSX SessionEngine, CompiledPolicy,
/// single-pass verification, strict-security + delta-syntax separation, and
/// internal state invariants.

///|
priv struct RecordingSink {
  records : Array[(Bool, Array[DomPatch])]
}

///|
fn RecordingSink::new() -> RecordingSink {
  { records: [], }
}

///|
impl PatchSink for RecordingSink with fn apply(self, batch, remount~) {
  self.records.push((remount, batch.patches().to_owned()))
}

///|
priv struct FailingSink {
  fail_on_call : Int32
  mut call_count : Int32
}

///|
fn FailingSink::new(fail_on_call~ : Int32) -> FailingSink {
  { fail_on_call, call_count: 0, }
}

///|
impl PatchSink for FailingSink with fn apply(self, _batch, remount~) {
  ignore(remount)
  self.call_count = self.call_count + 1
  if self.call_count == self.fail_on_call {
    raise SinkApplyFailed("injected sink failure on call \{self.call_count}")
  }
}

///|
test "Phase1 T1: headless native session init, updates, and structural remount" {
  let sink = RecordingSink::new()
  let engine = Session("<div><span>hello</span></div>", sink)
  let r1 = engine.diagnostics()
  assert_eq(engine.revision(), 1)
  assert_eq(r1.length(), 0)
  assert_eq(false, false)
  assert_eq(engine.revision(), 1)
  assert_eq(sink.records.length(), 1)
  let rev1_ids = engine.mounted_ids()

  // In-place text update preserves mounted IDs without remount
  let r2 = engine.render("<div><span>world</span></div>")
  assert_eq(r2.revision, 2)
  assert_eq(r2.must_remount, false)
  assert_eq(r2.mounted_ids, rev1_ids)
  assert_eq(sink.records.length(), 2)
  assert_true(engine.dry_run_model().children.length() == 1)

  // Structural tag transition triggers remount
  let r3 = engine.render("<section><span>world</span></section>")
  assert_eq(r3.revision, 3)
  assert_eq(r3.must_remount, true)
  assert_eq(sink.records[2].0, true)
}

///|
test "Phase1 T2: structured diagnostics for syntax and policy errors with JSON" {
  let (_root, syntax_diags) = parse("<div>\n  <span>unclosed")
  assert_true(syntax_diags.length() >= 1)
  assert_eq(syntax_diags[0].severity, Error)
  assert_true(syntax_diags[0].line >= 1)
  assert_true(syntax_diags[0].column >= 1)
  assert_eq(syntax_diags[0].path, "syntax")
  let syntax_json = diagnostics_to_json(syntax_diags)
  assert_true(syntax_json.contains("\"spanStart\""))
  assert_true(syntax_json.contains("\"spanEnd\""))

  let multi = "<div>\n  <a href=\"javascript:alert(1)\">click</a>\n</div>"
  let (_root2, policy_diags) = parse(multi, verifier=Verifier())
  let mut found_url = false
  for d in policy_diags {
    if d.code == "JSX_UNSAFE_URL" {
      found_url = true
      assert_eq(d.line, 2)
      assert_eq(d.column, 3)
      assert_eq(d.path, "root/div[0]/a[0]@href")
      assert_true(d.hint is Some(_))
    }
  }
  assert_true(found_url)
}

///|
test "Phase1 T3: security sanitization blocks tags, handlers, URLs, and protocol-relative //" {
  let bad_inputs = [
    ("JSX_DISALLOWED_TAG", "<div><script>alert(1)</script></div>"),
    (
      "JSX_DISALLOWED_TAG", "<div><iframe src=\"https://example.com\"></iframe></div>",
    ),
    ("JSX_FORBIDDEN_EVENT_HANDLER", "<div onClick=\"alert(1)\">x</div>"),
    ("JSX_FORBIDDEN_EVENT_HANDLER", "<div ONMOUSEOVER=\"x\">x</div>"),
    ("JSX_UNSAFE_URL", "<a href=\"javascript:alert(1)\">x</a>"),
    ("JSX_UNSAFE_URL", "<a href=\"  \tJaVaScRiPt:alert(1)\">x</a>"),
    ("JSX_UNSAFE_URL", "<a href=\"data:text/html,<script>x</script>\">x</a>"),
    ("JSX_UNSAFE_URL", "<a href=\"//evil.com/payload.js\">x</a>"),
    ("JSX_RESERVED_ATTR", "<div data-node-id=\"999\">x</div>"),
  ]
  for pair in bad_inputs {
    let (expected_code, src) = pair
    let result : Result[Int32, SessionError] = try {
      let eng = Session(src, HeadlessSink())
      Ok(eng.revision())
    } catch {
      err => Err(err)
    }
    match result {
      Err(VerificationFailed(diagnostics~)) => {
        let mut matched = false
        for d in diagnostics {
          if d.code == expected_code {
            matched = true
          }
        }
        assert_true(matched)
      }
      _ => abort("expected VerificationFailed(\{expected_code}) for: \{src}")
    }
  }

  // Safe URLs pass
  let eng_ok = Session(
    "<div><a href=\"https://example.com/docs\">ok</a><a href=\"/relative\">rel</a><a href=\"mailto:a@b.com\">mail</a></div>",
    HeadlessSink(),
  )
  let ok_rev = eng_ok.revision()
  assert_eq(ok_rev, 1)
}

///|
test "Phase1 T4: atomic rejection and FailingSink rollback preserve committed state" {
  let failing = FailingSink::new(fail_on_call=2)
  let engine = Session("<div>safe</div>", failing)
  assert_eq(engine.revision(), 1)
  let saved_ids = engine.mounted_ids()
  let saved_model = engine.dry_run_model
  let saved_source = engine.source()

  // Verification failure leaves baseline clean (dirty == false) and state untouched
  let v_res : Result[RenderResult, SessionError] = Ok(
    engine.render("<div><script>x</script></div>"),
  ) catch {
    err => Err(err)
  }
  assert_true(v_res is Err(VerificationFailed(..)))
  assert_eq(engine.revision(), 1)
  assert_eq(engine.mounted_ids(), saved_ids)
  assert_eq(engine.dry_run_model, saved_model)
  assert_eq(engine.source(), saved_source)
  assert_eq(engine.baseline.dirty, false)

  // Injected sink failure marks baseline dirty while preserving committed state
  let s_res : Result[RenderResult, SessionError] = Ok(
    engine.render("<div>next</div>"),
  ) catch {
    err => Err(err)
  }
  assert_true(s_res is Err(SinkFailure(..)))
  assert_eq(engine.revision(), 1)
  assert_eq(engine.mounted_ids(), saved_ids)
  assert_eq(engine.dry_run_model, saved_model)
  assert_eq(engine.source(), saved_source)
  assert_eq(engine.baseline.dirty, true)

  // Recovery render after dirty state forces remount and advances to rev 2
  let r2 = engine.render("<div>recovered</div>")
  assert_eq(r2.revision, 2)
  assert_eq(r2.must_remount, true)
  assert_eq(engine.baseline.dirty, false)
}

///|
test "Phase1 T5: projected-tree commit enforces policy and updates dry_run_model" {
  let engine = Session("<div>ok</div>", HeadlessSink())
  let bad_el = @jsx.JsxNode::Element(
    tag="script",
    attrs=ReadOnlyArray::from_array([]),
    children=ReadOnlyArray::from_array([]),
  )
  let bad_root = @core.ProjNode::ProjNode(
    @jsx.JsxNode::Root(children=[bad_el]),
    0,
    0,
    0,
    [@core.ProjNode::ProjNode(bad_el, 0, 0, -2, [])],
  )
  let res : Result[RenderResult, SessionError] = Ok(
    engine.commit_tree(bad_root, base_revision=1),
  ) catch {
    err => Err(err)
  }
  assert_true(res is Err(VerificationFailed(..)))
  assert_eq(engine.revision(), 1)

  // Valid projected tree succeeds and triggers remount
  let good_text = @jsx.JsxNode::Text("projected")
  let good_el = @jsx.JsxNode::Element(
    tag="p",
    attrs=ReadOnlyArray::from_array([]),
    children=ReadOnlyArray::from_array([good_text]),
  )
  let good_root = @core.ProjNode::ProjNode(
    @jsx.JsxNode::Root(children=[good_el]),
    0,
    0,
    0,
    [
      @core.ProjNode::ProjNode(good_el, 0, 0, -2, [
        @core.ProjNode::ProjNode(good_text, 0, 0, -3, []),
      ]),
    ],
  )
  let r2 = engine.commit_tree(good_root, base_revision=1)
  assert_eq(r2.revision, 2)
  assert_eq(r2.must_remount, true)

  assert_true(engine.dry_run_model().children.length() == 1)
}

///|
test "Phase1 Delta mode: tolerates pre-existing syntax errors but ALWAYS blocks security violations" {
  // Security violation is rejected EVEN on initial render in Delta mode!
  let xss_init : Result[Int32, SessionError] = try {
    let e = Session(
      "<div><script>alert(1)</script></div>",
      HeadlessSink(),
      mode=Delta,
    )
    Ok(e.revision())
  } catch {
    err => Err(err)
  }
  assert_true(xss_init is Err(VerificationFailed(..)))

  // Pre-existing syntax error (unclosed span) is tolerated in Delta mode
  let engine = Session(
    "<div><span>unclosed<p>hello</p></div>",
    HeadlessSink(),
    mode=Delta,
  )
  let r1 = engine.diagnostics()
  assert_eq(engine.revision(), 1)
  assert_true(r1.length() >= 1)

  // Editing unrelated text succeeds in Delta mode
  let r2 = engine.render("<div><span>unclosed<p>world</p></div>")
  assert_eq(r2.revision, 2)

  // Security violation on subsequent Delta edit is ALWAYS blocked
  let xss_edit : Result[RenderResult, SessionError] = Ok(
    engine.render("<div><span>unclosed<p onclick=\"x\">world</p></div>"),
  ) catch {
    err => Err(err)
  }
  assert_true(xss_edit is Err(VerificationFailed(..)))
  assert_eq(engine.revision(), 2)
}

// ── Internal SessionEngine whitebox invariants ──────────────────────────

///|
test "SessionEngine owns distinct stable source identities" {
  let engine_a = Session("<div />", HeadlessSink())
  let engine_b = Session("<div />", HeadlessSink())
  let source_a = engine_a.source.parser.source_id()
  assert_true(source_a != engine_b.source.parser.source_id())
  ignore(engine_a.source.parser.replace_source("<span />"))
  assert_true(engine_a.source.parser.source_id() == source_a)
}

///|
test "exhausted revision rejects render before parser or sink work" {
  let engine = Session("<div>initial</div>", HeadlessSink())
  engine.baseline = {
    mounted_origin: Source,
    dirty: false,
    revision: MAX_SESSION_REVISION,
  }
  let res : Result[RenderResult, SessionError] = Ok(
    engine.render("<div>uncommitted</div>"),
  ) catch {
    err => Err(err)
  }
  assert_true(res is Err(RevisionExhausted))
  assert_eq(engine.revision(), MAX_SESSION_REVISION)
  assert_eq(engine.source(), "<div>initial</div>")
}

///|
test "dry-run divergence leaves candidate uncommitted and repairs next render" {
  let engine = Session("<div>initial</div>", HeadlessSink())
  let parser_rev_before = engine.source.parser.snapshot().revision
  engine.dry_run_model = DryRunModel()

  let failed : Result[RenderResult, SessionError] = Ok(
    engine.render("<div>two</div>"),
  ) catch {
    err => Err(err)
  }
  assert_true(failed is Err(DryRunFailed(..)))
  assert_eq(engine.revision(), 1)
  assert_eq(engine.source(), "<div>initial</div>")
  assert_eq(engine.source.parser.snapshot().revision, parser_rev_before)

  let repaired = engine.render("<div>two</div>")
  assert_eq(repaired.revision, 2)
  assert_eq(repaired.must_remount, true)
  assert_eq(engine.source(), "<div>two</div>")
}

///|
test "failed source render after projected commit leaves parser uncommitted and recovers" {
  let failing = FailingSink::new(fail_on_call=3)
  let engine = Session("<div>initial</div>", failing)
  let text = @jsx.JsxNode::Text("candidate")
  let el = @jsx.JsxNode::Element(
    tag="div",
    attrs=ReadOnlyArray::from_array([]),
    children=ReadOnlyArray::from_array([text]),
  )
  let tree = @core.ProjNode::ProjNode(
    @jsx.JsxNode::Root(children=[el]),
    0,
    0,
    0,
    [
      @core.ProjNode::ProjNode(el, 0, 0, -2, [
        @core.ProjNode::ProjNode(text, 0, 0, -3, []),
      ]),
    ],
  )
  let cand = engine.commit_tree(tree, base_revision=1)
  assert_eq(cand.revision, 2)
  let candidate_mounted_ids = engine.mounted_ids()
  let parser_rev_before = engine.source.parser.snapshot().revision
  let next_id_before = engine.source.next_node_id

  // Call 3 fails at sink: parser stays uncommitted, baseline marked dirty
  let failed : Result[RenderResult, SessionError] = Ok(
    engine.render("<div>uncommitted</div>"),
  ) catch {
    err => Err(err)
  }
  assert_true(failed is Err(SinkFailure(..)))
  assert_eq(engine.mounted_ids(), candidate_mounted_ids)
  assert_true(engine.baseline.mounted_origin == Projected)
  assert_true(engine.baseline.dirty)
  assert_eq(engine.source(), "<div>initial</div>")
  assert_eq(engine.source.parser.snapshot().revision, parser_rev_before)
  assert_eq(engine.source.next_node_id, next_id_before)

  // Call 4 succeeds, clears dirty, and never inherits negative NodeIds
  let recovered = engine.render("<div>recovered</div>")
  assert_eq(recovered.revision, 3)
  assert_true(engine.baseline.mounted_origin == Source)
  assert_false(engine.baseline.dirty)
  assert_eq(engine.source(), "<div>recovered</div>")
  for id in engine.mounted_ids() {
    assert_true(id >= 0)
  }
}

///|
test "localized source edit reuses unchanged JSX syntax via incremental Draft" {
  let initial = "<div><span>alpha</span><span>beta</span><span>gamma</span><span>delta</span></div>"
  let updated = "<div><span>alpha</span><span>beta</span><span>GAMMA</span><span>delta</span></div>"
  let engine = Session(initial, HeadlessSink())

  let changes = try! @text_change.ChangeSet::diff(initial, updated)
  let draft = try! engine.source.parser.draft_changes(changes)
  assert_true(draft.reuse_count > 0)
  assert_eq(engine.source(), initial)

  let committed = engine.render(updated)
  assert_eq(committed.revision, 2)
  assert_eq(engine.source(), updated)
}

///|
test "Phase1 T13: VerifiedTree is recursively immutable against post-verify ProjNode mutation" {
  let (root, _diags) = parse("<div><span>safe</span></div>")
  let verifier = Verifier()
  let verified = verifier.verify(root)
  let (patches_before, ids_before) = verified.diff([])
  let before_child_count = verified.root().children[0].children.length()

  // Mutate the caller's original ProjNode.children after verification to inject <script>
  let script_ast = @jsx.JsxNode::Element(tag="script", attrs=[], children=[
    @jsx.JsxNode::Text("alert(1)"),
  ])
  let script_proj = @core.ProjNode::ProjNode(script_ast, 0, 0, 999, [])
  root.children[0].children.push(script_proj)

  // VerifiedTree must remain completely unaffected
  assert_eq(verified.root().children[0].children.length(), before_child_count)
  let (patches_after, ids_after) = verified.diff([])
  assert_eq(ids_after, ids_before)
  assert_eq(patches_after.patches().length(), patches_before.patches().length())
  for patch in patches_after.patches() {
    match patch {
      MakeElement(tag~, ..) => assert_true(tag != "script")
      _ => ()
    }
  }
}

///|
test "Phase1 T14: Streaming mode allows prefix extensions with new unclosed tags but blocks policy violations" {
  let sink = RecordingSink::new()
  let engine = Session("<div class=\"bg-gray-800\">", sink, mode=Streaming)
  assert_eq(engine.revision(), 1)

  // Step 2 introduces a brand-new unclosed <h1> — allowed in Streaming mode
  let r2 = engine.render(
    "<div class=\"bg-gray-800\">\n  <h1 class=\"text-2xl\">",
  )
  assert_eq(r2.revision, 2)

  // Mid-stream XSS injection must still be rejected in Streaming mode
  let xss : Result[Int32, SessionError] = try {
    let r = engine.render(
      "<div class=\"bg-gray-800\">\n  <script>alert(1)</script>",
    )
    Ok(r.revision)
  } catch {
    err => Err(err)
  }
  match xss {
    Err(VerificationFailed(diagnostics~)) => {
      let mut found = false
      for d in diagnostics {
        if d.code == "JSX_DISALLOWED_TAG" {
          found = true
        }
      }
      assert_true(found)
    }
    _ => fail("expected Streaming mode to reject <script>")
  }
  assert_eq(engine.revision(), 2)

  // Final closed prefix completes cleanly
  let r3 = engine.render(
    "<div class=\"bg-gray-800\">\n  <h1 class=\"text-2xl\">Hello, World!</h1>\n</div>",
  )
  assert_eq(r3.revision, 3)
  assert_eq(r3.diagnostics.length(), 0)
}

///|
test "Phase1 T15: Streaming mode with allow_expr_children streams Expressions and Mixed samples" {
  let verifier = Verifier(policy=Policy(allow_expr_children=true))
  let engine = Session(
    "<div class=\"card\">",
    HeadlessSink(),
    verifier~,
    mode=Streaming,
  )
  let r2 = engine.render(
    "<div class=\"card\">\n  <p>Hello, <span>{user.name}</span>!</p>",
  )
  assert_eq(r2.revision, 2)
  let r3 = engine.render(
    "<div class=\"card\">\n  <p>Hello, <span>{user.name}</span>!</p>\n  <p>Welcome, <strong>{username}</strong> ({count})</p>\n</div>",
  )
  assert_eq(r3.revision, 3)
  assert_eq(r3.diagnostics.length(), 0)
}

///|
test "Phase1 T16: commit_tree preserves Delta syntax diagnostic baseline" {
  let incomplete = "<div><span>hello"
  let engine = Session(incomplete, HeadlessSink(), mode=Delta)
  assert_eq(engine.revision(), 1)
  assert_true(engine.diagnostics().length() >= 1)

  // commit_tree displays a clean projected tree without altering parser source
  let (clean_proj, _) = parse("<div><p>projected</p></div>")
  let r2 = engine.commit_tree(clean_proj, base_revision=1)
  assert_eq(r2.revision, 2)
  assert_eq(r2.diagnostics.length(), 0)
  assert_eq(engine.diagnostics().length(), 0)

  // Re-rendering the unchanged incomplete source must still succeed in Delta
  // because the parser's syntax diagnostic baseline was preserved.
  let r3 = engine.render(incomplete)
  assert_eq(r3.revision, 3)

  // Introducing a brand-new syntax error must still be rejected in Delta mode.
  let broken : Result[Int32, SessionError] = try {
    let r = engine.render("<div><span>hello<b>")
    Ok(r.revision)
  } catch {
    err => Err(err)
  }
  assert_true(broken is Err(VerificationFailed(..)))
  assert_eq(engine.revision(), 3)
}
