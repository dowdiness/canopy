///| Whitebox tests for the V1 JSX FFI session contract.

///|
extern "js" fn install_session_test_document() -> Unit =
  #|() => {
  #|  const state = { failAppend: false, nextNodeId: 1 };
  #|  const makeNode = (tag, text = "") => {
  #|    const node = {
  #|      tag,
  #|      textContent: text,
  #|      testId: state.nextNodeId++,
  #|      children: [],
  #|      get childNodes() { return this.children; },
  #|      parent: null,
  #|      attrs: {},
  #|      setAttribute(name, value) { this.attrs[name] = String(value); },
  #|      getAttributeNames() { return Object.keys(this.attrs); },
  #|      removeAttribute(name) { delete this.attrs[name]; },
  #|      appendChild(child) {
  #|        if (state.failAppend) throw new Error("append failed");
  #|        if (child.parent) child.remove();
  #|        child.parent = this;
  #|        this.children.push(child);
  #|        return child;
  #|      },
  #|      insertBefore(child, reference) {
  #|        if (state.failAppend) throw new Error("append failed");
  #|        if (child.parent) child.remove();
  #|        const i = this.children.indexOf(reference);
  #|        child.parent = this;
  #|        if (i < 0) this.children.push(child); else this.children.splice(i, 0, child);
  #|        return child;
  #|      },
  #|      remove() {
  #|        if (!this.parent) return;
  #|        const i = this.parent.children.indexOf(this);
  #|        if (i >= 0) this.parent.children.splice(i, 1);
  #|        this.parent = null;
  #|      },
  #|    };
  #|    return node;
  #|  };
  #|  let testDocument = null;
  #|  const attachDoc = (node) => { node.ownerDocument = testDocument; return node; };
  #|  const roots = {
  #|    "session-root-a": makeNode("root"),
  #|    "session-root-b": makeNode("root"),
  #|  };
  #|  testDocument = {
  #|    getElementById(id) { return roots[id] || null; },
  #|    createElement(tag) { return attachDoc(makeNode(tag)); },
  #|    createTextNode(text) { return attachDoc(makeNode("#text", text)); },
  #|  };
  #|  roots["session-root-a"].ownerDocument = testDocument;
  #|  roots["session-root-b"].ownerDocument = testDocument;
  #|  testDocument.__canopySessionState = state;
  #|  globalThis.document = testDocument;
  #|}

///|
extern "js" fn set_session_test_append_failure(value : Bool) -> Unit =
  #|(value) => { document.__canopySessionState.failAppend = value; }

///|
extern "js" fn session_test_has_own_key(value : @js.Any, key : String) -> Bool =
  #|(value, key) => Object.prototype.hasOwnProperty.call(value, key)

///|
extern "js" fn session_test_root_child_count(root_id : String) -> Int32 =
  #|(rootId) => document.getElementById(rootId).children.length

///|
extern "js" fn session_test_root_child_identity(root_id : String) -> Int32 =
  #|(rootId) => document.getElementById(rootId).children[0]?.testId ?? 0

///|
extern "js" fn session_test_first_nested_tag(root_id : String) -> String =
  #|(rootId) => document.getElementById(rootId).children[0]?.children[0]?.tag ?? ""

///|
extern "js" fn session_test_root_attribute(
  root_id : String,
  name : String,
) -> String =
  #|(rootId, name) => document.getElementById(rootId).children[0]?.attrs[name] ?? ""

///|
extern "js" fn session_test_has_root_attribute(
  root_id : String,
  name : String,
) -> Bool =
  #|(rootId, name) => Object.prototype.hasOwnProperty.call(document.getElementById(rootId).children[0]?.attrs ?? {}, name)

///|
extern "js" fn session_test_nested_texts(root_id : String) -> String =
  #|(rootId) => document.getElementById(rootId).children[0].children.map(child => child.children[0]?.textContent ?? child.textContent).join("|")

///|
fn session_test_container(root_id : String) -> @js.Any {
  @js.global().get("document").call("getElementById", [@js.any(root_id)])
}

///|
fn session_test_create_opts(source : String, container : @js.Any) -> @js.Any {
  let opts = @js.object()
  opts.set("source", @js.any(source))
  opts.set("container", container)
  opts
}

///|
fn session_test_create(
  source : String,
  root_id : String,
) -> (JsxSession, @js.Any) {
  match create_session_raw(source, session_test_container(root_id)) {
    Ok((session, result)) => (session, result.to_js())
    Err((code, message, _)) =>
      abort("unexpected create_session_raw failure: " + code + ": " + message)
  }
}

///|
fn session_test_live(session : JsxSession) -> LiveSession {
  match session.state {
    Open(live) => live
    Closed => abort("expected open session")
  }
}

///|
test "JSX sessions own distinct stable source identities" {
  install_session_test_document()
  let container = session_test_container("session-root-a")
  let session_a = new_live_session("<div />", container)
  let session_b = new_live_session("<div />", container)
  let source_a = session_a.parser.source_id()
  inspect(source_a == session_b.parser.source_id(), content="false")
  session_a.parser.replace_source("<span />")
  inspect(session_a.parser.source_id() == source_a, content="true")
  close_live_session(session_a)
  close_live_session(session_b)
}

///|
test "render result uses the versioned envelope and string mounted ids" {
  let json = JsxSessionResult::ok(7, [3, 21], ["recoverable JSX diagnostic"]).to_js()
  assert_true(json.get("success").cast())
  assert_eq(json.get("revision").cast(), 7)
  let mounted = json.get("mountedIds")
  assert_eq(mounted.at(0).cast(), 3)
  assert_eq(mounted.at(1).cast(), 21)
  assert_eq(
    json.get("diagnostics").at(0).to_str(),
    "recoverable JSX diagnostic",
  )
  assert_false(session_test_has_own_key(json, "error"))
}

///|
test "render result exposes structured errors" {
  let json = JsxSessionResult::err(
    2,
    [5],
    [],
    "SessionClosed",
    "session is closed",
  ).to_js()
  assert_false(json.get("success").cast())
  assert_eq(json.get("revision").cast(), 2)
  assert_eq(json.get("mountedIds").at(0).cast(), 5)
  let error = json.get("error")
  assert_eq(error.get("code").to_str(), "SessionClosed")
  assert_eq(error.get("message").to_str(), "session is closed")
}

///|
test "failed initial DOM render does not publish a usable session" {
  install_session_test_document()
  set_session_test_append_failure(true)
  let json = create_session(
    session_test_create_opts(
      "<div>hello</div>",
      session_test_container("session-root-a"),
    ),
  )
  set_session_test_append_failure(false)
  assert_false(json.get("success").cast())
  assert_false(session_test_has_own_key(json, "session"))
  assert_false(session_test_has_own_key(json, "revision"))
  assert_false(session_test_has_own_key(json, "mountedIds"))
  assert_eq(json.get("error").get("code").to_str(), "DomApplyError")
}

///|
test "parseJsx and createSession validate primitive boundary arguments" {
  let ok = parse_jsx(@js.any("<div>hello</div>"))
  assert_true(ok.get("success").cast())
  assert_false(session_test_has_own_key(ok, "error"))
  assert_true(ok.get("diagnostics").is_array())
  assert_eq(ok.get("root").get("kindTag").to_str(), "Root")

  let bad_parse = parse_jsx(@js.any(42))
  assert_false(bad_parse.get("success").cast())
  assert_eq(bad_parse.get("error").get("code").to_str(), "InvalidOptions")

  let bad_opts = create_session(@js.any("not-an-object"))
  assert_false(bad_opts.get("success").cast())
  assert_false(session_test_has_own_key(bad_opts, "session"))
  assert_eq(bad_opts.get("error").get("code").to_str(), "InvalidOptions")

  let missing_container = create_session(
    session_test_create_opts("<div>hello</div>", @js.null_()),
  )
  assert_false(missing_container.get("success").cast())
  assert_false(session_test_has_own_key(missing_container, "session"))
  assert_eq(
    missing_container.get("error").get("code").to_str(),
    "InvalidOptions",
  )

  let bad_source = @js.object()
  bad_source.set("source", @js.any(123))
  install_session_test_document()
  bad_source.set("container", session_test_container("session-root-a"))
  let bad_source_res = create_session(bad_source)
  assert_false(bad_source_res.get("success").cast())
  assert_eq(bad_source_res.get("error").get("code").to_str(), "InvalidOptions")
}

///|
test "mount-boundary detection is structural, not NodeId-dependent" {
  let old_text = @jsx_ast.JsxNode::Text("visible")
  let new_text = @jsx_ast.JsxNode::Text("visible")
  let old_child = @canopy_core.ProjNode::ProjNode(old_text, 1, 8, 20, [])
  let new_child = @canopy_core.ProjNode::ProjNode(new_text, 1, 8, 200, [])
  let old = @canopy_core.ProjNode::ProjNode(
    @jsx_ast.JsxNode::Element(tag="", attrs=[], children=[old_text]),
    0,
    8,
    10,
    [old_child],
  )
  let new = @canopy_core.ProjNode::ProjNode(
    @jsx_ast.JsxNode::Element(tag="section", attrs=[], children=[new_text]),
    0,
    8,
    100,
    [new_child],
  )
  assert_true(has_mount_boundary_transition(old, new))
}

///|
test "live session commits revisions, preserves ids, and closes idempotently" {
  install_session_test_document()
  let (handle, first) = session_test_create("<div>one</div>", "session-root-a")
  assert_true(first.get("success").cast())
  assert_eq(first.get("revision").cast(), 1)
  let first_id : Int32 = first.get("mountedIds").at(0).cast()
  assert_eq(session_test_root_child_count("session-root-a"), 1)

  let second = render_session(handle, "<div>two</div>")
  assert_true(second.get("success").cast())
  assert_eq(second.get("revision").cast(), 2)
  assert_eq(second.get("mountedIds").at(0).cast(), first_id)

  close_session(handle)
  close_session(handle)
  assert_eq(session_test_root_child_count("session-root-a"), 0)
  let closed = render_session(handle, "<div>three</div>")
  assert_false(closed.get("success").cast())
  assert_eq(closed.get("error").get("code").to_str(), "SessionClosed")
}

///|
test "live session publishes the complete mounted ID baseline" {
  install_session_test_document()
  let (handle, created_result) = session_test_create(
    "<div><span>one</span><i>two</i></div>", "session-root-a",
  )
  assert_eq(created_result.get("mountedIds").get("length").cast(), 5)

  let second = render_session(handle, "<div><span>ONE</span><i>two</i></div>")
  assert_true(second.get("success").cast())
  assert_eq(second.get("mountedIds").get("length").cast(), 5)

  let third = render_session(handle, "<div><span>ONE</span><i>TWO</i></div>")
  assert_true(third.get("success").cast())
  assert_eq(third.get("mountedIds").get("length").cast(), 5)
  close_session(handle)
}

///|
test "live sessions isolate DOM ownership" {
  install_session_test_document()
  let (handle_a, _) = session_test_create("<div>a</div>", "session-root-a")
  let (handle_b, _) = session_test_create("<div>b</div>", "session-root-b")
  assert_eq(session_test_root_child_count("session-root-a"), 1)
  assert_eq(session_test_root_child_count("session-root-b"), 1)
  close_session(handle_a)
  assert_eq(session_test_root_child_count("session-root-a"), 0)
  assert_eq(session_test_root_child_count("session-root-b"), 1)
  let b_update = render_session(handle_b, "<div>bb</div>")
  assert_true(b_update.get("success").cast())
  close_session(handle_b)
}

///|
test "changed element tags remount descendants across the parent boundary" {
  install_session_test_document()
  let (handle, _) = session_test_create(
    "<di><span>x</span></di>", "session-root-a",
  )
  let updated = render_session(handle, "<div><span>x</span></div>")
  assert_true(updated.get("success").cast())
  assert_eq(session_test_first_nested_tag("session-root-a"), "span")
  close_session(handle)
}

///|
test "DOM adapter honors sibling indexes for inserted children" {
  install_session_test_document()
  let (handle, _) = session_test_create(
    "<div><span>a</span><span>b</span></div>", "session-root-a",
  )
  let updated = render_session(
    handle, "<div><span>x</span><span>a</span><span>b</span></div>",
  )
  assert_true(updated.get("success").cast())
  assert_eq(session_test_nested_texts("session-root-a"), "x|a|b")
  close_session(handle)
}

///|
test "DOM adapter releases removed siblings before inserting replacements" {
  install_session_test_document()
  let (handle, _) = session_test_create(
    "<div><span>a</span><span>b</span><span>c</span></div>", "session-root-a",
  )
  let updated = render_session(
    handle, "<div><span>b</span><span>c</span>{e}</div>",
  )
  assert_true(updated.get("success").cast())
  assert_eq(session_test_nested_texts("session-root-a"), "b|c|{e}")
  close_session(handle)
}

///|
test "DOM failure keeps the committed revision and next success repairs dirty state" {
  install_session_test_document()
  let (handle, created_result) = session_test_create(
    "<div>one</div>", "session-root-a",
  )
  let committed_id : Int32 = created_result.get("mountedIds").at(0).cast()
  set_session_test_append_failure(true)
  let failed = render_session(handle, "<div><p>two</p></div>")
  assert_false(failed.get("success").cast())
  assert_eq(failed.get("revision").cast(), 1)
  assert_eq(failed.get("mountedIds").at(0).cast(), committed_id)
  assert_eq(failed.get("error").get("code").to_str(), "DomApplyError")

  set_session_test_append_failure(false)
  let repaired = render_session(handle, "<div><p>two</p></div>")
  assert_true(repaired.get("success").cast())
  assert_eq(repaired.get("revision").cast(), 2)
  assert_eq(session_test_root_child_count("session-root-a"), 1)
  close_session(handle)
}

///|
fn wbtest_js_tree_text(value : String) -> @js.Any {
  let node = @js.object()
  node.set("kind", @js.any("text"))
  node.set("value", @js.any(value))
  node
}

///|
fn wbtest_js_tree_element(
  tag : String,
  attrs : Array[(String, String)],
  children : Array[@js.Any],
) -> @js.Any {
  let node = @js.object()
  node.set("kind", @js.any("element"))
  node.set("tag", @js.any(tag))
  let js_attrs = FixedArray::makei(attrs.length(), i => {
    let (k, v) = attrs[i]
    let attr = @js.object()
    attr.set("name", @js.any(k))
    attr.set("value", @js.any(v))
    attr
  })
  node.set("attrs", @js.any(js_attrs))
  node.set("children", @js.any(FixedArray::from_array(children)))
  node
}

///|
fn wbtest_projection_texts(
  node : @canopy_core.ProjNode[@jsx_ast.JsxNode],
) -> Array[String] {
  match node.kind {
    @jsx_ast.JsxNode::Text(value) => [value]
    _ => node.children.map(wbtest_projection_texts).flatten()
  }
}

///|

///|
test "exhausted revision rejects source before parser or DOM work" {
  install_session_test_document()
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let session = session_test_live(handle)
  session.baseline = SessionBaseline(
    mounted_origin=Source,
    dirty=false,
    revision=MAX_SESSION_REVISION,
  )

  let rejected = render_session(handle, "<div>uncommitted</div>")
  assert_false(rejected.get("success").cast())
  assert_eq(rejected.get("revision").cast(), MAX_SESSION_REVISION)
  assert_eq(rejected.get("error").get("code").to_str(), "RevisionExhausted")
  assert_eq(session.committed_source, "<div>initial</div>")
  assert_eq(session_test_nested_texts("session-root-a"), "initial")
  close_session(handle)
}

///|
test "source projection failure after candidate restores and recovers" {
  install_session_test_document()
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let tree = wbtest_js_tree_element("div", [("data-genui-kind", "stack")], [
    wbtest_js_tree_text("candidate"),
  ])
  let candidate = commit_js_tree_to_session(handle, @js.any(1), tree)
  assert_true(candidate.get("success").cast())
  let candidate_root_identity = session_test_root_child_identity(
    "session-root-a",
  )
  let session = session_test_live(handle)
  let candidate_mounted_ids = session.mounted_ids.copy()

  let permit = match begin_render(session.baseline) {
    Ok(p) => p
    Err(_) => abort("expected render permit")
  }
  session.parser.replace_source("<div>uncommitted</div>")
  let failed = finish_source_render(
    session,
    permit,
    "<div>uncommitted</div>",
    read_source_diagnostics(session),
    Failed,
  ).to_js()
  assert_false(failed.get("success").cast())
  assert_eq(failed.get("revision").cast(), 2)
  assert_eq(failed.get("error").get("code").to_str(), "ProjectionError")
  assert_true(session.mounted_ids == candidate_mounted_ids)
  assert_true(session.baseline.mounted_origin == Projected)
  assert_false(session.baseline.dirty)
  assert_eq(session.committed_source, "<div>initial</div>")
  assert_eq(session_test_nested_texts("session-root-a"), "candidate")
  assert_eq(
    session_test_root_child_identity("session-root-a"),
    candidate_root_identity,
  )
  match read_source_projection(session) {
    Available(projection) =>
      assert_true(wbtest_projection_texts(projection) == ["initial"])
    _ => abort("restored source projection must be available")
  }

  let recovered = render_session(handle, "<div>recovered</div>")
  assert_true(recovered.get("success").cast())
  assert_eq(recovered.get("revision").cast(), 3)
  assert_true(session.baseline.mounted_origin == Source)
  assert_false(session.baseline.dirty)
  assert_eq(session.committed_source, "<div>recovered</div>")
  assert_eq(session_test_nested_texts("session-root-a"), "recovered")
  assert_true(
    session_test_root_child_identity("session-root-a") !=
    candidate_root_identity,
  )
  close_session(handle)
}

///|
test "DOM adapter preserves string attributes verbatim" {
  install_session_test_document()
  let (handle, created_result) = session_test_create(
    "<div data-label=\"a&amp;b\" data-other=\"&amp;\"/>", "session-root-a",
  )
  assert_true(created_result.get("success").cast())
  assert_eq(
    session_test_root_attribute("session-root-a", "data-label"),
    "a&amp;b",
  )
  assert_eq(
    session_test_root_attribute("session-root-a", "data-other"),
    "&amp;",
  )
  close_session(handle)
}

///|
test "DOM adapter removes attributes absent from SetAttrs" {
  install_session_test_document()
  let (handle, _) = session_test_create(
    "<div data-genui-label=\"old\" data-other=\"keep\"/>", "session-root-a",
  )
  let updated = render_session(handle, "<div data-genui-label=\"new\"/>")
  assert_true(updated.get("success").cast())
  assert_eq(
    session_test_root_attribute("session-root-a", "data-genui-label"),
    "new",
  )
  assert_false(session_test_has_root_attribute("session-root-a", "data-other"))
  assert_true(
    session_test_root_attribute("session-root-a", "data-node-id").length() > 0,
  )
  assert_true(session_test_has_root_attribute("session-root-a", "data-node-id"))
  close_session(handle)
}

///|
test "DOM adapter reserves the renderer node identity attribute" {
  install_session_test_document()
  let (handle, created_result) = session_test_create(
    "<div data-node-id=\"spoof\"/>", "session-root-a",
  )
  let created = {
    let o = @js.object()
    o.set("success", created_result.get("success"))
    o.set("result", created_result)
    o
  }
  assert_true(created.get("success").cast())
  let initial_id = session_test_root_attribute("session-root-a", "data-node-id")
  assert_true(initial_id != "spoof")

  let updated = render_session(handle, "<div data-node-id=\"spoof-again\"/>")
  assert_true(updated.get("success").cast())
  assert_true(
    session_test_root_attribute("session-root-a", "data-node-id") !=
    "spoof-again",
  )
  close_session(handle)
}

///|
test "DOM adapter uses the last applicable duplicate attribute" {
  install_session_test_document()
  let (handle, created_result) = session_test_create(
    "<div data-genui-label=\"first\" data-genui-label=\"second\"/>", "session-root-a",
  )
  let created = {
    let o = @js.object()
    o.set("success", created_result.get("success"))
    o.set("result", created_result)
    o
  }
  assert_true(created.get("success").cast())
  assert_eq(
    session_test_root_attribute("session-root-a", "data-genui-label"),
    "second",
  )
  close_session(handle)
}

///|
test "DOM adapter normalizes bare and opaque expression attributes" {
  install_session_test_document()
  let (handle, _) = session_test_create(
    "<div data-genui-label=\"old\"/>", "session-root-a",
  )
  let expression = render_session(handle, "<div data-genui-label={value}/>")
  assert_true(expression.get("success").cast())
  assert_false(
    session_test_has_root_attribute("session-root-a", "data-genui-label"),
  )

  let bare = render_session(handle, "<div hidden/>")
  assert_true(bare.get("success").cast())
  assert_true(session_test_has_root_attribute("session-root-a", "hidden"))
  assert_eq(session_test_root_attribute("session-root-a", "hidden"), "")
  assert_false(
    session_test_has_root_attribute("session-root-a", "data-genui-label"),
  )
  close_session(handle)
}

///|
test "dry-run failure leaves the candidate uncommitted and repairs next time" {
  install_session_test_document()
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let session = session_test_live(handle)
  // Simulate an internal model divergence without touching the real DOM.
  session.dry_run_model = @jsx_proj.DryRunModel::empty()

  let failed = render_session(handle, "<div>two</div>")
  assert_false(failed.get("success").cast())
  assert_eq(failed.get("revision").cast(), 1)
  assert_eq(failed.get("error").get("code").to_str(), "DryRunError")
  assert_eq(session_test_nested_texts("session-root-a"), "initial")

  let repaired = render_session(handle, "<div>two</div>")
  assert_true(repaired.get("success").cast())
  assert_eq(repaired.get("revision").cast(), 2)
  assert_eq(session_test_nested_texts("session-root-a"), "two")
  close_session(handle)
}

///|
test "session handle exposes first-class render, commitTree, inspect, and close methods" {
  install_session_test_document()
  let created = create_session(
    session_test_create_opts(
      "<div>initial</div>",
      session_test_container("session-root-a"),
    ),
  )
  assert_true(created.get("success").cast())
  assert_false(session_test_has_own_key(created, "error"))
  assert_eq(created.get("revision").cast(), 1)
  let handle = created.get("session")
  assert_eq(handle.get("render").type_of(), "function")
  assert_eq(handle.get("commitTree").type_of(), "function")
  assert_eq(handle.get("inspect").type_of(), "function")
  assert_eq(handle.get("close").type_of(), "function")
  assert_eq(handle.get("replayCandidate").type_of(), "undefined")
  assert_eq(handle.get("createAsyncDriver").type_of(), "undefined")
  assert_eq(handle.get("commitFeasibility").type_of(), "undefined")

  let snap = handle.call("inspect", [])
  assert_false(snap.get("closed").cast())
  assert_eq(snap.get("revision").cast(), 1)

  let tree = wbtest_js_tree_element("div", [("data-genui-kind", "stack")], [
    wbtest_js_tree_text("unsafe <tag> {expr}"),
  ])
  let bad_render = handle.call("render", [@js.any(99)])
  assert_false(bad_render.get("success").cast())
  assert_eq(bad_render.get("error").get("code").to_str(), "InvalidOptions")
  assert_eq(bad_render.get("revision").cast(), 1)

  let bad_rev = handle.call("commitTree", [@js.any("1"), tree])
  assert_false(bad_rev.get("success").cast())
  assert_eq(bad_rev.get("error").get("code").to_str(), "InvalidOptions")

  let committed = handle.call("commitTree", [@js.any(1), tree])
  assert_true(committed.get("success").cast())
  assert_eq(committed.get("revision").cast(), 2)
  assert_eq(session_test_nested_texts("session-root-a"), "unsafe <tag> {expr}")

  let stale = handle.call("commitTree", [@js.any(1), tree])
  assert_false(stale.get("success").cast())
  assert_eq(stale.get("error").get("code").to_str(), "BaseRevisionMismatch")

  let invalid = handle.call("commitTree", [@js.any(2), @js.object()])
  assert_false(invalid.get("success").cast())
  assert_eq(invalid.get("error").get("code").to_str(), "InvalidTree")
  assert_true(
    (invalid.get("error").get("message").cast() : String).contains("'kind'"),
  )

  let _ = handle.call("close", [])
  let after_close = handle.call("inspect", [])
  assert_true(after_close.get("closed").cast())
}
