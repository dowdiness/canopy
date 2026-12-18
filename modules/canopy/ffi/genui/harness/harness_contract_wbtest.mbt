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
  #|  const roots = {
  #|    "session-root-a": makeNode("root"),
  #|    "session-root-b": makeNode("root"),
  #|  };
  #|  const testDocument = {
  #|    getElementById(id) { return roots[id] || null; },
  #|    createElement(tag) { return makeNode(tag); },
  #|    createTextNode(text) { return makeNode("#text", text); },
  #|  };
  #|  testDocument.__canopySessionState = state;
  #|  globalThis.document = testDocument;
  #|}

///|
fn dummy_disposed_session_handle() -> @js.Any {
  install_session_test_document()
  let created = @jsx_ffi.create_session("<div>initial</div>", "session-root-a")
  let handle = created.get("session")
  let _ = handle.call("dispose", [])
  handle
}

///|
test "strict JS boundary validation rejects missing/wrong-type options and invalid session handles" {
  // evaluateFeasibility with non-object / missing options
  let eval_bad = evaluate_feasibility(@js.any("not-an-object"))
  assert_eq(eval_bad.get("success").cast(), false)
  assert_eq((eval_bad.get("classification").cast() : String), "invalid_options")
  assert_eq(
    (eval_bad.get("message").cast() : String).contains("must be a plain object"),
    true,
  )

  let eval_missing = evaluate_feasibility(@js.object())
  assert_eq(eval_missing.get("success").cast(), false)
  assert_eq(
    (eval_missing.get("classification").cast() : String),
    "invalid_options",
  )
  assert_eq(
    (eval_missing.get("message").cast() : String).contains("rawCandidate"),
    true,
  )

  // createAsyncDriver rejects fake session handle
  let fake_driver = create_async_driver_js(@js.object(), 0)
  assert_eq(fake_driver.get("success").cast(), false)
  assert_eq(
    (fake_driver.get("error").cast() : String).contains("createSession"),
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
  assert_eq(
    (bad_commit.get("message").cast() : String).contains("createSession"),
    true,
  )

  // JsxSession handle is decoupled from driver/feasibility methods
  let handle = dummy_disposed_session_handle()
  assert_eq(handle.get("createAsyncDriver").type_of(), "undefined")
  assert_eq(handle.get("commitFeasibility").type_of(), "undefined")
  assert_eq(handle.get("render").type_of(), "function")
  assert_eq(handle.get("dispose").type_of(), "function")
  assert_eq(handle.get("replayCandidate").type_of(), "undefined")

  // Decoupled createAsyncDriver accepts real session handle
  let created = create_async_driver_js(handle, 0)
  assert_eq(created.get("success").cast(), true)
  let driver_handle = created.get("driver")
  assert_eq(driver_handle.get("queueChunk").type_of(), "function")

  // queueChunk rejects missing options instead of defaulting to 0 / ""
  let bad_chunk : @js.Any = driver_handle.call("queueChunk", [@js.object()])
  assert_eq(bad_chunk.get("success").cast(), false)
  assert_eq(
    (bad_chunk.get("error").cast() : String).contains("generationId"),
    true,
  )

  // createProvider rejects wrong-type options
  let bad_prov_opts = @js.object()
  bad_prov_opts.set("generationId", @js.any("not-a-number"))
  bad_prov_opts.set("baseRevision", @js.any(0))
  bad_prov_opts.set("sequence", @js.any(0))
  let bad_prov : @js.Any = driver_handle.call("createProvider", [bad_prov_opts])
  assert_eq(bad_prov.get("success").cast(), false)
  assert_eq((bad_prov.get("error").cast() : String).contains("integer"), true)
}

///|
test "async driver queueChunk/queueFinal/queueFailure reject unknown generationId and disposed state" {
  let handle = dummy_disposed_session_handle()
  let created = create_async_driver_js(handle, 0)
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
    (unknown_chunk.get("error").cast() : String),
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
    (unknown_final.get("error").cast() : String),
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
    (unknown_fail.get("error").cast() : String),
    "async generation is unavailable",
  )

  // Dispose driver, then valid generationId must also fail explicitly
  let _ : @js.Any = driver_handle.call("dispose", [])
  let disposed_chunk_opts = @js.object()
  disposed_chunk_opts.set("generationId", @js.any(gen_id))
  disposed_chunk_opts.set("baseRevision", @js.any(0))
  disposed_chunk_opts.set("sequence", @js.any(0))
  disposed_chunk_opts.set("payload", @js.any("{}"))
  let disposed_chunk : @js.Any = driver_handle.call("queueChunk", [
    disposed_chunk_opts,
  ])
  assert_eq(disposed_chunk.get("success").cast(), false)
  assert_eq(
    (disposed_chunk.get("error").cast() : String),
    "async driver is disposed",
  )
}
