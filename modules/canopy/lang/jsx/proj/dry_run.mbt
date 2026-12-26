///| Pure fake DOM model for validating the DomPatch contract before sink effects.

///|
#derive(Debug, Eq)
struct DryRunModel {
  children : Array[DryRunNode]
}

///|
#derive(Debug, Eq)
pub enum DryRunNode {
  Element(
    id~ : Int32,
    tag~ : String,
    attrs~ : ReadOnlyArray[(String, String)],
    children~ : Array[DryRunNode],
  )
  Text(id~ : Int32, text~ : String)
  ExprSpan(id~ : Int32, raw~ : String)
}

///|
pub fn DryRunModel::DryRunModel() -> DryRunModel {
  { children: [], }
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
/// Apply a DomPatch sequence without mutating the input model.
/// Release patches are processed first, matching DOM sink application order.
fn DryRunModel::apply(
  self : DryRunModel,
  patches : Array[DomPatch],
) -> Result[DryRunModel, String] {
  let result = self.copy()
  for patch in patches {
    if patch is Release(node_id~) {
      ignore(remove_node(result.children, node_id))
    }
  }
  for patch in patches {
    match patch {
      MakeElement(parent_id~, node_id~, tag~, attrs~, index~) => {
        if contains_node(result.children, node_id) {
          return Err("duplicate node: \{node_id}")
        }
        match
          insert_node(
            result.children,
            parent_id,
            DryRunNode::Element(id=node_id, tag~, attrs=dom_attrs(attrs), children=[]),
            index,
          ) {
          Ok(_) => ()
          Err(message) => return Err(message)
        }
      }
      MakeText(parent_id~, node_id~, text~, index~) => {
        if contains_node(result.children, node_id) {
          return Err("duplicate node: \{node_id}")
        }
        match
          insert_node(
            result.children,
            parent_id,
            DryRunNode::Text(id=node_id, text~),
            index,
          ) {
          Ok(_) => ()
          Err(message) => return Err(message)
        }
      }
      MakeExprSpan(parent_id~, node_id~, raw~, index~) => {
        if contains_node(result.children, node_id) {
          return Err("duplicate node: \{node_id}")
        }
        match
          insert_node(
            result.children,
            parent_id,
            DryRunNode::ExprSpan(id=node_id, raw~),
            index,
          ) {
          Ok(_) => ()
          Err(message) => return Err(message)
        }
      }
      SetText(node_id~, text~) =>
        if !update_node(result.children, node_id, DryRunUpdate::Text(text)) {
          return Err("missing text node: \{node_id}")
        }
      SetExpr(node_id~, raw~) =>
        if !update_node(result.children, node_id, DryRunUpdate::ExprSpan(raw)) {
          return Err("missing expression node: \{node_id}")
        }
      SetAttrs(node_id~, attrs~) =>
        if !update_node(
            result.children,
            node_id,
            DryRunUpdate::Attrs(dom_attrs(attrs)),
          ) {
          return Err("missing element node: \{node_id}")
        }
      Release(_) => ()
    }
  }
  Ok(result)
}

///|
fn DryRunModel::copy(self : DryRunModel) -> DryRunModel {
  { children: self.children.map(copy_node), }
}

///|
priv enum DryRunUpdate {
  Text(String)
  ExprSpan(String)
  Attrs(ReadOnlyArray[(String, String)])
}

///|
fn copy_node(node : DryRunNode) -> DryRunNode {
  match node {
    Element(id~, tag~, attrs~, children~) =>
      Element(id~, tag~, attrs~, children=children.map(copy_node))
    Text(id~, text~) => Text(id~, text~)
    ExprSpan(id~, raw~) => ExprSpan(id~, raw~)
  }
}

///|
fn contains_node(children : Array[DryRunNode], node_id : Int32) -> Bool {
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
fn remove_node(children : Array[DryRunNode], node_id : Int32) -> Bool {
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
  children : Array[DryRunNode],
  parent_id : Int32,
  node : DryRunNode,
  index : Int32,
) -> Result[Unit, String] {
  if parent_id == -1 {
    return insert_at(children, node, index)
  }
  for child in children {
    match child {
      Element(id=node_id, children=nested, ..) => {
        if node_id == parent_id {
          return insert_at(nested, node, index)
        }
        match insert_node(nested, parent_id, node, index) {
          Ok(_) => return Ok(())
          Err(_) => ()
        }
      }
      Text(..) | ExprSpan(..) => ()
    }
  }
  Err("missing parent node: \{parent_id}")
}

///|
fn insert_at(
  children : Array[DryRunNode],
  node : DryRunNode,
  index : Int32,
) -> Result[Unit, String] {
  if index < 0 {
    return Err("negative sibling index: \{index}")
  }
  let position = index.min(children.length())
  children.insert(position, node)
  Ok(())
}

///|
fn update_node(
  children : Array[DryRunNode],
  node_id : Int32,
  update : DryRunUpdate,
) -> Bool {
  for index in 0..<children.length() {
    match children[index] {
      Element(id~, tag~, children=nested, ..) => {
        if id == node_id {
          match update {
            DryRunUpdate::Attrs(new_attrs) =>
              children[index] = DryRunNode::Element(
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
              children[index] = DryRunNode::Text(id~, text=value)
            DryRunUpdate::ExprSpan(_) | DryRunUpdate::Attrs(_) => return false
          }
          return true
        }
      ExprSpan(id~, ..) =>
        if id == node_id {
          match update {
            DryRunUpdate::ExprSpan(raw) =>
              children[index] = DryRunNode::ExprSpan(id~, raw~)
            DryRunUpdate::Text(_) | DryRunUpdate::Attrs(_) => return false
          }
          return true
        }
    }
  }
  false
}
