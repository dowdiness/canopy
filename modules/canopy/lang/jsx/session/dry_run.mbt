///| Pure fake DOM model for validating the DomPatch contract before sink effects.

///|
pub suberror DryRunError {
  DryRunApplyFailed(String)
}

///|
#derive(Debug, Eq)
struct DryRunModel {
  children : ReadOnlyArray[DryRunNode]
}

///|
#derive(Debug, Eq)
pub enum DryRunNode {
  Element(
    id~ : Int32,
    tag~ : String,
    attrs~ : ReadOnlyArray[(String, String)],
    children~ : ReadOnlyArray[DryRunNode],
  )
  Text(id~ : Int32, text~ : String)
  ExprSpan(id~ : Int32, raw~ : String)
}

///|
pub fn DryRunModel::DryRunModel() -> DryRunModel {
  { children: [], }
}

///|
pub fn DryRunModel::children(self : DryRunModel) -> ReadOnlyArray[DryRunNode] {
  self.children
}

///|
/// Canonical DOM attribute normalization shared by `DryRunModel` and DOM sinks:
/// - Reserves `data-node-id` (case-insensitive) for renderer node identity.
/// - Materializes `StringLit(v)` as `v` and `Bare` as `""`.
/// - Omits opaque `ExprSpan` attributes.
/// - Deduplicates by attribute name, keeping the last value (matching `setAttribute`).
pub fn dom_attrs(
  attrs : ReadOnlyArray[@jsx.JsxAttr],
) -> ReadOnlyArray[(String, String)] {
  let result : Array[(String, String)] = []
  for attr in attrs {
    if ascii_lowercase(attr.name) == "data-node-id" {
      continue
    }
    let val = match attr.value {
      @jsx.JsxAttrValue::StringLit(v) => v
      @jsx.JsxAttrValue::Bare => ""
      @jsx.JsxAttrValue::ExprSpan(_) => continue
    }
    match result.search_by(existing => existing.0 == attr.name) {
      Some(index) => result[index] = (attr.name, val)
      None => result.push((attr.name, val))
    }
  }
  ReadOnlyArray::from_array(result)
}

///|
priv enum DraftNode {
  Element(
    id~ : Int32,
    tag~ : String,
    attrs~ : ReadOnlyArray[(String, String)],
    children~ : Array[DraftNode],
  )
  Text(id~ : Int32, text~ : String)
  ExprSpan(id~ : Int32, raw~ : String)
}

///|
priv enum DryRunUpdate {
  Text(String)
  ExprSpan(String)
  Attrs(ReadOnlyArray[(String, String)])
}

///|
fn thaw_node(node : DryRunNode) -> DraftNode {
  match node {
    Element(id~, tag~, attrs~, children~) => {
      let out : Array[DraftNode] = []
      for child in children {
        out.push(thaw_node(child))
      }
      DraftNode::Element(id~, tag~, attrs~, children=out)
    }
    Text(id~, text~) => DraftNode::Text(id~, text~)
    ExprSpan(id~, raw~) => DraftNode::ExprSpan(id~, raw~)
  }
}

///|
fn freeze_draft_node(node : DraftNode) -> DryRunNode {
  match node {
    Element(id~, tag~, attrs~, children~) =>
      DryRunNode::Element(
        id~,
        tag~,
        attrs~,
        children=ReadOnlyArray::from_array(children.map(freeze_draft_node)),
      )
    Text(id~, text~) => DryRunNode::Text(id~, text~)
    ExprSpan(id~, raw~) => DryRunNode::ExprSpan(id~, raw~)
  }
}

///|
/// Apply a DomPatch sequence without mutating the input model.
/// Release patches are processed first, matching DOM sink application order.
fn DryRunModel::apply(
  self : DryRunModel,
  patches : Array[DomPatch],
) -> DryRunModel raise DryRunError {
  let children : Array[DraftNode] = []
  for child in self.children {
    children.push(thaw_node(child))
  }
  for patch in patches {
    if patch is Release(node_id~) {
      ignore(remove_node(children, node_id))
    }
  }
  for patch in patches {
    match patch {
      MakeElement(parent_id~, node_id~, tag~, attrs~, index~) => {
        if contains_node(children, node_id) {
          raise DryRunApplyFailed("duplicate node: \{node_id}")
        }
        insert_node(
          children,
          parent_id,
          DraftNode::Element(id=node_id, tag~, attrs=dom_attrs(attrs), children=[]),
          index,
        )
      }
      MakeText(parent_id~, node_id~, text~, index~) => {
        if contains_node(children, node_id) {
          raise DryRunApplyFailed("duplicate node: \{node_id}")
        }
        insert_node(
          children,
          parent_id,
          DraftNode::Text(id=node_id, text~),
          index,
        )
      }
      MakeExprSpan(parent_id~, node_id~, raw~, index~) => {
        if contains_node(children, node_id) {
          raise DryRunApplyFailed("duplicate node: \{node_id}")
        }
        insert_node(
          children,
          parent_id,
          DraftNode::ExprSpan(id=node_id, raw~),
          index,
        )
      }
      SetText(node_id~, text~) =>
        if !update_node(children, node_id, DryRunUpdate::Text(text)) {
          raise DryRunApplyFailed("missing text node: \{node_id}")
        }
      SetExpr(node_id~, raw~) =>
        if !update_node(children, node_id, DryRunUpdate::ExprSpan(raw)) {
          raise DryRunApplyFailed("missing expression node: \{node_id}")
        }
      SetAttrs(node_id~, attrs~) =>
        if !update_node(
            children,
            node_id,
            DryRunUpdate::Attrs(dom_attrs(attrs)),
          ) {
          raise DryRunApplyFailed("missing element node: \{node_id}")
        }
      Release(_) => ()
    }
  }
  { children: ReadOnlyArray::from_array(children.map(freeze_draft_node)), }
}

///|
fn contains_node(children : Array[DraftNode], node_id : Int32) -> Bool {
  for child in children {
    match child {
      Element(id~, children=nested, ..) =>
        if id == node_id || contains_node(nested, node_id) {
          return true
        }
      Text(id~, ..) | ExprSpan(id~, ..) => if id == node_id { return true }
    }
  }
  false
}

///|
fn remove_node(children : Array[DraftNode], node_id : Int32) -> Bool {
  for index in 0..<children.length() {
    match children[index] {
      Element(id~, children=nested, ..) => {
        if id == node_id {
          ignore(children.remove(index))
          return true
        }
        if remove_node(nested, node_id) {
          return true
        }
      }
      Text(id~, ..) | ExprSpan(id~, ..) =>
        if id == node_id {
          ignore(children.remove(index))
          return true
        }
    }
  }
  false
}

///|
fn insert_node(
  children : Array[DraftNode],
  parent_id : Int32,
  node : DraftNode,
  index : Int32,
) -> Unit raise DryRunError {
  if parent_id == -1 {
    insert_at(children, node, index)
    return
  }
  for child in children {
    match child {
      Element(id=node_id, children=nested, ..) => {
        if node_id == parent_id {
          insert_at(nested, node, index)
          return
        }
        if insert_node_opt(nested, parent_id, node, index) {
          return
        }
      }
      Text(..) | ExprSpan(..) => ()
    }
  }
  raise DryRunApplyFailed("missing parent node: \{parent_id}")
}

///|
fn insert_node_opt(
  children : Array[DraftNode],
  parent_id : Int32,
  node : DraftNode,
  index : Int32,
) -> Bool raise DryRunError {
  for child in children {
    match child {
      Element(id=node_id, children=nested, ..) => {
        if node_id == parent_id {
          insert_at(nested, node, index)
          return true
        }
        if insert_node_opt(nested, parent_id, node, index) {
          return true
        }
      }
      Text(..) | ExprSpan(..) => ()
    }
  }
  false
}

///|
fn insert_at(
  children : Array[DraftNode],
  node : DraftNode,
  index : Int32,
) -> Unit raise DryRunError {
  if index < 0 {
    raise DryRunApplyFailed("negative sibling index: \{index}")
  }
  let position = index.min(children.length())
  children.insert(position, node)
}

///|
fn update_node(
  children : Array[DraftNode],
  node_id : Int32,
  update : DryRunUpdate,
) -> Bool {
  for index in 0..<children.length() {
    match children[index] {
      Element(id~, tag~, children=nested, ..) => {
        if id == node_id {
          match update {
            DryRunUpdate::Attrs(new_attrs) =>
              children[index] = DraftNode::Element(
                id~,
                tag~,
                attrs=new_attrs,
                children=nested,
              )
            DryRunUpdate::Text(_) | DryRunUpdate::ExprSpan(_) => return false
          }
          return true
        }
        if update_node(nested, node_id, update) {
          return true
        }
      }
      Text(id~, ..) =>
        if id == node_id {
          match update {
            DryRunUpdate::Text(value) =>
              children[index] = DraftNode::Text(id~, text=value)
            DryRunUpdate::ExprSpan(_) | DryRunUpdate::Attrs(_) => return false
          }
          return true
        }
      ExprSpan(id~, ..) =>
        if id == node_id {
          match update {
            DryRunUpdate::ExprSpan(raw) =>
              children[index] = DraftNode::ExprSpan(id~, raw~)
            DryRunUpdate::Text(_) | DryRunUpdate::Attrs(_) => return false
          }
          return true
        }
    }
  }
  false
}
