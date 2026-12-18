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
extern "js" fn session_test_child_tag(
  root_id : String,
  index : Int32,
) -> String =
  #|(rootId, i) => document.getElementById(rootId).children[0]?.children[i]?.tag ?? ""

///|
extern "js" fn session_test_root_attribute(
  root_id : String,
  name : String,
) -> String =
  #|(rootId, name) => document.getElementById(rootId).children[0]?.attrs[name] ?? ""

///|
extern "js" fn session_test_nested_attribute(
  root_id : String,
  index : Int32,
  name : String,
) -> String =
  #|(rootId, index, name) => document.getElementById(rootId).children[0]?.children[index]?.attrs[name] ?? ""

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
fn session_test_create(
  source : String,
  root_id : String,
) -> (JsxSession, @js.Any) {
  let (session_opt, result) = create_session_raw(source, root_id)
  (session_opt.unwrap(), result.to_js())
}

///|
fn session_test_live(session : JsxSession) -> LiveSession {
  match session.state {
    Live(live) => live
    Disposed => abort("expected live session")
  }
}

///|
test "JSX sessions own distinct stable source identities" {
  let session_a = new_live_session("<div />", "same-root")
  let session_b = new_live_session("<div />", "same-root")
  let source_a = session_a.parser.source_id()
  inspect(source_a == session_b.parser.source_id(), content="false")
  session_a.parser.set_source("<span />")
  inspect(session_a.parser.source_id() == source_a, content="true")
  dispose_live_session(session_a)
  dispose_live_session(session_b)
}

///|
test "render result uses the versioned envelope and string mounted ids" {
  let json = JsxSessionResult::ok(7, [3, 21], ["recoverable JSX diagnostic"]).to_js()
  assert_true(json.get("success").cast())
  assert_eq(json.get("revision").cast(), 7)
  let mounted = json.get("mountedIds")
  assert_eq(mounted.at(0).to_str(), "3")
  assert_eq(mounted.at(1).to_str(), "21")
  assert_eq(
    json.get("diagnostics").at(0).to_str(),
    "recoverable JSX diagnostic",
  )
  assert_true(json.get("error").is_nullish())
  assert_true(session_test_has_own_key(json, "error"))
}

///|
test "render result exposes structured errors" {
  let json = JsxSessionResult::err(
    2,
    [5],
    [],
    "DisposedSession",
    "session handle has been disposed",
  ).to_js()
  assert_false(json.get("success").cast())
  assert_eq(json.get("revision").cast(), 2)
  assert_eq(json.get("mountedIds").at(0).to_str(), "5")
  let error = json.get("error")
  assert_eq(error.get("code").to_str(), "DisposedSession")
  assert_eq(error.get("message").to_str(), "session handle has been disposed")
}

///|
test "failed initial DOM render does not publish a usable session" {
  let json = create_session("<div>hello</div>", "missing-jsx-session-root")
  assert_false(json.get("success").cast())
  assert_true(json.get("session").is_nullish())
  let render = json.get("result")
  assert_false(render.get("success").cast())
  assert_eq(render.get("revision").cast(), 0)
  assert_eq(render.get("mountedIds").get("length").cast(), 0)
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
test "live session commits revisions, preserves ids, and disposes idempotently" {
  install_session_test_document()
  let (handle, created_result) = session_test_create(
    "<div>one</div>", "session-root-a",
  )
  assert_true(created_result.get("success").cast())
  let created = {
    let o = @js.object()
    o.set("success", created_result.get("success"))
    o.set("result", created_result)
    o
  }
  let first = created.get("result")
  assert_eq(first.get("revision").cast(), 1)
  let first_id : String = first.get("mountedIds").at(0).cast()
  assert_eq(session_test_root_child_count("session-root-a"), 1)

  let second = render_session(handle, "<div>two</div>")
  assert_true(second.get("success").cast())
  assert_eq(second.get("revision").cast(), 2)
  assert_eq(second.get("mountedIds").at(0).cast(), first_id)

  dispose_session(handle)
  dispose_session(handle)
  assert_eq(session_test_root_child_count("session-root-a"), 0)
  let disposed = render_session(handle, "<div>three</div>")
  assert_false(disposed.get("success").cast())
  assert_eq(disposed.get("error").get("code").to_str(), "DisposedSession")
}

///|
test "live session publishes the complete mounted ID baseline" {
  install_session_test_document()
  let (handle, created_result) = session_test_create(
    "<div><span>one</span><i>two</i></div>", "session-root-a",
  )
  let created = {
    let o = @js.object()
    o.set("success", created_result.get("success"))
    o.set("result", created_result)
    o
  }
  assert_eq(created.get("result").get("mountedIds").get("length").cast(), 5)

  let second = render_session(handle, "<div><span>ONE</span><i>two</i></div>")
  assert_true(second.get("success").cast())
  assert_eq(second.get("mountedIds").get("length").cast(), 5)

  let third = render_session(handle, "<div><span>ONE</span><i>TWO</i></div>")
  assert_true(third.get("success").cast())
  assert_eq(third.get("mountedIds").get("length").cast(), 5)
  dispose_session(handle)
}

///|
test "live sessions isolate DOM ownership" {
  install_session_test_document()
  let (handle_a, _) = session_test_create("<div>a</div>", "session-root-a")
  let (handle_b, _) = session_test_create("<div>b</div>", "session-root-b")
  assert_eq(session_test_root_child_count("session-root-a"), 1)
  assert_eq(session_test_root_child_count("session-root-b"), 1)
  dispose_session(handle_a)
  assert_eq(session_test_root_child_count("session-root-a"), 0)
  assert_eq(session_test_root_child_count("session-root-b"), 1)
  let b_update = render_session(handle_b, "<div>bb</div>")
  assert_true(b_update.get("success").cast())
  dispose_session(handle_b)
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
  dispose_session(handle)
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
  dispose_session(handle)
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
  dispose_session(handle)
}

///|
test "DOM failure keeps the committed revision and next success repairs dirty state" {
  install_session_test_document()
  let (handle, created_result) = session_test_create(
    "<div>one</div>", "session-root-a",
  )
  let committed_id : String = created_result.get("mountedIds").at(0).cast()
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
  dispose_session(handle)
}

///|
fn session_test_candidate() -> @genui.GenerativeUiCandidate {
  let capabilities = @genui.GenerativeUiHostCapabilities::GenerativeUiHostCapabilities(
    bindings=[
      @genui.GenerativeUiBindingCapabilities::GenerativeUiBindingCapabilities(
        name="orders",
        fields=["name", "amount"],
        selection_keys=["id"],
      ),
    ],
    filter_operators=[@genui.GenerativeUiFilterOperator::Contains],
    aggregations=[@genui.GenerativeUiAggregation::Count],
  )
  let raw = @genui.GenerativeUiRawNode::Component(name="stack", attributes=[], children=[
    @genui.GenerativeUiRawNode::Component(
      name="text",
      attributes=[
        @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
          name="value",
          value="Orders",
        ),
      ],
      children=[],
    ),
    @genui.GenerativeUiRawNode::Component(
      name="table",
      attributes=[
        @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
          name="data",
          value="orders",
        ),
        @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
          name="selection",
          value="id",
        ),
      ],
      children=[
        @genui.GenerativeUiRawNode::Component(
          name="column",
          attributes=[
            @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
              name="field",
              value="name",
            ),
            @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
              name="label",
              value="Name",
            ),
          ],
          children=[],
        ),
        @genui.GenerativeUiRawNode::Component(
          name="filter",
          attributes=[
            @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
              name="field",
              value="name",
            ),
            @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
              name="operator",
              value="contains",
            ),
          ],
          children=[],
        ),
        @genui.GenerativeUiRawNode::Component(
          name="summary",
          attributes=[
            @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
              name="field",
              value="amount",
            ),
            @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
              name="aggregation",
              value="count",
            ),
          ],
          children=[],
        ),
      ],
    ),
  ])
  match @genui.GenerativeUiCandidate::validate(raw~, capabilities~) {
    Ok(candidate) => candidate
    Err(_) => abort("candidate fixture must validate")
  }
}

///|
fn session_test_text_candidate(
  values : Array[String],
) -> @genui.GenerativeUiCandidate {
  let capabilities = @genui.GenerativeUiHostCapabilities::GenerativeUiHostCapabilities(
    bindings=[],
    filter_operators=[],
    aggregations=[],
  )
  let raw = @genui.GenerativeUiRawNode::Component(
    name="stack",
    attributes=[],
    children=values.map(value => {
      @genui.GenerativeUiRawNode::Component(
        name="text",
        attributes=[
          @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
            name="value",
            value~,
          ),
        ],
        children=[],
      )
    }),
  )
  match @genui.GenerativeUiCandidate::validate(raw~, capabilities~) {
    Ok(candidate) => candidate
    Err(_) => abort("text candidate fixture must validate")
  }
}

///|
fn session_test_validating_lifecycle(
  base_revision : @genui.GenerativeUiRevision,
) -> (@genui.GenerativeUiLifecycle, @genui.GenerativeUiGenerationId) {
  let lifecycle = @genui.GenerativeUiLifecycle::GenerativeUiLifecycle()
  let generation_id = match
    lifecycle.dispatch(@genui.GenerativeUiEvent::Start(base_revision~)) {
    @genui.GenerativeUiTransition::Started(generation_id~) => generation_id
    _ => abort("lifecycle fixture must start")
  }
  let finalized = lifecycle.dispatch(
    @genui.GenerativeUiEvent::Input(
      @genui.GenerativeUiInput::finalize(
        generation_id~,
        base_revision~,
        sequence=0,
      ),
    ),
  )
  guard finalized is @genui.GenerativeUiTransition::Finalized else {
    abort("lifecycle fixture must finalize")
  }
  (lifecycle, generation_id)
}

///|
fn session_test_empty_capabilities_json() -> String {
  "{\"bindings\":[],\"filterOperators\":[],\"aggregations\":[]}"
}

///|
fn session_test_replay_result(
  session : JsxSession,
  base_revision : Int32,
  candidate : String,
  capabilities : String,
) -> @js.Any {
  replay_candidate(
    session,
    base_revision,
    [candidate],
    wbtest_parse_json(capabilities),
  )
}

///|
fn session_test_expected_candidate_ast() -> @jsx_ast.JsxNode {
  @jsx_ast.JsxNode::Root(children=[
    @jsx_ast.JsxNode::Element(
      tag="div",
      attrs=[
        @jsx_ast.JsxAttr::JsxAttr(
          name="data-genui-kind",
          value=@jsx_ast.JsxAttrValue::StringLit("stack"),
        ),
      ],
      children=[
        @jsx_ast.JsxNode::Text("Orders"),
        @jsx_ast.JsxNode::Element(
          tag="div",
          attrs=[
            @jsx_ast.JsxAttr::JsxAttr(
              name="data-genui-kind",
              value=@jsx_ast.JsxAttrValue::StringLit("table"),
            ),
            @jsx_ast.JsxAttr::JsxAttr(
              name="data-genui-binding",
              value=@jsx_ast.JsxAttrValue::StringLit("orders"),
            ),
            @jsx_ast.JsxAttr::JsxAttr(
              name="data-genui-selection",
              value=@jsx_ast.JsxAttrValue::StringLit("id"),
            ),
          ],
          children=[
            @jsx_ast.JsxNode::Element(
              tag="div",
              attrs=[
                @jsx_ast.JsxAttr::JsxAttr(
                  name="data-genui-kind",
                  value=@jsx_ast.JsxAttrValue::StringLit("column"),
                ),
                @jsx_ast.JsxAttr::JsxAttr(
                  name="data-genui-field",
                  value=@jsx_ast.JsxAttrValue::StringLit("name"),
                ),
                @jsx_ast.JsxAttr::JsxAttr(
                  name="data-genui-label",
                  value=@jsx_ast.JsxAttrValue::StringLit("Name"),
                ),
              ],
              children=[],
            ),
            @jsx_ast.JsxNode::Element(
              tag="div",
              attrs=[
                @jsx_ast.JsxAttr::JsxAttr(
                  name="data-genui-kind",
                  value=@jsx_ast.JsxAttrValue::StringLit("filter"),
                ),
                @jsx_ast.JsxAttr::JsxAttr(
                  name="data-genui-field",
                  value=@jsx_ast.JsxAttrValue::StringLit("name"),
                ),
                @jsx_ast.JsxAttr::JsxAttr(
                  name="data-genui-operator",
                  value=@jsx_ast.JsxAttrValue::StringLit("contains"),
                ),
              ],
              children=[],
            ),
            @jsx_ast.JsxNode::Element(
              tag="div",
              attrs=[
                @jsx_ast.JsxAttr::JsxAttr(
                  name="data-genui-kind",
                  value=@jsx_ast.JsxAttrValue::StringLit("summary"),
                ),
                @jsx_ast.JsxAttr::JsxAttr(
                  name="data-genui-field",
                  value=@jsx_ast.JsxAttrValue::StringLit("amount"),
                ),
                @jsx_ast.JsxAttr::JsxAttr(
                  name="data-genui-aggregation",
                  value=@jsx_ast.JsxAttrValue::StringLit("count"),
                ),
              ],
              children=[],
            ),
          ],
        ),
      ],
    ),
  ])
}

///|
fn session_test_projection_is_paired(
  node : @canopy_core.ProjNode[@jsx_ast.JsxNode],
) -> Bool {
  match node.kind {
    @jsx_ast.JsxNode::Root(children~) =>
      children == node.children.map(child => child.kind) &&
      node.children.all(session_test_projection_is_paired)
    @jsx_ast.JsxNode::Element(children~, ..) =>
      children == node.children.map(child => child.kind) &&
      node.children.all(session_test_projection_is_paired)
    @jsx_ast.JsxNode::Fragment(children~) =>
      children == node.children.map(child => child.kind) &&
      node.children.all(session_test_projection_is_paired)
    @jsx_ast.JsxNode::Text(_)
    | @jsx_ast.JsxNode::ExprSpan(..)
    | @jsx_ast.JsxNode::Error(_) => node.children.is_empty()
  }
}

///|
test "candidate projection keeps host metadata declarative and non-duplicated" {
  let projection = candidate_to_projection(session_test_candidate())
  assert_true(projection_ids_are_valid(projection))
  assert_true(projection.kind == session_test_expected_candidate_ast())
  assert_true(session_test_projection_is_paired(projection))
}

///|
test "validated candidate commits only after the session dry run" {
  install_session_test_document()
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let result = commit_candidate_to_session(
    handle,
    @genui.GenerativeUiRevision::GenerativeUiRevision(1),
    session_test_candidate(),
  ).to_js()
  assert_true(result.get("success").cast())
  assert_eq(result.get("revision").cast(), 2)
  assert_eq(session_test_child_tag("session-root-a", 1), "div")
  assert_eq(session_test_root_child_count("session-root-a"), 1)
  let session = session_test_live(handle)
  assert_eq(session.committed_source, "<div>initial</div>")
  assert_true(session.baseline.mounted_origin == Candidate)
  let candidate_root_identity = session_test_root_child_identity(
    "session-root-a",
  )

  let source = render_session(handle, "<div>source</div>")
  assert_true(source.get("success").cast())
  assert_eq(source.get("revision").cast(), 3)
  assert_true(
    session_test_root_child_identity("session-root-a") !=
    candidate_root_identity,
  )
  assert_true(session.baseline.mounted_origin == Source)
  assert_eq(session.committed_source, "<div>source</div>")
  assert_eq(session_test_nested_texts("session-root-a"), "source")
  dispose_session(handle)
}

///|
test "candidate replacement preserves shifted sibling order" {
  install_session_test_document()
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let first = commit_candidate_to_session(
    handle,
    @genui.GenerativeUiRevision::GenerativeUiRevision(1),
    session_test_text_candidate(["a", "b"]),
  ).to_js()
  assert_true(first.get("success").cast())
  assert_eq(first.get("revision").cast(), 2)
  assert_eq(session_test_nested_texts("session-root-a"), "a|b")
  let first_root_identity = session_test_root_child_identity("session-root-a")

  let shifted = commit_candidate_to_session(
    handle,
    @genui.GenerativeUiRevision::GenerativeUiRevision(2),
    session_test_text_candidate(["x", "a", "b"]),
  ).to_js()
  assert_true(shifted.get("success").cast())
  assert_eq(shifted.get("revision").cast(), 3)
  assert_eq(shifted.get("mountedIds").get("length").cast(), 4)
  assert_eq(session_test_nested_texts("session-root-a"), "x|a|b")
  assert_true(
    session_test_root_child_identity("session-root-a") != first_root_identity,
  )
  assert_eq(session_test_root_child_count("session-root-a"), 1)
  dispose_session(handle)
}

///|
test "candidate metadata reaches DOM with exact entity-like values" {
  install_session_test_document()
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let metadata = "&amp;lt; &amp;amp; \"quoted\" 雪"
  let capabilities = @genui.GenerativeUiHostCapabilities::GenerativeUiHostCapabilities(
    bindings=[
      @genui.GenerativeUiBindingCapabilities::GenerativeUiBindingCapabilities(
        name="orders",
        fields=["name"],
        selection_keys=[],
      ),
    ],
    filter_operators=[],
    aggregations=[],
  )
  let raw = @genui.GenerativeUiRawNode::Component(
    name="table",
    attributes=[
      @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
        name="data",
        value="orders",
      ),
    ],
    children=[
      @genui.GenerativeUiRawNode::Component(
        name="column",
        attributes=[
          @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
            name="field",
            value="name",
          ),
          @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
            name="label",
            value=metadata,
          ),
        ],
        children=[],
      ),
    ],
  )
  let candidate = match
    @genui.GenerativeUiCandidate::validate(raw~, capabilities~) {
    Ok(value) => value
    Err(_) => abort("metadata candidate fixture must validate")
  }
  let committed = commit_candidate_to_session(
    handle,
    @genui.GenerativeUiRevision::GenerativeUiRevision(1),
    candidate,
  ).to_js()
  assert_true(committed.get("success").cast())
  assert_eq(
    session_test_root_attribute("session-root-a", "data-genui-binding"),
    "orders",
  )
  assert_eq(
    session_test_nested_attribute("session-root-a", 0, "data-genui-label"),
    metadata,
  )
  dispose_session(handle)
}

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
  dispose_session(handle)
}

///|
test "source projection failure after candidate restores and recovers" {
  install_session_test_document()
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let candidate = commit_candidate_to_session(
    handle,
    @genui.GenerativeUiRevision::GenerativeUiRevision(1),
    session_test_text_candidate(["candidate"]),
  ).to_js()
  assert_true(candidate.get("success").cast())
  let candidate_root_identity = session_test_root_child_identity(
    "session-root-a",
  )
  let session = session_test_live(handle)
  let candidate_mounted_ids = session.mounted_ids.copy()

  let failed = render_live_session_with_projection_read(
    session,
    "<div>uncommitted</div>",
    true,
    projection_read_override=Failed,
  ).to_js()
  assert_false(failed.get("success").cast())
  assert_eq(failed.get("revision").cast(), 2)
  assert_eq(failed.get("error").get("code").to_str(), "ProjectionError")
  assert_true(session.mounted_ids == candidate_mounted_ids)
  assert_true(session.baseline.mounted_origin == Candidate)
  assert_false(session.baseline.dirty)
  assert_eq(session.committed_source, "<div>initial</div>")
  assert_eq(session_test_nested_texts("session-root-a"), "candidate")
  assert_eq(
    session_test_root_child_identity("session-root-a"),
    candidate_root_identity,
  )
  match read_source_projection(session) {
    Available(projection) =>
      assert_true(projection_texts(projection) == ["initial"])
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
  dispose_session(handle)
}

///|
test "candidate base revision is checked before parser or DOM work" {
  install_session_test_document()
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let stale = commit_candidate_to_session(
    handle,
    @genui.GenerativeUiRevision::GenerativeUiRevision(0),
    session_test_candidate(),
  ).to_js()
  assert_false(stale.get("success").cast())
  assert_eq(stale.get("revision").cast(), 1)
  assert_eq(stale.get("error").get("code").to_str(), "BaseRevisionMismatch")
  assert_eq(session_test_nested_texts("session-root-a"), "initial")
  dispose_session(handle)
}

///|
test "candidate projection preserves JSX syntax in text" {
  let capabilities = @genui.GenerativeUiHostCapabilities::GenerativeUiHostCapabilities(
    bindings=[],
    filter_operators=[],
    aggregations=[],
  )
  let raw = @genui.GenerativeUiRawNode::Component(
    name="text",
    attributes=[
      @genui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
        name="value",
        value="unsafe <tag>",
      ),
    ],
    children=[],
  )
  let candidate = match
    @genui.GenerativeUiCandidate::validate(raw~, capabilities~) {
    Ok(value) => value
    Err(_) => fail("candidate fixture must validate")
  }
  let projection = candidate_to_projection(candidate)
  assert_true(projection_texts(projection) == ["unsafe <tag>"])
  assert_true(projection_ids_are_valid(projection))
}

///|
test "DOM adapter decodes only generative UI metadata entities" {
  install_session_test_document()
  let (handle, created_result) = session_test_create(
    "<div data-genui-label=\"a&amp;b &quot;c&quot;\" data-other=\"&amp;\"/>", "session-root-a",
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
    "a&b \"c\"",
  )
  assert_eq(
    session_test_root_attribute("session-root-a", "data-other"),
    "&amp;",
  )
  dispose_session(handle)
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
  dispose_session(handle)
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
  dispose_session(handle)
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
  dispose_session(handle)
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
  dispose_session(handle)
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
  dispose_session(handle)
}

///|
test "replay candidate adapter validates and commits through the JSX session" {
  install_session_test_document()
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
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
  let (handle, created_result) = session_test_create(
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
  let (handle, created_result) = session_test_create(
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
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let revision = @genui.GenerativeUiRevision::GenerativeUiRevision(1)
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
  assert_true(lifecycle.phase() == @genui.GenerativeUiPhase::Committed)
  assert_true(
    lifecycle.committed_revision() ==
    Some(@genui.GenerativeUiRevision::GenerativeUiRevision(2)),
  )
  dispose_session(handle)
}

///|
test "validated replay transaction ignores corrupted prior dry-run state" {
  install_session_test_document()
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let live = session_test_live(handle)
  live.dry_run_model = @jsx_proj.DryRunModel::empty()
  let revision = @genui.GenerativeUiRevision::GenerativeUiRevision(1)
  let (lifecycle, generation_id) = session_test_validating_lifecycle(revision)
  let result = commit_validated_candidate_transaction(
    handle,
    revision,
    lifecycle,
    generation_id,
    session_test_text_candidate(["candidate"]),
  ).to_js()
  assert_true(result.get("success").cast())
  assert_eq(result.get("revision").cast(), 2)
  assert_eq(session_test_nested_texts("session-root-a"), "candidate")
  assert_true(
    result.get("mountedIds").get("length").cast() ==
    session_test_live(handle).mounted_ids.length(),
  )
  assert_true(lifecycle.phase() == @genui.GenerativeUiPhase::Committed)
  dispose_session(handle)
}

///|
test "validated replay transaction preserves stale fields" {
  install_session_test_document()
  let (stale_handle, stale_created_result) = session_test_create(
    "<div>initial</div>", "session-root-a",
  )
  let stale_created = {
    let o = @js.object()
    o.set("success", stale_created_result.get("success"))
    o.set("result", stale_created_result)
    o
  }
  let committed_ids = stale_created.get("result").get("mountedIds")
  let stale_revision = @genui.GenerativeUiRevision::GenerativeUiRevision(0)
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
  assert_true(stale_lifecycle.phase() == @genui.GenerativeUiPhase::Rejected)
  assert_eq(session_test_nested_texts("session-root-a"), "initial")
  dispose_session(stale_handle)
}

///|
test "replay candidate adapter rejects a stale session revision before commit" {
  install_session_test_document()
  let (handle, created_result) = session_test_create(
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
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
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
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let excessive_chunks = Array::make(@genui.GENERATIVE_UI_MAX_CHUNKS + 1, "")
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
  let (handle, created_result) = session_test_create(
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
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let depth = @genui.GENERATIVE_UI_MAX_DEPTH + 1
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
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let depth = @genui.GENERATIVE_UI_MAX_DEPTH + 1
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
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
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
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
  let attribute = "{\"name\":\"field\",\"value\":\"x\"}"
  let attributes = String::repeat(
      attribute + ",",
      @genui.GENERATIVE_UI_MAX_ATTRIBUTES,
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
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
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
  let disposed_session : JsxSession = { state: Disposed, }
  let invalid = replay_candidate(disposed_session, 1, ["not-json"], "not-json")
  assert_false(invalid.get("success").cast())
  assert_eq(invalid.get("error").get("code").to_str(), "DisposedSession")
  assert_eq(invalid.get("revision").cast(), 0)

  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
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
  let (handle, _) = session_test_create("<div>initial</div>", "session-root-a")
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
    @genui.GENERATIVE_UI_MAX_STRING_LENGTH + 1,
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
  let session : JsxSession = { state: Disposed, }
  let handle = session_handle_js(session)
  assert_eq(handle.get("createAsyncDriver").type_of(), "undefined")
  assert_eq(handle.get("commitFeasibility").type_of(), "undefined")
  assert_eq(handle.get("render").type_of(), "function")
  assert_eq(handle.get("dispose").type_of(), "function")
  assert_eq(handle.get("replayCandidate").type_of(), "function")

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

  // replayCandidate rejects missing baseRevision
  let bad_replay : @js.Any = handle.call("replayCandidate", [@js.object()])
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
  let session : JsxSession = { state: Disposed, }
  let handle = session_handle_js(session)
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
