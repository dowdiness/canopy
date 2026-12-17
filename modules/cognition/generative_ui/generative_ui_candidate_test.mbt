///|
fn candidate_test_attribute(
  name : String,
  value : String,
) -> @generative_ui.GenerativeUiRawAttribute {
  @generative_ui.GenerativeUiRawAttribute::GenerativeUiRawAttribute(
    name~,
    value~,
  )
}

///|
fn candidate_test_capabilities() -> @generative_ui.GenerativeUiHostCapabilities {
  @generative_ui.GenerativeUiHostCapabilities::GenerativeUiHostCapabilities(
    bindings=[
      @generative_ui.GenerativeUiBindingCapabilities::GenerativeUiBindingCapabilities(
        name="orders",
        fields=["status", "amount"],
        selection_keys=["order_id"],
      ),
    ],
    filter_operators=[
      @generative_ui.GenerativeUiFilterOperator::Equal,
      @generative_ui.GenerativeUiFilterOperator::Contains,
    ],
    aggregations=[
      @generative_ui.GenerativeUiAggregation::Count,
      @generative_ui.GenerativeUiAggregation::Sum,
    ],
  )
}

///|
fn candidate_test_scoped_capabilities() -> @generative_ui.GenerativeUiHostCapabilities {
  @generative_ui.GenerativeUiHostCapabilities::GenerativeUiHostCapabilities(
    bindings=[
      @generative_ui.GenerativeUiBindingCapabilities::GenerativeUiBindingCapabilities(
        name="orders",
        fields=["status", "amount"],
        selection_keys=["order_id"],
      ),
      @generative_ui.GenerativeUiBindingCapabilities::GenerativeUiBindingCapabilities(
        name="users",
        fields=["name"],
        selection_keys=["user_id"],
      ),
    ],
    filter_operators=[
      @generative_ui.GenerativeUiFilterOperator::Equal,
      @generative_ui.GenerativeUiFilterOperator::Contains,
    ],
    aggregations=[
      @generative_ui.GenerativeUiAggregation::Count,
      @generative_ui.GenerativeUiAggregation::Sum,
    ],
  )
}

///|
fn candidate_diagnostics_contain(
  diagnostics : Array[@generative_ui.GenerativeUiDiagnostic],
  expected : @generative_ui.GenerativeUiDiagnosticKind,
) -> Bool {
  diagnostics.iter().any(fn(diagnostic) { diagnostic.kind() == expected })
}

///|
test "candidate validation builds an allowlisted declarative tree" {
  let raw = @generative_ui.GenerativeUiRawNode::Component(
    name="table",
    attributes=[
      candidate_test_attribute("data", "orders"),
      candidate_test_attribute("selection", "order_id"),
    ],
    children=[
      @generative_ui.GenerativeUiRawNode::Component(
        name="column",
        attributes=[
          candidate_test_attribute("field", "status"),
          candidate_test_attribute("label", "Status"),
        ],
        children=[],
      ),
      @generative_ui.GenerativeUiRawNode::Component(
        name="filter",
        attributes=[
          candidate_test_attribute("field", "status"),
          candidate_test_attribute("operator", "contains"),
        ],
        children=[],
      ),
      @generative_ui.GenerativeUiRawNode::Component(
        name="summary",
        attributes=[
          candidate_test_attribute("field", "amount"),
          candidate_test_attribute("aggregation", "sum"),
        ],
        children=[],
      ),
    ],
  )
  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw~,
      capabilities=candidate_test_capabilities(),
    ) {
    Ok(candidate) => {
      match candidate.root() {
        @generative_ui.GenerativeUiCandidateNode::Table(
          binding~,
          selection_key~,
          children~,
        ) => {
          inspect(binding.to_string(), content="orders")
          match selection_key {
            Some(key) => inspect(key.to_string(), content="order_id")
            None => fail("expected selection key")
          }
          inspect(children.length(), content="3")
        }
        _ => fail("expected table candidate")
      }
      let exposed = candidate.root()
      match exposed {
        @generative_ui.GenerativeUiCandidateNode::Table(
          binding~,
          selection_key~,
          children~,
        ) => {
          let _ = binding
          let _ = selection_key
          children.push(
            @generative_ui.GenerativeUiCandidateNode::Text(value="mutated"),
          )
        }
        _ => fail("expected table candidate copy")
      }
      match candidate.root() {
        @generative_ui.GenerativeUiCandidateNode::Table(
          binding~,
          selection_key~,
          children~,
        ) => {
          let _ = binding
          let _ = selection_key
          inspect(children.length(), content="3")
        }
        _ => fail("expected stable table candidate")
      }
    }
    Err(_) => fail("expected candidate validation to succeed")
  }
}

///|
test "candidate validation rejects raw html and arbitrary expressions" {
  let capabilities = candidate_test_capabilities()
  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw=@generative_ui.GenerativeUiRawNode::RawHtml(
        value="<script>alert(1)</script>",
      ),
      capabilities~,
    ) {
    Ok(_) => fail("raw HTML must be rejected")
    Err(diagnostics) =>
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::RawHtml,
        ),
        content="true",
      )
  }
  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw=@generative_ui.GenerativeUiRawNode::Expression(
        value="host.runAction()",
      ),
      capabilities~,
    ) {
    Ok(_) => fail("arbitrary expressions must be rejected")
    Err(diagnostics) =>
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::ArbitraryExpression,
        ),
        content="true",
      )
  }
}

///|
test "candidate validation enforces component and capability allowlists" {
  let capabilities = candidate_test_capabilities()
  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw=@generative_ui.GenerativeUiRawNode::Component(
        name="script",
        attributes=[],
        children=[],
      ),
      capabilities~,
    ) {
    Ok(_) => fail("unknown component must be rejected")
    Err(diagnostics) =>
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::UnknownComponent,
        ),
        content="true",
      )
  }

  let disallowed = @generative_ui.GenerativeUiRawNode::Component(
    name="table",
    attributes=[
      candidate_test_attribute("data", "users"),
      candidate_test_attribute("selection", "user_id"),
    ],
    children=[
      @generative_ui.GenerativeUiRawNode::Component(
        name="filter",
        attributes=[
          candidate_test_attribute("field", "status"),
          candidate_test_attribute("operator", "gt"),
        ],
        children=[],
      ),
      @generative_ui.GenerativeUiRawNode::Component(
        name="summary",
        attributes=[
          candidate_test_attribute("field", "amount"),
          candidate_test_attribute("aggregation", "average"),
        ],
        children=[],
      ),
    ],
  )
  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw=disallowed,
      capabilities~,
    ) {
    Ok(_) => fail("disallowed host capabilities must be rejected")
    Err(diagnostics) => {
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::DisallowedBinding,
        ),
        content="true",
      )
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::DisallowedSelectionKey,
        ),
        content="true",
      )
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::DisallowedFilterOperator,
        ),
        content="true",
      )
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::DisallowedAggregation,
        ),
        content="true",
      )
    }
  }
}

///|
test "candidate validation scopes fields and selection keys to a binding" {
  let raw = @generative_ui.GenerativeUiRawNode::Component(
    name="table",
    attributes=[
      candidate_test_attribute("data", "orders"),
      candidate_test_attribute("selection", "user_id"),
    ],
    children=[
      @generative_ui.GenerativeUiRawNode::Component(
        name="column",
        attributes=[candidate_test_attribute("field", "name")],
        children=[],
      ),
    ],
  )
  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw~,
      capabilities=candidate_test_scoped_capabilities(),
    ) {
    Ok(_) => fail("fields and selection keys must stay binding-scoped")
    Err(diagnostics) => {
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::DisallowedBinding,
        ),
        content="true",
      )
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::DisallowedSelectionKey,
        ),
        content="true",
      )
    }
  }
}

///|
test "candidate validation rejects unknown attributes and invalid shapes" {
  let capabilities = candidate_test_capabilities()
  let text_with_unknown_attribute = @generative_ui.GenerativeUiRawNode::Component(
    name="text",
    attributes=[
      candidate_test_attribute("value", "hello"),
      candidate_test_attribute("href", "https://example.com"),
    ],
    children=[],
  )
  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw=text_with_unknown_attribute,
      capabilities~,
    ) {
    Ok(_) => fail("unknown attributes must be rejected")
    Err(diagnostics) =>
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::UnknownAttribute,
        ),
        content="true",
      )
  }

  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw=@generative_ui.GenerativeUiRawNode::Component(
        name="text",
        attributes=[],
        children=[],
      ),
      capabilities~,
    ) {
    Ok(_) => fail("missing attributes must be rejected")
    Err(diagnostics) =>
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::MissingAttribute,
        ),
        content="true",
      )
  }

  let orphan_column = @generative_ui.GenerativeUiRawNode::Component(
    name="column",
    attributes=[candidate_test_attribute("field", "status")],
    children=[],
  )
  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw=orphan_column,
      capabilities~,
    ) {
    Ok(_) => fail("column must require a table parent")
    Err(diagnostics) =>
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::InvalidChild,
        ),
        content="true",
      )
  }

  let nested_orphan_column = @generative_ui.GenerativeUiRawNode::Component(
    name="stack",
    attributes=[],
    children=[orphan_column],
  )
  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw=nested_orphan_column,
      capabilities~,
    ) {
    Ok(_) => fail("column must not be accepted by a stack")
    Err(diagnostics) =>
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::InvalidChild,
        ),
        content="true",
      )
  }

  let invalid_child = @generative_ui.GenerativeUiRawNode::Component(
    name="table",
    attributes=[candidate_test_attribute("data", "orders")],
    children=[
      @generative_ui.GenerativeUiRawNode::Text(value="not a table child"),
    ],
  )
  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw=invalid_child,
      capabilities~,
    ) {
    Ok(_) => fail("invalid table children must be rejected")
    Err(diagnostics) =>
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::InvalidChild,
        ),
        content="true",
      )
  }
}

///|
test "candidate validation rejects duplicate attributes before lookup" {
  let capabilities = candidate_test_capabilities()
  let cases : Array[(String, String, @generative_ui.GenerativeUiRawNode)] = [
    (
      "data",
      "root",
      @generative_ui.GenerativeUiRawNode::Component(
        name="table",
        attributes=[
          candidate_test_attribute("data", "orders"),
          candidate_test_attribute("data", "orders"),
        ],
        children=[],
      ),
    ),
    (
      "selection",
      "root",
      @generative_ui.GenerativeUiRawNode::Component(
        name="table",
        attributes=[
          candidate_test_attribute("data", "orders"),
          candidate_test_attribute("selection", "order_id"),
          candidate_test_attribute("selection", "order_id"),
        ],
        children=[],
      ),
    ),
    (
      "field",
      "root.children[0]",
      @generative_ui.GenerativeUiRawNode::Component(
        name="table",
        attributes=[candidate_test_attribute("data", "orders")],
        children=[
          @generative_ui.GenerativeUiRawNode::Component(
            name="column",
            attributes=[
              candidate_test_attribute("field", "status"),
              candidate_test_attribute("field", "status"),
            ],
            children=[],
          ),
        ],
      ),
    ),
    (
      "operator",
      "root.children[0]",
      @generative_ui.GenerativeUiRawNode::Component(
        name="table",
        attributes=[candidate_test_attribute("data", "orders")],
        children=[
          @generative_ui.GenerativeUiRawNode::Component(
            name="filter",
            attributes=[
              candidate_test_attribute("field", "status"),
              candidate_test_attribute("operator", "contains"),
              candidate_test_attribute("operator", "contains"),
            ],
            children=[],
          ),
        ],
      ),
    ),
    (
      "aggregation",
      "root.children[0]",
      @generative_ui.GenerativeUiRawNode::Component(
        name="table",
        attributes=[candidate_test_attribute("data", "orders")],
        children=[
          @generative_ui.GenerativeUiRawNode::Component(
            name="summary",
            attributes=[
              candidate_test_attribute("field", "amount"),
              candidate_test_attribute("aggregation", "sum"),
              candidate_test_attribute("aggregation", "sum"),
            ],
            children=[],
          ),
        ],
      ),
    ),
    (
      "label",
      "root.children[0]",
      @generative_ui.GenerativeUiRawNode::Component(
        name="table",
        attributes=[candidate_test_attribute("data", "orders")],
        children=[
          @generative_ui.GenerativeUiRawNode::Component(
            name="column",
            attributes=[
              candidate_test_attribute("field", "status"),
              candidate_test_attribute("label", "Status"),
              candidate_test_attribute("label", "Status"),
            ],
            children=[],
          ),
        ],
      ),
    ),
    (
      "value",
      "root",
      @generative_ui.GenerativeUiRawNode::Component(
        name="text",
        attributes=[
          candidate_test_attribute("value", "hello"),
          candidate_test_attribute("value", "hello"),
        ],
        children=[],
      ),
    ),
  ]
  for case in cases {
    let (name, path, raw) = case
    match @generative_ui.GenerativeUiCandidate::validate(raw~, capabilities~) {
      Ok(_) => fail("duplicate \{name} must be rejected")
      Err(diagnostics) => {
        guard diagnostics
          .iter()
          .any(diagnostic => {
            diagnostic.kind() ==
            @generative_ui.GenerativeUiDiagnosticKind::InvalidAttributeValue &&
            diagnostic.path() == path &&
            diagnostic.detail() == "attribute appears more than once: \{name}"
          }) else {
          fail("duplicate \{name} must report InvalidAttributeValue at \{path}")
        }
      }
    }
  }
}

///|
test "candidate validation enforces resource limits" {
  let capabilities = candidate_test_capabilities()
  let mut too_deep = @generative_ui.GenerativeUiRawNode::Text(value="leaf")
  for _ in 0..<40 {
    too_deep = @generative_ui.GenerativeUiRawNode::Component(
      name="stack",
      attributes=[],
      children=[too_deep],
    )
  }
  match
    @generative_ui.GenerativeUiCandidate::validate(raw=too_deep, capabilities~) {
    Ok(_) => fail("deep candidates must be rejected")
    Err(diagnostics) =>
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::LimitExceeded,
        ),
        content="true",
      )
  }

  let too_many_attributes : Array[@generative_ui.GenerativeUiRawAttribute] = Array::make(
    33,
    candidate_test_attribute("x", "y"),
  )
  let wide_component = @generative_ui.GenerativeUiRawNode::Component(
    name="stack",
    attributes=too_many_attributes,
    children=[],
  )
  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw=wide_component,
      capabilities~,
    ) {
    Ok(_) => fail("wide components must be rejected")
    Err(diagnostics) =>
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::LimitExceeded,
        ),
        content="true",
      )
  }

  let too_many_children : Array[@generative_ui.GenerativeUiRawNode] = Array::make(
    1025,
    @generative_ui.GenerativeUiRawNode::Text(value="x"),
  )
  let wide_candidate = @generative_ui.GenerativeUiRawNode::Component(
    name="stack",
    attributes=[],
    children=too_many_children,
  )
  match
    @generative_ui.GenerativeUiCandidate::validate(
      raw=wide_candidate,
      capabilities~,
    ) {
    Ok(_) => fail("wide candidates must be rejected")
    Err(diagnostics) =>
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::LimitExceeded,
        ),
        content="true",
      )
  }

  let long_text = @generative_ui.GenerativeUiRawNode::Text(
    value=String::repeat("x", 8193),
  )
  match
    @generative_ui.GenerativeUiCandidate::validate(raw=long_text, capabilities~) {
    Ok(_) => fail("long candidate strings must be rejected")
    Err(diagnostics) =>
      inspect(
        candidate_diagnostics_contain(
          diagnostics,
          @generative_ui.GenerativeUiDiagnosticKind::LimitExceeded,
        ),
        content="true",
      )
  }
}
