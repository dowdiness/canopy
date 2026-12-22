///| Apply typed DomPatch values directly to real DOM elements via js_ffi Any.

///|
priv suberror DomApplyFailure {
  DomApplyFailure(String)
}

///|
/// JavaScript exceptions are not represented as MoonBit `raise` effects by
/// `Any::call`. Catch them at the JavaScript boundary so a DOM failure can
/// become the session's structured `DomApplyError` and dirty-state path. Raw
/// exception text stays inside this boundary and is never returned publicly.
extern "js" fn catch_js(callback : @js.Any) -> Bool =
  #|(callback) => {
  #|  try {
  #|    callback();
  #|    return true;
  #|  } catch (_error) {
  #|    return false;
  #|  }
  #|}

///|
/// Create a registry owned by one session. Session registries must never be
/// shared, even when two sessions happen to allocate equal internal NodeIds.
fn new_element_registry() -> @js.Any {
  let map = @js.global().get("Map")
  map.construct([])
}

///|
fn clear_element_registry(registry : @js.Any) -> Unit {
  ignore(
    registry.call("forEach", [
      @js.fn2(fn(el : @js.Any, _key : @js.Any) {
        if !el.is_nullish() {
          ignore(el.call("remove", []))
        }
      }),
    ]),
  )
  let _ = registry.call("clear", [])
}

///|
/// Apply typed patches to a specific container element and registry. All DOM
/// state used by this function is supplied by the caller, so separate sessions
/// cannot retrieve or release each other's nodes. When `remount` is true, the
/// existing registry is cleared inside the same JS exception boundary.
fn apply_patches_with_registry(
  patches : Array[@jsx_proj.DomPatch],
  container : @js.Any,
  registry : @js.Any,
  remount~ : Bool,
) -> Unit raise DomApplyFailure {
  let mut failure : String? = None
  let ok = catch_js(
    @js.fn0(fn() {
      if remount {
        clear_element_registry(registry)
      }
      apply_patches_unchecked(patches, container, registry) catch {
        DomApplyFailure(message) => failure = Some(message)
      }
      @js.undefined()
    }),
  )
  if !ok {
    raise DomApplyFailure("DOM patch application failed")
  }
  if failure is Some(message) {
    raise DomApplyFailure(message)
  }
}

///|
fn apply_patches_unchecked(
  patches : Array[@jsx_proj.DomPatch],
  container : @js.Any,
  registry : @js.Any,
) -> Unit raise DomApplyFailure {
  let document = container.get("ownerDocument")
  if document.is_nullish() {
    raise DomApplyFailure("document is unavailable")
  }
  // Release first so projected insertion indexes are evaluated against the
  // post-removal sibling list.
  for patch in patches {
    if patch is Release(node_id) {
      release_element(registry, node_id)
    }
  }
  for patch in patches {
    match patch {
      MakeElement(parent_id, node_id, tag_name, attrs, index) => {
        let el = document.call("createElement", [@js.any(tag_name)])
        // Stash before the first potentially-throwing DOM call. This makes a
        // partial application cleanable by the session's close path.
        stash_element(registry, node_id, el)
        ignore(
          el.call("setAttribute", [
            @js.any("data-node-id"),
            @js.any(node_id.to_string()),
          ]),
        )
        apply_attrs(el, attrs)
        let parent = resolve_parent(container, registry, parent_id)
        if parent.is_nullish() {
          raise DomApplyFailure("missing parent node: \{parent_id}")
        }
        insert_child(parent, el, index)
      }
      MakeText(parent_id, node_id, text, index) => {
        let el = document.call("createTextNode", [@js.any(text)])
        stash_element(registry, node_id, el)
        let parent = resolve_parent(container, registry, parent_id)
        if parent.is_nullish() {
          raise DomApplyFailure("missing parent node: \{parent_id}")
        }
        insert_child(parent, el, index)
      }
      MakeExprSpan(parent_id, node_id, raw, index) => {
        let el = document.call("createElement", [@js.any("span")])
        stash_element(registry, node_id, el)
        el.set("textContent", @js.any("{\{raw}}"))
        let parent = resolve_parent(container, registry, parent_id)
        if parent.is_nullish() {
          raise DomApplyFailure("missing parent node: \{parent_id}")
        }
        insert_child(parent, el, index)
      }
      SetText(node_id, text) => {
        let el = retrieve_element(registry, node_id)
        if el.is_nullish() {
          raise DomApplyFailure("missing node: \{node_id}")
        }
        el.set("textContent", @js.any(text))
      }
      SetExpr(node_id, raw) => {
        let el = retrieve_element(registry, node_id)
        if el.is_nullish() {
          raise DomApplyFailure("missing node: \{node_id}")
        }
        el.set("textContent", @js.any("{\{raw}}"))
      }
      SetAttrs(node_id, attrs) => {
        let el = retrieve_element(registry, node_id)
        if el.is_nullish() {
          raise DomApplyFailure("missing node: \{node_id}")
        }
        apply_attrs(el, attrs)
      }
      Release(_) =>
        // Releases are applied in the pass above, before insertions.
        ()
    }
  }
}

// ── Element registry helpers ────────────────────────────────────────────

///|
fn resolve_parent(
  container : @js.Any,
  registry : @js.Any,
  parent_id : Int32,
) -> @js.Any {
  if parent_id == -1 {
    container
  } else {
    retrieve_element(registry, parent_id)
  }
}

///|
fn stash_element(registry : @js.Any, node_id : Int32, el : @js.Any) -> Unit {
  let _ = registry.call("set", [@js.any(node_id), el])
}

///|
fn retrieve_element(registry : @js.Any, node_id : Int32) -> @js.Any {
  registry.call("get", [@js.any(node_id)])
}

///|
fn forget_element(registry : @js.Any, node_id : Int32) -> Unit {
  let _ = registry.call("delete", [@js.any(node_id)])
}

///|
fn release_element(registry : @js.Any, node_id : Int32) -> Unit {
  let el = retrieve_element(registry, node_id)
  if !el.is_nullish() {
    ignore(el.call("remove", []))
    forget_element(registry, node_id)
  }
}

///|
/// Respect the projected sibling index. `childNodes` is used instead of
/// `children` because text nodes and expression spans are mounted too.
fn insert_child(parent : @js.Any, child : @js.Any, index : Int32) -> Unit {
  let child_nodes = parent.get("childNodes")
  let len : Int32 = child_nodes.get("length").cast()
  if index < len {
    ignore(parent.call("insertBefore", [child, child_nodes.at(index)]))
  } else {
    ignore(parent.call("appendChild", [child]))
  }
}

// ── Helpers ─────────────────────────────────────────────────────────────

///|
/// V1 applies string and bare attributes only. Opaque expression attributes
/// stay out of the DOM because expression evaluation is outside this shell.
fn apply_attrs(el : @js.Any, attrs : Array[@jsx_ast.JsxAttr]) -> Unit {
  let names : Array[String] = []
  for attr in attrs {
    if attr.name != "data-node-id" {
      match attr.value {
        StringLit(_) | Bare => names.push(attr.name)
        ExprSpan(..) => ()
      }
    }
  }
  let existing_names = el.call("getAttributeNames", [])
  let existing_len : Int32 = existing_names.get("length").cast()
  for i in 0..<existing_len {
    let name : String = existing_names.at(i).cast()
    if name != "data-node-id" && !names.contains(name) {
      ignore(el.call("removeAttribute", [@js.any(name)]))
    }
  }
  for attr in attrs {
    if attr.name != "data-node-id" {
      match attr.value {
        StringLit(val) =>
          ignore(el.call("setAttribute", [@js.any(attr.name), @js.any(val)]))
        Bare =>
          ignore(el.call("setAttribute", [@js.any(attr.name), @js.any("")]))
        ExprSpan(..) => ()
      }
    }
  }
}
