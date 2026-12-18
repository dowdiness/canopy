///| Lower a validated `GenerativeUiCandidate` to a typed JS projection tree

///| consumed by `@moonbit/crdt-jsx`'s cross-bundle session bridge.

///|

///| Candidate text and attribute values stay typed strings; they are never

///| serialized or reparsed as JSX source.

///|
fn escape_attribute(value : String) -> String {
  value
  .replace_all(old="&", new="&amp;")
  .replace_all(old="\"", new="&quot;")
  .replace_all(old="<", new="&lt;")
  .replace_all(old=">", new="&gt;")
}

///|
fn filter_operator_name(
  operator : @cognition_genui.GenerativeUiFilterOperator,
) -> String {
  match operator {
    Equal => "eq"
    NotEqual => "neq"
    Contains => "contains"
    GreaterThan => "gt"
    LessThan => "lt"
  }
}

///|
fn aggregation_name(
  aggregation : @cognition_genui.GenerativeUiAggregation,
) -> String {
  match aggregation {
    Count => "count"
    Sum => "sum"
    Average => "average"
    Minimum => "min"
    Maximum => "max"
  }
}

///|
fn js_tree_text(value : String) -> @js.Any {
  let node = @js.object()
  node.set("kind", @js.any("text"))
  node.set("value", @js.any(value))
  node
}

///|
fn js_tree_element(
  tag : String,
  attrs : Array[(String, String)],
  children : Array[@js.Any],
) -> @js.Any {
  let node = @js.object()
  node.set("kind", @js.any("element"))
  node.set("tag", @js.any(tag))
  let js_attrs = FixedArray::makei(attrs.length(), i => {
    let (k, v) = attrs[i]
    @js.any(FixedArray::from_array([@js.any(k), @js.any(escape_attribute(v))]))
  })
  node.set("attrs", @js.any(js_attrs))
  node.set("children", @js.any(FixedArray::from_array(children)))
  node
}

///|
fn candidate_to_js_tree(
  candidate : @cognition_genui.GenerativeUiCandidate,
) -> @js.Any {
  candidate_node_to_js_tree(candidate.root())
}

///|
fn candidate_node_to_js_tree(
  node : @cognition_genui.GenerativeUiCandidateNode,
) -> @js.Any {
  match node {
    Stack(children~) =>
      js_tree_element(
        "div",
        [("data-genui-kind", "stack")],
        children.map(candidate_node_to_js_tree),
      )
    Panel(children~) =>
      js_tree_element(
        "section",
        [("data-genui-kind", "panel")],
        children.map(candidate_node_to_js_tree),
      )
    Table(binding~, selection_key~, children~) => {
      let attrs = [
        ("data-genui-kind", "table"),
        ("data-genui-binding", binding.to_string()),
      ]
      let table_attrs = match selection_key {
        Some(key) => attrs + [("data-genui-selection", key.to_string())]
        None => attrs
      }
      js_tree_element(
        "div",
        table_attrs,
        children.map(candidate_node_to_js_tree),
      )
    }
    Column(field~, label~) => {
      let attrs = [
        ("data-genui-kind", "column"),
        ("data-genui-field", field.to_string()),
      ]
      let column_attrs = match label {
        Some(value) => attrs + [("data-genui-label", value)]
        None => attrs
      }
      js_tree_element("div", column_attrs, [])
    }
    Filter(field~, operator~) =>
      js_tree_element(
        "div",
        [
          ("data-genui-kind", "filter"),
          ("data-genui-field", field.to_string()),
          ("data-genui-operator", filter_operator_name(operator)),
        ],
        [],
      )
    Summary(field~, aggregation~) =>
      js_tree_element(
        "div",
        [
          ("data-genui-kind", "summary"),
          ("data-genui-field", field.to_string()),
          ("data-genui-aggregation", aggregation_name(aggregation)),
        ],
        [],
      )
    Text(value~) => js_tree_text(value)
  }
}
