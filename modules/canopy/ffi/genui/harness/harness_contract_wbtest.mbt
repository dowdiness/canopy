///| Whitebox contract tests for `@moonbit/crdt-genui-harness` (async driver & feasibility).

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
fn dummy_closed_session_handle() -> @js.Any {
  install_session_test_document()
  let opts = @js.object()
  opts.set("source", @js.any("<div>initial</div>"))
  opts.set(
    "container",
    @js.global()
    .get("document")
    .call("getElementById", [@js.any("session-root-a")]),
  )
  let created = @jsx_ffi.create_session(opts)
  let handle = created.get("session")
  let _ = handle.call("close", [])
  handle
}

///|
fn driver_opts(session : @js.Any, base_revision : @js.Any) -> @js.Any {
  let opts = @js.object()
  opts.set("session", session)
  opts.set("baseRevision", base_revision)
  opts
}

///|
test "strict JS boundary validation rejects missing/wrong-type options and invalid session handles" {
  // evaluateFeasibility with non-object / missing options
  let eval_bad = evaluate_feasibility(@js.any("not-an-object"))
  assert_eq(eval_bad.get("success").cast(), false)
  assert_eq((eval_bad.get("classification").cast() : String), "invalid_options")
  assert_eq(eval_bad.get("error").get("code").to_str(), "InvalidOptions")
  assert_eq(eval_bad.get("evidence").type_of(), "undefined")
  assert_eq(eval_bad.get("session").type_of(), "undefined")
  assert_eq(
    (eval_bad.get("error").get("message").cast() : String).contains(
      "must be a plain object",
    ),
    true,
  )

  let eval_missing = evaluate_feasibility(@js.object())
  assert_eq(eval_missing.get("success").cast(), false)
  assert_eq(
    (eval_missing.get("classification").cast() : String),
    "invalid_options",
  )
  assert_eq(eval_missing.get("error").get("code").to_str(), "InvalidOptions")
  assert_eq(
    (eval_missing.get("error").get("message").cast() : String).contains(
      "rawCandidate",
    ),
    true,
  )

  // createAsyncDriver rejects non-object options and fake session handle
  let bad_driver_opts = create_async_driver_js(@js.any("not-an-object"))
  assert_eq(bad_driver_opts.get("success").cast(), false)
  assert_eq(bad_driver_opts.get("error").get("code").to_str(), "InvalidOptions")

  let fake_driver = create_async_driver_js(
    driver_opts(@js.object(), @js.any(0)),
  )
  assert_eq(fake_driver.get("success").cast(), false)
  assert_eq(fake_driver.get("driver").type_of(), "undefined")
  assert_eq(fake_driver.get("error").get("code").to_str(), "InvalidOptions")
  assert_eq(
    (fake_driver.get("error").get("message").cast() : String).contains(
      "createSession",
    ),
    true,
  )

  // commitFeasibility rejects fake session handle
  let bad_commit_opts = @js.object()
  bad_commit_opts.set("session", @js.object())
  bad_commit_opts.set("baseRevision", @js.any(0))
  bad_commit_opts.set("rawCandidate", @js.any("{}"))
  bad_commit_opts.set("capabilities", @js.object())
  bad_commit_opts.set("dataset", @js.object())
  let bad_commit = commit_feasibility(bad_commit_opts)
  assert_eq(bad_commit.get("success").cast(), false)
  assert_eq(bad_commit.get("error").get("code").to_str(), "InvalidOptions")
  assert_eq(
    (bad_commit.get("error").get("message").cast() : String).contains(
      "createSession",
    ),
    true,
  )

  // JsxSession handle is decoupled from driver/feasibility methods
  let handle = dummy_closed_session_handle()
  assert_eq(handle.get("createAsyncDriver").type_of(), "undefined")
  assert_eq(handle.get("commitFeasibility").type_of(), "undefined")
  assert_eq(handle.get("render").type_of(), "function")
  assert_eq(handle.get("close").type_of(), "function")
  assert_eq(handle.get("replayCandidate").type_of(), "undefined")

  // createAsyncDriver rejects non-integer baseRevision
  let bad_rev_driver = create_async_driver_js(driver_opts(handle, @js.any("0")))
  assert_eq(bad_rev_driver.get("success").cast(), false)
  assert_eq(bad_rev_driver.get("error").get("code").to_str(), "InvalidOptions")

  // Decoupled createAsyncDriver accepts real session handle
  let created = create_async_driver_js(driver_opts(handle, @js.any(0)))
  assert_eq(created.get("success").cast(), true)
  let driver_handle = created.get("driver")
  assert_eq(driver_handle.get("queueChunk").type_of(), "function")

  // queueChunk rejects missing options instead of defaulting to 0 / ""
  let bad_chunk : @js.Any = driver_handle.call("queueChunk", [@js.object()])
  assert_eq(bad_chunk.get("success").cast(), false)
  assert_eq(bad_chunk.get("error").get("code").to_str(), "InvalidOptions")
  assert_eq(
    (bad_chunk.get("error").get("message").cast() : String).contains(
      "generationId",
    ),
    true,
  )

  // createProvider rejects wrong-type options
  let bad_prov_opts = @js.object()
  bad_prov_opts.set("generationId", @js.any("not-a-number"))
  bad_prov_opts.set("baseRevision", @js.any(0))
  bad_prov_opts.set("sequence", @js.any(0))
  let bad_prov : @js.Any = driver_handle.call("createProvider", [bad_prov_opts])
  assert_eq(bad_prov.get("success").cast(), false)
  assert_eq(bad_prov.get("provider").type_of(), "undefined")
  assert_eq(bad_prov.get("error").get("code").to_str(), "InvalidOptions")
  assert_eq(
    (bad_prov.get("error").get("message").cast() : String).contains("integer"),
    true,
  )

  // driver.restart and provider.resolve/reject validate primitive arguments
  let bad_restart : @js.Any = driver_handle.call("restart", [@js.any("1")])
  assert_eq(bad_restart.get("success").cast(), false)
  assert_eq(bad_restart.get("error").get("code").to_str(), "InvalidOptions")

  let gen_id : Int32 = created.get("generationId").cast()
  let ok_prov_opts = @js.object()
  ok_prov_opts.set("generationId", @js.any(gen_id))
  ok_prov_opts.set("baseRevision", @js.any(0))
  ok_prov_opts.set("sequence", @js.any(0))
  let ok_prov : @js.Any = driver_handle.call("createProvider", [ok_prov_opts])
  assert_eq(ok_prov.get("success").cast(), true)
  let provider = ok_prov.get("provider")
  let bad_resolve : @js.Any = provider.call("resolve", [@js.any(42)])
  assert_eq(bad_resolve.get("success").cast(), false)
  assert_eq(bad_resolve.get("error").get("code").to_str(), "InvalidOptions")
  let bad_reject : @js.Any = provider.call("reject", [
    @js.any("code"),
    @js.any(42),
  ])
  assert_eq(bad_reject.get("success").cast(), false)
  assert_eq(bad_reject.get("error").get("code").to_str(), "InvalidOptions")
  assert_eq(driver_handle.get("start").type_of(), "undefined")
  let abort_res : @js.Any = provider.call("abort", [])
  assert_eq(abort_res.get("success").cast(), true)
  let second_abort : @js.Any = provider.call("abort", [])
  assert_eq(second_abort.get("success").cast(), false)
  assert_eq(second_abort.get("error").get("code").to_str(), "ProviderSettled")
  let settled_resolve : @js.Any = provider.call("resolve", [@js.any("{}")])
  assert_eq(settled_resolve.get("success").cast(), false)
  assert_eq(
    settled_resolve.get("error").get("code").to_str(),
    "ProviderSettled",
  )
  let resolve_cur : @js.Any = driver_handle.call("resolveCurrent", [])
  assert_eq(resolve_cur.get("success").cast(), false)
  assert_eq(resolve_cur.get("error").get("code").to_str(), "NoPendingWait")
  let ok_prov2 : @js.Any = driver_handle.call("createProvider", [ok_prov_opts])
  assert_eq(ok_prov2.get("success").cast(), true)
  let provider2 = ok_prov2.get("provider")
  let _ = driver_handle.call("close", [])
  let closed_resolve_cur : @js.Any = driver_handle.call("resolveCurrent", [])
  assert_eq(closed_resolve_cur.get("success").cast(), false)
  assert_eq(
    closed_resolve_cur.get("error").get("code").to_str(),
    "DriverClosed",
  )
  let closed_prov_resolve : @js.Any = provider2.call("resolve", [@js.any("{}")])
  assert_eq(closed_prov_resolve.get("success").cast(), false)
  assert_eq(
    closed_prov_resolve.get("error").get("code").to_str(),
    "DriverClosed",
  )
}

///|
test "async driver queueChunk/queueFinal/queueFailure reject unknown generationId and closed state" {
  let handle = dummy_closed_session_handle()
  let created = create_async_driver_js(driver_opts(handle, @js.any(0)))
  let driver_handle = created.get("driver")
  let gen_id : Int32 = created.get("generationId").cast()

  // Unknown generationId returns explicit error instead of silent success
  let unknown_chunk_opts = @js.object()
  unknown_chunk_opts.set("generationId", @js.any(gen_id + 999))
  unknown_chunk_opts.set("baseRevision", @js.any(0))
  unknown_chunk_opts.set("sequence", @js.any(0))
  unknown_chunk_opts.set("payload", @js.any("{}"))
  let unknown_chunk : @js.Any = driver_handle.call("queueChunk", [
    unknown_chunk_opts,
  ])
  assert_eq(unknown_chunk.get("success").cast(), false)
  assert_eq(
    unknown_chunk.get("error").get("code").to_str(),
    "GenerationUnavailable",
  )
  assert_eq(
    (unknown_chunk.get("error").get("message").cast() : String),
    "async generation is unavailable",
  )

  let unknown_final_opts = @js.object()
  unknown_final_opts.set("generationId", @js.any(gen_id + 999))
  unknown_final_opts.set("baseRevision", @js.any(0))
  unknown_final_opts.set("sequence", @js.any(1))
  let unknown_final : @js.Any = driver_handle.call("queueFinal", [
    unknown_final_opts,
  ])
  assert_eq(unknown_final.get("success").cast(), false)
  assert_eq(
    unknown_final.get("error").get("code").to_str(),
    "GenerationUnavailable",
  )
  assert_eq(
    (unknown_final.get("error").get("message").cast() : String),
    "async generation is unavailable",
  )

  let unknown_fail_opts = @js.object()
  unknown_fail_opts.set("generationId", @js.any(gen_id + 999))
  unknown_fail_opts.set("baseRevision", @js.any(0))
  unknown_fail_opts.set("sequence", @js.any(2))
  unknown_fail_opts.set("code", @js.any("err"))
  unknown_fail_opts.set("message", @js.any("boom"))
  let unknown_fail : @js.Any = driver_handle.call("queueFailure", [
    unknown_fail_opts,
  ])
  assert_eq(unknown_fail.get("success").cast(), false)
  assert_eq(
    unknown_fail.get("error").get("code").to_str(),
    "GenerationUnavailable",
  )
  assert_eq(
    (unknown_fail.get("error").get("message").cast() : String),
    "async generation is unavailable",
  )

  // Commit against closed session returns unified SessionResult error
  let closed_session_commit : @js.Any = driver_handle.call("commit", [
    @js.object(),
  ])
  assert_eq(closed_session_commit.get("success").cast(), false)
  assert_eq(
    closed_session_commit.get("error").get("code").to_str(),
    "SessionClosed",
  )

  // Close driver, then valid generationId, stats, and commit must fail with unified error envelope
  let _ : @js.Any = driver_handle.call("close", [])
  let closed_chunk_opts = @js.object()
  closed_chunk_opts.set("generationId", @js.any(gen_id))
  closed_chunk_opts.set("baseRevision", @js.any(0))
  closed_chunk_opts.set("sequence", @js.any(0))
  closed_chunk_opts.set("payload", @js.any("{}"))
  let closed_chunk : @js.Any = driver_handle.call("queueChunk", [
    closed_chunk_opts,
  ])
  assert_eq(closed_chunk.get("success").cast(), false)
  assert_eq(closed_chunk.get("error").get("code").to_str(), "DriverClosed")
  assert_eq(
    (closed_chunk.get("error").get("message").cast() : String),
    "async driver is closed",
  )
  let closed_stats : @js.Any = driver_handle.call("stats", [])
  assert_eq(closed_stats.get("success").cast(), false)
  assert_eq(closed_stats.get("error").get("code").to_str(), "DriverClosed")
  let closed_commit : @js.Any = driver_handle.call("commit", [@js.object()])
  assert_eq(closed_commit.get("success").cast(), false)
  assert_eq(closed_commit.get("error").get("code").to_str(), "DriverClosed")
}
