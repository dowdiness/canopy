///| Contract and whitebox invariant tests for the V1 JSX FFI session API.
///
/// Public contract tests drive the real exported JS surface (`createSession`,
/// `parseJsx`, and the returned handle's `render` / `commitTree` / `inspect` /
/// `close` methods). Whitebox tests are reserved for internal state invariants
/// and fault injection (revision cap, dry-run divergence, uncommitted parser
/// state, source identity isolation, mount-boundary detection).

///|
extern "js" fn install_session_test_document() -> Unit =
  #|() => {
  #|  const state = { failAppend: false, failRemove: false, onAppend: null, nextNodeId: 1 };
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
  #|        if (state.onAppend) {
  #|          const cb = state.onAppend;
  #|          state.onAppend = null;
  #|          cb();
  #|        }
  #|        if (state.failAppend) throw new Error("append failed");
  #|        if (child.parent) child.remove();
  #|        child.parent = this;
  #|        this.children.push(child);
  #|        return child;
  #|      },
  #|      insertBefore(child, reference) {
  #|        if (state.onAppend) {
  #|          const cb = state.onAppend;
  #|          state.onAppend = null;
  #|          cb();
  #|        }
  #|        if (state.failAppend) throw new Error("append failed");
  #|        if (child.parent) child.remove();
  #|        const i = this.children.indexOf(reference);
  #|        child.parent = this;
  #|        if (i < 0) this.children.push(child); else this.children.splice(i, 0, child);
  #|        return child;
  #|      },
  #|      remove() {
  #|        if (state.failRemove) throw new Error("remove failed");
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
extern "js" fn set_session_test_remove_failure(value : Bool) -> Unit =
  #|(value) => { document.__canopySessionState.failRemove = value; }

///|
extern "js" fn set_session_test_on_append(callback : @js.Any) -> Unit =
  #|(callback) => { document.__canopySessionState.onAppend = callback; }

///|
extern "js" fn session_test_has_own_key(value : @js.Any, key : String) -> Bool =
  #|(value, key) => Object.prototype.hasOwnProperty.call(value, key)

///|
extern "js" fn session_test_root_child_count(root_id : String) -> Int32 =
  #|(rootId) => document.getElementById(rootId).children.length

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
/// Open a session through the real `createSession` entrypoint and return
/// `(js_handle, initial_envelope)`.
fn open_test_session(source : String, root_id : String) -> (@js.Any, @js.Any) {
  let created = create_session(
    session_test_create_opts(source, session_test_container(root_id)),
  )
  if !(created.get("success").cast() : Bool) {
    let code = created.get("error").get("code").to_str()
    let message = created.get("error").get("message").to_str()
    abort("unexpected createSession failure: \{code}: \{message}")
  }
  (created.get("session"), created)
}

///|
fn js_render(handle : @js.Any, source : String) -> @js.Any {
  handle.call("render", [@js.any(source)])
}

///|
fn js_commit_tree(
  handle : @js.Any,
  base_revision : Int32,
  tree : @js.Any,
) -> @js.Any {
  handle.call("commitTree", [@js.any(base_revision), tree])
}

///|
fn js_close(handle : @js.Any) -> Unit {
  ignore(handle.call("close", []))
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

// ── Public JS contract tests ────────────────────────────────────────────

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
test "createSession and render expose structured diagnostics in strict and delta modes" {
  install_session_test_document()
  // Strict mode (default) rejects syntax errors with VerificationFailed and structured diagnostics.
  let strict_rejected = create_session(
    session_test_create_opts(
      "<div><span>unclosed</div>",
      session_test_container("session-root-a"),
    ),
  )
  assert_false(strict_rejected.get("success").cast())
  assert_eq(
    strict_rejected.get("error").get("code").to_str(),
    "VerificationFailed",
  )
  assert_true(
    (strict_rejected.get("diagnostics").get("length").cast() : Int32) > 0,
  )
  let first_diag = strict_rejected.get("diagnostics").at(0)
  assert_eq(first_diag.get("code").to_str(), "JSX_SYNTAX_ERROR")
  assert_eq(first_diag.get("severity").to_str(), "error")
  assert_true((first_diag.get("line").cast() : Int32) >= 1)
  assert_true((first_diag.get("column").cast() : Int32) >= 1)

  // Delta mode allows syntax recovery while surfacing structured diagnostics.
  let delta_opts = session_test_create_opts(
    "<div><span>unclosed</div>",
    session_test_container("session-root-a"),
  )
  delta_opts.set("mode", @js.any("delta"))
  let created = create_session(delta_opts)
  assert_true(created.get("success").cast())
  assert_false(session_test_has_own_key(created, "error"))
  assert_eq(created.get("revision").cast(), 1)
  assert_true((created.get("mountedIds").get("length").cast() : Int32) > 0)
  assert_true((created.get("diagnostics").get("length").cast() : Int32) > 0)
  assert_eq(
    created.get("diagnostics").at(0).get("code").to_str(),
    "JSX_SYNTAX_ERROR",
  )

  let handle = created.get("session")
  let bad_render = handle.call("render", [@js.any(99)])
  assert_false(bad_render.get("success").cast())
  assert_eq(bad_render.get("revision").cast(), 1)
  assert_true((bad_render.get("mountedIds").get("length").cast() : Int32) > 0)
  assert_true(bad_render.get("diagnostics").is_array())
  assert_eq(bad_render.get("error").get("code").to_str(), "InvalidOptions")
  assert_eq(
    bad_render.get("error").get("message").to_str(),
    "source must be a string",
  )
  js_close(handle)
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
  assert_eq(session_test_root_child_count("session-root-a"), 0)
}

///|
test "session handle exposes first-class render, commitTree, inspect, and close methods" {
  install_session_test_document()
  let (handle, created) = open_test_session(
    "<div>initial</div>", "session-root-a",
  )
  assert_true(created.get("success").cast())
  assert_false(session_test_has_own_key(created, "error"))
  assert_eq(created.get("revision").cast(), 1)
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
  let bad_rev = handle.call("commitTree", [@js.any("1"), tree])
  assert_false(bad_rev.get("success").cast())
  assert_eq(bad_rev.get("error").get("code").to_str(), "InvalidOptions")

  let committed = js_commit_tree(handle, 1, tree)
  assert_true(committed.get("success").cast())
  assert_eq(committed.get("revision").cast(), 2)
  assert_eq(session_test_nested_texts("session-root-a"), "unsafe <tag> {expr}")

  let stale = js_commit_tree(handle, 1, tree)
  assert_false(stale.get("success").cast())
  assert_eq(stale.get("error").get("code").to_str(), "BaseRevisionMismatch")

  let invalid = js_commit_tree(handle, 2, @js.object())
  assert_false(invalid.get("success").cast())
  assert_eq(invalid.get("error").get("code").to_str(), "InvalidTree")
  assert_true(
    (invalid.get("error").get("message").cast() : String).contains("'kind'"),
  )

  js_close(handle)
  let after_close = handle.call("inspect", [])
  assert_true(after_close.get("closed").cast())
}

///|
test "live session commits revisions, preserves ids, and closes idempotently" {
  install_session_test_document()
  let (handle, first) = open_test_session("<div>one</div>", "session-root-a")
  assert_true(first.get("success").cast())
  assert_eq(first.get("revision").cast(), 1)
  let first_id : Int32 = first.get("mountedIds").at(0).cast()
  assert_eq(session_test_root_child_count("session-root-a"), 1)

  let second = js_render(handle, "<div>two</div>")
  assert_true(second.get("success").cast())
  assert_eq(second.get("revision").cast(), 2)
  assert_eq(second.get("mountedIds").at(0).cast(), first_id)

  js_close(handle)
  js_close(handle)
  assert_eq(session_test_root_child_count("session-root-a"), 0)
  let closed = js_render(handle, "<div>three</div>")
  assert_false(closed.get("success").cast())
  assert_eq(closed.get("error").get("code").to_str(), "SessionClosed")
}

///|
test "live session publishes the complete mounted ID baseline" {
  install_session_test_document()
  let (handle, created_result) = open_test_session(
    "<div><span>one</span><i>two</i></div>", "session-root-a",
  )
  assert_eq(created_result.get("mountedIds").get("length").cast(), 5)

  let second = js_render(handle, "<div><span>ONE</span><i>two</i></div>")
  assert_true(second.get("success").cast())
  assert_eq(second.get("mountedIds").get("length").cast(), 5)

  let third = js_render(handle, "<div><span>ONE</span><i>TWO</i></div>")
  assert_true(third.get("success").cast())
  assert_eq(third.get("mountedIds").get("length").cast(), 5)
  js_close(handle)
}

///|
test "live sessions isolate DOM ownership" {
  install_session_test_document()
  let (handle_a, _) = open_test_session("<div>a</div>", "session-root-a")
  let (handle_b, _) = open_test_session("<div>b</div>", "session-root-b")
  assert_eq(session_test_root_child_count("session-root-a"), 1)
  assert_eq(session_test_root_child_count("session-root-b"), 1)
  js_close(handle_a)
  assert_eq(session_test_root_child_count("session-root-a"), 0)
  assert_eq(session_test_root_child_count("session-root-b"), 1)
  let b_update = js_render(handle_b, "<div>bb</div>")
  assert_true(b_update.get("success").cast())
  js_close(handle_b)
}

///|
test "changed element tags remount descendants across the parent boundary" {
  install_session_test_document()
  let (handle, _) = open_test_session(
    "<section><span>x</span></section>", "session-root-a",
  )
  let updated = js_render(handle, "<div><span>x</span></div>")
  assert_true(updated.get("success").cast())
  assert_eq(session_test_first_nested_tag("session-root-a"), "span")
  js_close(handle)
}

///|
test "DOM adapter honors sibling indexes for inserted children" {
  install_session_test_document()
  let (handle, _) = open_test_session(
    "<div><span>a</span><span>b</span></div>", "session-root-a",
  )
  let updated = js_render(
    handle, "<div><span>x</span><span>a</span><span>b</span></div>",
  )
  assert_true(updated.get("success").cast())
  assert_eq(session_test_nested_texts("session-root-a"), "x|a|b")
  js_close(handle)
}

///|
test "DOM adapter releases removed siblings before inserting replacements" {
  install_session_test_document()
  let opts = session_test_create_opts(
    "<div><span>a</span><span>b</span><span>c</span></div>",
    session_test_container("session-root-a"),
  )
  let pol = @js.object()
  pol.set("allowExprChildren", @js.any(true))
  opts.set("policy", pol)
  let created = create_session(opts)
  assert_true(created.get("success").cast())
  let handle = created.get("session")
  let updated = js_render(handle, "<div><span>b</span><span>c</span>{e}</div>")
  assert_true(updated.get("success").cast())
  assert_eq(session_test_nested_texts("session-root-a"), "b|c|{e}")
  js_close(handle)
}

///|
test "DOM failure keeps the committed revision and next success repairs dirty state" {
  install_session_test_document()
  let (handle, created_result) = open_test_session(
    "<div>one</div>", "session-root-a",
  )
  let committed_id : Int32 = created_result.get("mountedIds").at(0).cast()
  set_session_test_append_failure(true)
  let failed = js_render(handle, "<div><p>two</p></div>")
  assert_false(failed.get("success").cast())
  assert_eq(failed.get("revision").cast(), 1)
  assert_eq(failed.get("mountedIds").at(0).cast(), committed_id)
  assert_eq(failed.get("error").get("code").to_str(), "DomApplyError")

  set_session_test_append_failure(false)
  let repaired = js_render(handle, "<div><p>two</p></div>")
  assert_true(repaired.get("success").cast())
  assert_eq(repaired.get("revision").cast(), 2)
  assert_eq(session_test_root_child_count("session-root-a"), 1)
  js_close(handle)
}

///|
test "remount clear failure is caught as DomApplyError and recovers" {
  install_session_test_document()
  let (handle, _) = open_test_session(
    "<section><span>x</span></section>", "session-root-a",
  )
  set_session_test_remove_failure(true)
  let failed = js_render(handle, "<div><span>x</span></div>")
  set_session_test_remove_failure(false)
  assert_false(failed.get("success").cast())
  assert_eq(failed.get("revision").cast(), 1)
  assert_eq(failed.get("error").get("code").to_str(), "DomApplyError")

  let recovered = js_render(handle, "<div><span>x</span></div>")
  assert_true(recovered.get("success").cast())
  assert_eq(recovered.get("revision").cast(), 2)
  assert_eq(session_test_first_nested_tag("session-root-a"), "span")
  js_close(handle)
}

///|
test "re-entrant render during DOM commit is rejected with RenderInProgress" {
  install_session_test_document()
  let (handle, _) = open_test_session("<div>one</div>", "session-root-a")
  let mut inner_result : @js.Any? = None
  set_session_test_on_append(
    @js.fn0(fn() {
      inner_result = Some(js_render(handle, "<div>reentrant</div>"))
      @js.undefined()
    }),
  )
  let outer = js_render(handle, "<div><p>two</p></div>")
  assert_true(outer.get("success").cast())
  assert_eq(outer.get("revision").cast(), 2)
  assert_eq(session_test_nested_texts("session-root-a"), "two")
  guard inner_result is Some(inner) else {
    abort("expected re-entrant render callback to fire")
  }
  assert_false(inner.get("success").cast())
  assert_eq(inner.get("error").get("code").to_str(), "RenderInProgress")
  js_close(handle)
}

///|
test "DOM adapter preserves string attributes verbatim" {
  install_session_test_document()
  let (handle, _) = open_test_session(
    "<div data-label=\"a&amp;b\" data-other=\"&amp;\"/>", "session-root-a",
  )
  assert_eq(
    session_test_root_attribute("session-root-a", "data-label"),
    "a&amp;b",
  )
  assert_eq(
    session_test_root_attribute("session-root-a", "data-other"),
    "&amp;",
  )
  js_close(handle)
}

///|
test "DOM adapter removes attributes absent from SetAttrs" {
  install_session_test_document()
  let (handle, _) = open_test_session(
    "<div data-genui-label=\"old\" data-other=\"keep\"/>", "session-root-a",
  )
  let updated = js_render(handle, "<div data-genui-label=\"new\"/>")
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
  js_close(handle)
}

///|
test "policy rejects renderer node identity attribute spoofing" {
  install_session_test_document()
  let rejected_init = create_session(
    session_test_create_opts(
      "<div data-node-id=\"spoof\"/>",
      session_test_container("session-root-a"),
    ),
  )
  assert_false(rejected_init.get("success").cast())
  assert_eq(
    rejected_init.get("error").get("code").to_str(),
    "VerificationFailed",
  )
  assert_eq(
    rejected_init.get("diagnostics").at(0).get("code").to_str(),
    "JSX_RESERVED_ATTR",
  )
  assert_eq(session_test_root_child_count("session-root-a"), 0)

  let (handle, _) = open_test_session("<div/>", "session-root-a")
  let initial_id = session_test_root_attribute("session-root-a", "data-node-id")
  assert_true(initial_id.length() > 0)

  let updated = js_render(handle, "<div data-node-id=\"spoof-again\"/>")
  assert_false(updated.get("success").cast())
  assert_eq(updated.get("error").get("code").to_str(), "VerificationFailed")
  assert_eq(
    updated.get("diagnostics").at(0).get("code").to_str(),
    "JSX_RESERVED_ATTR",
  )
  assert_eq(
    session_test_root_attribute("session-root-a", "data-node-id"),
    initial_id,
  )
  js_close(handle)
}

///|
test "DOM adapter uses the last applicable duplicate attribute" {
  install_session_test_document()
  let (handle, _) = open_test_session(
    "<div data-genui-label=\"first\" data-genui-label=\"second\"/>", "session-root-a",
  )
  assert_eq(
    session_test_root_attribute("session-root-a", "data-genui-label"),
    "second",
  )
  js_close(handle)
}

///|
test "DOM adapter normalizes bare and policy-allowed expression attributes" {
  install_session_test_document()
  // Default-deny rejects expression attributes.
  let (strict_handle, _) = open_test_session(
    "<div data-genui-label=\"old\"/>", "session-root-a",
  )
  let blocked_expr = js_render(strict_handle, "<div data-genui-label={value}/>")
  assert_false(blocked_expr.get("success").cast())
  assert_eq(
    blocked_expr.get("error").get("code").to_str(),
    "VerificationFailed",
  )
  assert_eq(
    blocked_expr.get("diagnostics").at(0).get("code").to_str(),
    "JSX_DISALLOWED_EXPR_ATTR",
  )
  js_close(strict_handle)

  // Opting into allowExprAttrs permits opaque expression attrs, which DOM adapter omits.
  let opts = session_test_create_opts(
    "<div data-genui-label=\"old\"/>",
    session_test_container("session-root-a"),
  )
  let pol = @js.object()
  pol.set("allowExprAttrs", @js.any(true))
  opts.set("policy", pol)
  let created = create_session(opts)
  assert_true(created.get("success").cast())
  let handle = created.get("session")

  let expression = js_render(handle, "<div data-genui-label={value}/>")
  assert_true(expression.get("success").cast())
  assert_false(
    session_test_has_root_attribute("session-root-a", "data-genui-label"),
  )

  let bare = js_render(handle, "<div hidden/>")
  assert_true(bare.get("success").cast())
  assert_true(session_test_has_root_attribute("session-root-a", "hidden"))
  assert_eq(session_test_root_attribute("session-root-a", "hidden"), "")
  assert_false(
    session_test_has_root_attribute("session-root-a", "data-genui-label"),
  )
  js_close(handle)
}

///|
test "JS boundary rejects XSS tags, event handlers, and unsafe URLs without mutating DOM" {
  install_session_test_document()
  let (handle, _) = open_test_session("<div>safe</div>", "session-root-a")

  // 1. Forbidden <script> tag via render
  let xss_tag = js_render(handle, "<div><script>alert(1)</script></div>")
  assert_false(xss_tag.get("success").cast())
  assert_eq(xss_tag.get("error").get("code").to_str(), "VerificationFailed")
  assert_eq(
    xss_tag.get("diagnostics").at(0).get("code").to_str(),
    "JSX_DISALLOWED_TAG",
  )
  assert_eq(xss_tag.get("revision").cast(), 1)
  assert_eq(session_test_nested_texts("session-root-a"), "safe")

  // 2. Event handler onClick via render
  let xss_event = js_render(handle, "<div onClick=\"alert(1)\">bad</div>")
  assert_false(xss_event.get("success").cast())
  assert_eq(xss_event.get("error").get("code").to_str(), "VerificationFailed")
  assert_eq(
    xss_event.get("diagnostics").at(0).get("code").to_str(),
    "JSX_FORBIDDEN_EVENT_HANDLER",
  )
  assert_eq(xss_event.get("revision").cast(), 1)

  // 3. Obfuscated javascript: URL and protocol-relative //evil.com URL
  let xss_js_url = js_render(
    handle, "<a href=\"  JaVaScRiPt:alert(1)\">click</a>",
  )
  assert_false(xss_js_url.get("success").cast())
  assert_eq(
    xss_js_url.get("diagnostics").at(0).get("code").to_str(),
    "JSX_UNSAFE_URL",
  )
  let xss_proto_rel = js_render(
    handle, "<a href=\"//evil.com/phish\">click</a>",
  )
  assert_false(xss_proto_rel.get("success").cast())
  assert_eq(
    xss_proto_rel.get("diagnostics").at(0).get("code").to_str(),
    "JSX_UNSAFE_URL",
  )

  // 4. commitTree enforces the exact same policy
  let bad_tree = wbtest_js_tree_element("script", [], [
    wbtest_js_tree_text("pwn"),
  ])
  let tree_res = js_commit_tree(handle, 1, bad_tree)
  assert_false(tree_res.get("success").cast())
  assert_eq(tree_res.get("error").get("code").to_str(), "VerificationFailed")
  assert_eq(
    tree_res.get("diagnostics").at(0).get("code").to_str(),
    "JSX_DISALLOWED_TAG",
  )
  assert_eq(session_test_nested_texts("session-root-a"), "safe")

  js_close(handle)
}

// ── Additional JS boundary security & encoding tests ────────────────────

///|
test "Delta mode still rejects XSS tags on initial createSession" {
  install_session_test_document()
  let opts = session_test_create_opts(
    "<div><script>alert(1)</script></div>",
    session_test_container("session-root-a"),
  )
  opts.set("mode", @js.any("delta"))
  let rejected = create_session(opts)
  assert_false(rejected.get("success").cast())
  assert_eq(rejected.get("error").get("code").to_str(), "VerificationFailed")
  assert_eq(
    rejected.get("diagnostics").at(0).get("code").to_str(),
    "JSX_DISALLOWED_TAG",
  )
  assert_eq(session_test_root_child_count("session-root-a"), 0)
}

///|
test "render rejects unpaired surrogates as InvalidOptions without mutating DOM" {
  install_session_test_document()
  let (handle, _) = open_test_session("<div>ok</div>", "session-root-a")
  let lone_high = "😀".unsafe_substring(start=0, end=1)
  let rejected = js_render(handle, "<div>" + lone_high + "</div>")
  assert_false(rejected.get("success").cast())
  assert_eq(rejected.get("error").get("code").to_str(), "InvalidOptions")
  assert_eq(rejected.get("revision").cast(), 1)
  assert_eq(session_test_nested_texts("session-root-a"), "ok")
  js_close(handle)
}

///|
test "streaming mode accepts incremental prefixes with allowExprChildren and blocks XSS" {
  install_session_test_document()
  let opts = session_test_create_opts(
    "<div class=\"card\">",
    session_test_container("session-root-a"),
  )
  opts.set("mode", @js.any("streaming"))
  let pol = @js.object()
  pol.set("allowExprChildren", @js.any(true))
  opts.set("policy", pol)
  let created = create_session(opts)
  assert_true(created.get("success").cast())
  assert_eq(created.get("revision").cast(), 1)
  let handle = created.get("session")

  let step2 = js_render(handle, "<div class=\"card\">\n  <h1 class=\"title\">")
  assert_true(step2.get("success").cast())
  assert_eq(step2.get("revision").cast(), 2)

  let step3 = js_render(
    handle, "<div class=\"card\">\n  <h1 class=\"title\">Hi <span>{user.name}</span></h1>\n</div>",
  )
  assert_true(step3.get("success").cast())
  assert_eq(step3.get("revision").cast(), 3)

  let blocked = js_render(
    handle, "<div class=\"card\"><script>alert(1)</script></div>",
  )
  assert_false(blocked.get("success").cast())
  assert_eq(blocked.get("error").get("code").to_str(), "VerificationFailed")
  assert_eq(blocked.get("revision").cast(), 3)
  js_close(handle)
}
