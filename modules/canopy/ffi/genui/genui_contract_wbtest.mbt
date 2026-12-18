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
extern "js" fn session_test_root_attribute(
  root_id : String,
  name : String,
) -> String =
  #|(rootId, name) => document.getElementById(rootId).children[0]?.attrs[name] ?? ""

///|
extern "js" fn session_test_nested_texts(root_id : String) -> String =
  #|(rootId) => document.getElementById(rootId).children[0].children.map(child => child.children[0]?.textContent ?? child.textContent).join("|")

///|
fn genui_test_create_session(
  source : String,
  root_id : String,
) -> (SessionBridge, @js.Any) {
  let created = @jsx_ffi.create_session(source, root_id)
  let handle = created.get("session")
  let bridge = extract_session_bridge(handle) catch {
    _ => abort("expected valid session bridge")
  }
  (bridge, created.get("result"))
}

///|
fn dispose_session(_bridge : SessionBridge) -> Unit {
  // No-op in cross-bundle tests; mock DOM is reinstalled per test.
  ()
}

///|
fn session_test_empty_capabilities_json() -> String {
  "{\"bindings\":[],\"filterOperators\":[],\"aggregations\":[]}"
}

///|
fn session_test_replay_result(
  session : SessionBridge,
  base_revision : Int32,
  candidate : String,
  capabilities : String,
) -> @js.Any {
  let caps_json = @json.parse(capabilities) catch { _ => Json::null() }
  replay_candidate(session, base_revision, [candidate], caps_json)
}

///|
fn session_test_validating_lifecycle(
  revision : @cognition_genui.GenerativeUiRevision,
) -> (
  @cognition_genui.GenerativeUiLifecycle,
  @cognition_genui.GenerativeUiGenerationId,
) {
  let lifecycle = @cognition_genui.GenerativeUiLifecycle::GenerativeUiLifecycle()
  let generation_id = match
    lifecycle.dispatch(
      @cognition_genui.GenerativeUiEvent::Start(base_revision=revision),
    ) {
    @cognition_genui.GenerativeUiTransition::Started(generation_id~) =>
      generation_id
    _ => abort("expected Started")
  }
  let _ = lifecycle.dispatch(
    @cognition_genui.GenerativeUiEvent::Input(
      @cognition_genui.GenerativeUiInput::finalize(
        generation_id~,
        base_revision=revision,
        sequence=0,
      ),
    ),
  )
  (lifecycle, generation_id)
}

///|
fn session_test_text_candidate(
  texts : Array[String],
) -> @cognition_genui.GenerativeUiCandidate {
  let capabilities = @cognition_genui.GenerativeUiHostCapabilities::GenerativeUiHostCapabilities(
    bindings=[],
    filter_operators=[],
    aggregations=[],
  )
  let raw = @cognition_genui.GenerativeUiRawNode::Component(
    name="stack",
    attributes=[],
    children=texts.map(value => {
      @cognition_genui.GenerativeUiRawNode::Text(value~)
    }),
  )
  match @cognition_genui.GenerativeUiCandidate::validate(raw~, capabilities~) {
    Ok(candidate) => candidate
    Err(_) => abort("text candidate fixture must validate")
  }
}

///|
fn dummy_disposed_session_handle() -> @js.Any {
  install_session_test_document()
  let created = @jsx_ffi.create_session("<div>initial</div>", "session-root-a")
  let handle = created.get("session")
  let _ = handle.call("dispose", [])
  handle
}

///|
test "replay candidate adapter validates and commits through the JSX session" {
  install_session_test_document()
  let (handle, _) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let candidate_prefix = "{\"type\":\"component\",\"name\":\"stack\",\"attributes\":[],\"children\":["
  let candidate_suffix = "{\"type\":\"component\",\"name\":\"text\",\"attributes\":[{\"name\":\"value\",\"value\":\"Orders\"}],\"children\":[]}]}"
  let capabilities = "{\"bindings\":[],\"filterOperators\":[],\"aggregations\":[]}"
  let result = replay_candidate(
    handle,
    1,
    [candidate_prefix, candidate_suffix],
    wbtest_parse_json(capabilities),
  )
  assert_true(result.get("success").cast())
  assert_eq(result.get("revision").cast(), 2)
  assert_eq(
    session_test_root_attribute("session-root-a", "data-genui-kind"),
    "stack",
  )
  dispose_session(handle)
}

///|
test "replay decode and validation errors keep precedence and payloads" {
  install_session_test_document()
  let (handle, created_result) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let created = {
    let o = @js.object()
    o.set("success", created_result.get("success"))
    o.set("result", created_result)
    o
  }
  let committed_ids = created.get("result").get("mountedIds")
  let invalid_capabilities = "{\"bindings\":\"nope\",\"filterOperators\":[],\"aggregations\":[]}"

  let malformed_candidate = session_test_replay_result(
    handle, 1, "{\"type\":\"component\",\"name\":\"stack\",\"attributes\":[],\"children\":[{\"type\":\"text\"}]}",
    invalid_capabilities,
  )
  assert_false(malformed_candidate.get("success").cast())
  assert_eq(
    malformed_candidate.get("error").get("code").to_str(),
    "CandidateDecodeError",
  )
  assert_eq(
    malformed_candidate.get("error").get("message").to_str(),
    "text node value is missing or invalid",
  )
  assert_eq(malformed_candidate.get("revision").cast(), 1)
  assert_eq(
    malformed_candidate.get("mountedIds").stringify(),
    committed_ids.stringify(),
  )

  let invalid_capability_result = session_test_replay_result(
    handle, 1, "{\"type\":\"raw_html\",\"value\":\"<b>unsafe</b>\"}", invalid_capabilities,
  )
  assert_false(invalid_capability_result.get("success").cast())
  assert_eq(
    invalid_capability_result.get("error").get("code").to_str(),
    "CapabilityDecodeError",
  )
  assert_eq(
    invalid_capability_result.get("error").get("message").to_str(),
    "capability bindings are missing or invalid",
  )
  assert_eq(invalid_capability_result.get("revision").cast(), 1)
  assert_eq(
    invalid_capability_result.get("mountedIds").stringify(),
    committed_ids.stringify(),
  )
  assert_eq(
    invalid_capability_result.get("diagnostics").get("length").cast(),
    0,
  )
  assert_eq(session_test_nested_texts("session-root-a"), "initial")
  dispose_session(handle)
}

///|
test "replay semantic validation rejects unsafe nodes before dry run" {
  install_session_test_document()
  let (handle, created_result) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let created = {
    let o = @js.object()
    o.set("success", created_result.get("success"))
    o.set("result", created_result)
    o
  }
  let committed_ids = created.get("result").get("mountedIds")
  let capabilities = session_test_empty_capabilities_json()
  let cases = [
    (
      "{\"type\":\"raw_html\",\"value\":\"<b>unsafe</b>\"}", "root: raw HTML is not allowed",
    ),
    (
      "{\"type\":\"expression\",\"value\":\"danger\"}", "root: expressions are not allowed",
    ),
    (
      "{\"type\":\"component\",\"name\":\"stack\",\"attributes\":[],\"children\":[{\"type\":\"component\",\"name\":\"table\",\"attributes\":[{\"name\":\"data\",\"value\":\"orders\"}],\"children\":[]}]}",
      "root.children[0]: data binding is not available",
    ),
  ]
  for item in cases {
    let (candidate, diagnostic) = item
    let result = session_test_replay_result(handle, 1, candidate, capabilities)
    assert_false(result.get("success").cast())
    assert_eq(
      result.get("error").get("code").to_str(),
      "CandidateValidationError",
    )
    assert_eq(result.get("error").get("message").to_str(), "candidate rejected")
    assert_eq(result.get("diagnostics").at(0).to_str(), diagnostic)
    assert_eq(result.get("revision").cast(), 1)
    assert_eq(result.get("mountedIds").stringify(), committed_ids.stringify())
    assert_eq(session_test_nested_texts("session-root-a"), "initial")
  }
  dispose_session(handle)
}

///|
test "validated replay transaction accepts an opaque candidate without JSON decode" {
  install_session_test_document()
  let (handle, _) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let revision = @cognition_genui.GenerativeUiRevision::GenerativeUiRevision(1)
  let (lifecycle, generation_id) = session_test_validating_lifecycle(revision)
  let result = commit_validated_candidate_transaction(
    handle,
    revision,
    lifecycle,
    generation_id,
    session_test_text_candidate(["safe"]),
  ).to_js()
  assert_true(result.get("success").cast())
  assert_eq(result.get("revision").cast(), 2)
  assert_eq(session_test_nested_texts("session-root-a"), "safe")
  assert_true(
    lifecycle.phase() == @cognition_genui.GenerativeUiPhase::Committed,
  )
  assert_true(
    lifecycle.committed_revision() ==
    Some(@cognition_genui.GenerativeUiRevision::GenerativeUiRevision(2)),
  )
  dispose_session(handle)
}

///|
test "validated replay transaction preserves stale fields" {
  install_session_test_document()
  let (stale_handle, stale_created_result) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let stale_created = {
    let o = @js.object()
    o.set("success", stale_created_result.get("success"))
    o.set("result", stale_created_result)
    o
  }
  let committed_ids = stale_created.get("result").get("mountedIds")
  let stale_revision = @cognition_genui.GenerativeUiRevision::GenerativeUiRevision(
    0,
  )
  let (stale_lifecycle, stale_generation_id) = session_test_validating_lifecycle(
    stale_revision,
  )
  let stale_result = commit_validated_candidate_transaction(
    stale_handle,
    stale_revision,
    stale_lifecycle,
    stale_generation_id,
    session_test_text_candidate(["stale"]),
  ).to_js()
  assert_false(stale_result.get("success").cast())
  assert_eq(stale_result.get("revision").cast(), 1)
  assert_eq(
    stale_result.get("mountedIds").stringify(),
    committed_ids.stringify(),
  )
  assert_eq(
    stale_result.get("error").get("code").to_str(),
    "BaseRevisionMismatch",
  )
  assert_eq(
    stale_result.get("error").get("message").to_str(),
    "candidate base revision is stale",
  )
  assert_true(
    stale_lifecycle.phase() == @cognition_genui.GenerativeUiPhase::Rejected,
  )
  assert_eq(session_test_nested_texts("session-root-a"), "initial")
  dispose_session(stale_handle)
}

///|
test "replay candidate adapter rejects a stale session revision before commit" {
  install_session_test_document()
  let (handle, created_result) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let created = {
    let o = @js.object()
    o.set("success", created_result.get("success"))
    o.set("result", created_result)
    o
  }
  let committed_ids = created.get("result").get("mountedIds")
  let candidate = "{\"type\":\"component\",\"name\":\"stack\",\"attributes\":[],\"children\":[{\"type\":\"component\",\"name\":\"text\",\"attributes\":[{\"name\":\"value\",\"value\":\"Orders\"}],\"children\":[]}]}"
  let capabilities = "{\"bindings\":[],\"filterOperators\":[],\"aggregations\":[]}"
  let result = replay_candidate(
    handle,
    0,
    [candidate],
    wbtest_parse_json(capabilities),
  )
  assert_false(result.get("success").cast())
  assert_eq(result.get("error").get("code").to_str(), "BaseRevisionMismatch")
  assert_eq(result.get("revision").cast(), 1)
  assert_eq(result.get("mountedIds").stringify(), committed_ids.stringify())
  assert_eq(session_test_nested_texts("session-root-a"), "initial")
  dispose_session(handle)
}

///|
test "replay candidate adapter commits JSX-significant text exactly" {
  install_session_test_document()
  let (handle, _) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let candidate = "{\"type\":\"component\",\"name\":\"stack\",\"attributes\":[],\"children\":[{\"type\":\"component\",\"name\":\"text\",\"attributes\":[{\"name\":\"value\",\"value\":\"unsafe <tag>\"}],\"children\":[]}]}"
  let capabilities = "{\"bindings\":[],\"filterOperators\":[],\"aggregations\":[]}"
  let result = replay_candidate(
    handle,
    1,
    [candidate],
    wbtest_parse_json(capabilities),
  )
  assert_true(result.get("success").cast())
  assert_eq(result.get("revision").cast(), 2)
  assert_eq(session_test_nested_texts("session-root-a"), "unsafe <tag>")
  dispose_session(handle)
}

///|
test "replay candidate adapter rejects excessive empty chunks before splitting" {
  install_session_test_document()
  let (handle, _) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let excessive_chunks = Array::make(
    @cognition_genui.GENERATIVE_UI_MAX_CHUNKS + 1,
    "",
  )
  let capabilities = "{\"bindings\":[],\"filterOperators\":[],\"aggregations\":[]}"
  let result = replay_candidate(
    handle,
    1,
    excessive_chunks,
    wbtest_parse_json(capabilities),
  )
  assert_false(result.get("success").cast())
  assert_eq(result.get("error").get("code").to_str(), "InputRejected")
  assert_eq(result.get("revision").cast(), 1)
  assert_eq(session_test_nested_texts("session-root-a"), "initial")
  dispose_session(handle)
}

///|
test "replay candidate adapter decodes typed JSON errors without committing" {
  install_session_test_document()
  let (handle, created_result) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let created = {
    let o = @js.object()
    o.set("success", created_result.get("success"))
    o.set("result", created_result)
    o
  }
  let committed_ids = created.get("result").get("mountedIds")
  let malformed_candidate = "{\"type\":\"component\",\"name\":\"stack\",\"attributes\":[],\"children\":[{\"type\":\"text\"}]}"
  let capabilities = "{\"bindings\":[],\"filterOperators\":[],\"aggregations\":[]}"
  let result = replay_candidate(
    handle,
    1,
    [malformed_candidate],
    wbtest_parse_json(capabilities),
  )
  assert_false(result.get("success").cast())
  assert_eq(result.get("error").get("code").to_str(), "CandidateDecodeError")
  assert_eq(result.get("revision").cast(), 1)
  assert_eq(result.get("mountedIds").stringify(), committed_ids.stringify())
  assert_eq(session_test_nested_texts("session-root-a"), "initial")
  dispose_session(handle)
}

///|
test "replay candidate adapter rejects too-deep JSON before typed recursion" {
  install_session_test_document()
  let (handle, _) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let depth = @cognition_genui.GENERATIVE_UI_MAX_DEPTH + 1
  let prefix = String::repeat(
    "{\"type\":\"component\",\"name\":\"stack\",\"attributes\":[],\"children\":[",
    depth,
  )
  let suffix = String::repeat("]}", depth)
  let candidate = prefix + "{\"type\":\"text\",\"value\":\"leaf\"}" + suffix
  let capabilities = "{\"bindings\":[],\"filterOperators\":[],\"aggregations\":[]}"
  let result = replay_candidate(
    handle,
    1,
    [candidate],
    wbtest_parse_json(capabilities),
  )
  assert_false(result.get("success").cast())
  assert_eq(result.get("error").get("code").to_str(), "CandidateDecodeError")
  assert_eq(result.get("revision").cast(), 1)
  assert_eq(session_test_nested_texts("session-root-a"), "initial")
  dispose_session(handle)
}

///|
test "replay candidate adapter rejects children attached to a leaf" {
  install_session_test_document()
  let (handle, _) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let depth = @cognition_genui.GENERATIVE_UI_MAX_DEPTH + 1
  let prefix = String::repeat(
    "{\"type\":\"component\",\"name\":\"stack\",\"attributes\":[],\"children\":[",
    depth,
  )
  let suffix = String::repeat("]}", depth)
  let nested_children = prefix +
    "{\"type\":\"text\",\"value\":\"nested\"}" +
    suffix
  let candidate = "{\"type\":\"text\",\"value\":\"leaf\",\"children\":[" +
    nested_children +
    "]}"
  let capabilities = "{\"bindings\":[],\"filterOperators\":[],\"aggregations\":[]}"
  let result = replay_candidate(
    handle,
    1,
    [candidate],
    wbtest_parse_json(capabilities),
  )
  assert_false(result.get("success").cast())
  assert_eq(result.get("error").get("code").to_str(), "CandidateDecodeError")
  assert_eq(result.get("revision").cast(), 1)
  assert_eq(session_test_nested_texts("session-root-a"), "initial")
  dispose_session(handle)
}

///|
test "replay candidate adapter treats optional JSON null as absent" {
  install_session_test_document()
  let (handle, _) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let candidate = "{\"type\":\"component\",\"name\":\"stack\",\"attributes\":[],\"children\":[{\"type\":\"text\",\"value\":\"leaf\",\"name\":null,\"attributes\":null,\"children\":null}]}"
  let capabilities = "{\"bindings\":[],\"filterOperators\":[],\"aggregations\":[]}"
  let result = replay_candidate(
    handle,
    1,
    [candidate],
    wbtest_parse_json(capabilities),
  )
  assert_true(result.get("success").cast())
  assert_eq(result.get("revision").cast(), 2)
  assert_eq(session_test_nested_texts("session-root-a"), "leaf")
  dispose_session(handle)
}

///|
test "replay candidate adapter bounds leaf attributes" {
  install_session_test_document()
  let (handle, _) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let attribute = "{\"name\":\"field\",\"value\":\"x\"}"
  let attributes = String::repeat(
      attribute + ",",
      @cognition_genui.GENERATIVE_UI_MAX_ATTRIBUTES,
    ) +
    attribute
  let candidate = "{\"type\":\"text\",\"value\":\"leaf\",\"attributes\":[" +
    attributes +
    "]}"
  let capabilities = "{\"bindings\":[],\"filterOperators\":[],\"aggregations\":[]}"
  let result = replay_candidate(
    handle,
    1,
    [candidate],
    wbtest_parse_json(capabilities),
  )
  assert_false(result.get("success").cast())
  assert_eq(result.get("error").get("code").to_str(), "CandidateDecodeError")
  assert_eq(result.get("revision").cast(), 1)
  assert_eq(session_test_nested_texts("session-root-a"), "initial")
  dispose_session(handle)
}

///|
test "replay candidate adapter bounds capabilities JSON before decoding" {
  install_session_test_document()
  let (handle, _) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let oversized_bindings : Array[Json] = Array::makei(
    GENUI_MAX_CAPABILITY_BINDINGS + 1,
    i => {
      Json::object({
        "name": Json::string("b" + i.to_string()),
        "fields": Json::array([Json::string("id")]),
        "selectionKeys": Json::array([Json::string("id")]),
      })
    },
  )
  let capabilities = Json::object({
    "bindings": Json::array(oversized_bindings),
    "filterOperators": Json::array([Json::string("eq")]),
    "aggregations": Json::array([Json::string("count")]),
  }).stringify()
  let candidate = "{\"type\":\"component\",\"name\":\"stack\",\"attributes\":[],\"children\":[]}"
  let result = replay_candidate(
    handle,
    1,
    [candidate],
    wbtest_parse_json(capabilities),
  )
  assert_false(result.get("success").cast())
  assert_eq(result.get("error").get("code").to_str(), "CapabilityDecodeError")
  assert_eq(result.get("revision").cast(), 1)
  assert_eq(
    session_test_root_attribute("session-root-a", "data-genui-kind"),
    "",
  )
  dispose_session(handle)
}

///|
test "replay candidate adapter rejects disposed and stale sessions before decoding" {
  install_session_test_document()
  let disposed_session = dummy_async_test_session()
  let invalid = replay_candidate(disposed_session, 1, ["not-json"], "not-json")
  assert_false(invalid.get("success").cast())
  assert_eq(invalid.get("error").get("code").to_str(), "DisposedSession")
  assert_eq(invalid.get("revision").cast(), 0)

  let (handle, _) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let stale = replay_candidate(handle, 0, ["not-json"], "not-json")
  assert_false(stale.get("success").cast())
  assert_eq(stale.get("error").get("code").to_str(), "BaseRevisionMismatch")
  assert_eq(stale.get("revision").cast(), 1)
  assert_eq(session_test_nested_texts("session-root-a"), "initial")
  dispose_session(handle)
}

///|
test "replay candidate adapter bounds capability arrays and strings" {
  install_session_test_document()
  let (handle, _) = genui_test_create_session(
    "<div>initial</div>", "session-root-a",
  )
  let candidate = "{\"type\":\"component\",\"name\":\"stack\",\"attributes\":[],\"children\":[]}"
  let binding = "{\"name\":\"orders\",\"fields\":[],\"selectionKeys\":[]}"
  let oversized_bindings = String::repeat(
      binding + ",",
      GENUI_MAX_CAPABILITY_BINDINGS,
    ) +
    binding
  let fields = String::repeat("\"field\",", GENUI_MAX_CAPABILITY_FIELDS) +
    "\"field\""
  let binding_with_oversized_fields = "{\"name\":\"orders\",\"fields\":[" +
    fields +
    "],\"selectionKeys\":[]}"
  let selection_keys = String::repeat(
      "\"id\",",
      GENUI_MAX_CAPABILITY_SELECTION_KEYS,
    ) +
    "\"id\""
  let binding_with_oversized_selection_keys = "{\"name\":\"orders\",\"fields\":[],\"selectionKeys\":[" +
    selection_keys +
    "]}"
  let operators = String::repeat(
      "\"contains\",",
      GENUI_MAX_CAPABILITY_OPERATORS,
    ) +
    "\"contains\""
  let aggregations = String::repeat(
      "\"sum\",",
      GENUI_MAX_CAPABILITY_AGGREGATIONS,
    ) +
    "\"sum\""
  let long_name = String::repeat(
    "x",
    @cognition_genui.GENERATIVE_UI_MAX_STRING_LENGTH + 1,
  )
  let binding_with_long_name = "{\"name\":\"" +
    long_name +
    "\",\"fields\":[],\"selectionKeys\":[]}"
  let capability_cases = [
    "{\"bindings\":[" +
    oversized_bindings +
    "],\"filterOperators\":[],\"aggregations\":[]}",
    "{\"bindings\":[" +
    binding_with_oversized_fields +
    "],\"filterOperators\":[],\"aggregations\":[]}",
    "{\"bindings\":[" +
    binding_with_oversized_selection_keys +
    "],\"filterOperators\":[],\"aggregations\":[]}",
    "{\"bindings\":[],\"filterOperators\":[" +
    operators +
    "],\"aggregations\":[]}",
    "{\"bindings\":[],\"filterOperators\":[],\"aggregations\":[" +
    aggregations +
    "]}",
    "{\"bindings\":[" +
    binding_with_long_name +
    "],\"filterOperators\":[],\"aggregations\":[]}",
  ]
  for capabilities in capability_cases {
    let result = replay_candidate(
      handle,
      1,
      [candidate],
      wbtest_parse_json(capabilities),
    )
    assert_false(result.get("success").cast())
    assert_eq(result.get("error").get("code").to_str(), "CapabilityDecodeError")
    assert_eq(result.get("revision").cast(), 1)
  }
  assert_eq(
    session_test_root_attribute("session-root-a", "data-genui-kind"),
    "",
  )
  dispose_session(handle)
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

  // replayCandidate rejects missing session / baseRevision
  let bad_replay_opts = @js.object()
  bad_replay_opts.set("session", handle)
  let bad_replay : @js.Any = replay_candidate_js(bad_replay_opts)
  assert_eq(bad_replay.get("success").cast(), false)
  assert_eq(
    (bad_replay.get("error").get("message").cast() : String).contains(
      "baseRevision",
    ),
    true,
  )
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
