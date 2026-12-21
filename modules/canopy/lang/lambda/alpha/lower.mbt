///|
pub fn lower_root(
  root : @core.ProjNode[@ast.Term],
  graph : @scope.ScopeGraph,
) -> AlphaTerm {
  let binders = source_binders(graph)
  lower_node(root, graph, binders)
}

///|
fn source_binders(graph : @scope.ScopeGraph) -> Map[@core.NodeId, Binder] {
  Map::from_iter(
    graph.decls
    .mapi((i, decl) => {
      (
        decl.node_id,
        {
          id: BinderId(i),
          hint: decl.name,
          origin: SourceDecl(node_id=decl.node_id, hint=decl.name),
        },
      )
    })
    .iter(),
  )
}

///|
fn generated_binder(hint : String, salt : Int32) -> Binder {
  { id: BinderId(-1 - salt), hint, origin: Generated(salt), }
}

///|
fn binder_for_node(
  binders : Map[@core.NodeId, Binder],
  node : @core.ProjNode[@ast.Term],
  hint : String,
) -> Binder {
  binders
  .get(node.id())
  .map_or(generated_binder(hint, node.node_id), binder => binder)
}

///|
fn lower_ref(
  node : @core.ProjNode[@ast.Term],
  graph : @scope.ScopeGraph,
  binders : Map[@core.NodeId, Binder],
  name : String,
) -> AlphaTerm {
  @scope.declaration(graph, node.id()).map_or(
    Var(Free({ name, origin: SourceVar, })),
    decl => {
      binders
      .get(decl.node_id)
      .map_or(
        Error("resolved reference without lowered binder: " + decl.name),
        binder => Var(Bound(binder.id)),
      )
    },
  )
}

///|
fn lower_child_or_error(
  node : @core.ProjNode[@ast.Term],
  graph : @scope.ScopeGraph,
  binders : Map[@core.NodeId, Binder],
  index : Int32,
  label : String,
) -> AlphaTerm {
  node.children
  .get(index)
  .map_or(Error("missing " + label), child => lower_node(child, graph, binders))
}

///|
fn lower_let_def_child(
  node : @core.ProjNode[@ast.Term],
  graph : @scope.ScopeGraph,
  binders : Map[@core.NodeId, Binder],
  hint : String,
) -> (Binder, AlphaTerm) {
  let binder = binder_for_node(binders, node, hint)
  let init = lower_child_or_error(
    node, graph, binders, 0, "let definition init",
  )
  (binder, init)
}

///|
fn lower_module(
  node : @core.ProjNode[@ast.Term],
  defs : ReadOnlyArray[(String, @ast.Term)],
  graph : @scope.ScopeGraph,
  binders : Map[@core.NodeId, Binder],
) -> AlphaTerm {
  let lowered_defs : Array[(Binder, AlphaTerm)] = []
  for i, def in defs {
    lowered_defs.push(
      node.children
      .get(i)
      .map_or(
        (generated_binder(def.0, i), Error("missing module definition child")),
        child => lower_let_def_child(child, graph, binders, def.0),
      ),
    )
  }
  let body = lower_child_or_error(
    node,
    graph,
    binders,
    defs.length(),
    "module body",
  )
  Module(lowered_defs, body)
}

///|
fn lower_node(
  node : @core.ProjNode[@ast.Term],
  graph : @scope.ScopeGraph,
  binders : Map[@core.NodeId, Binder],
) -> AlphaTerm {
  match node.kind {
    @ast.Term::Int(value) => Int(value)
    @ast.Term::Unit => Unit
    @ast.Term::Var(name) => lower_ref(node, graph, binders, name)
    // `Unbound` is an explicit unresolved editor term. Keep it free even if the
    // scope graph has a same-name declaration, so display reify can preserve the
    // diagnostic-oriented `Unbound` origin.
    @ast.Term::Unbound(name) => Var(Free({ name, origin: SourceUnbound, }))
    @ast.Term::Lam(name, _) => {
      let binder = binder_for_node(binders, node, name)
      Lam(binder, lower_child_or_error(node, graph, binders, 0, "lambda body"))
    }
    @ast.Term::App(_, _) =>
      App(
        lower_child_or_error(node, graph, binders, 0, "application function"),
        lower_child_or_error(node, graph, binders, 1, "application argument"),
      )
    @ast.Term::Bop(op, _, _) =>
      Bop(
        op,
        lower_child_or_error(node, graph, binders, 0, "binary lhs"),
        lower_child_or_error(node, graph, binders, 1, "binary rhs"),
      )
    @ast.Term::If(_, _, _) =>
      If(
        lower_child_or_error(node, graph, binders, 0, "if condition"),
        lower_child_or_error(node, graph, binders, 1, "if then branch"),
        lower_child_or_error(node, graph, binders, 2, "if else branch"),
      )
    @ast.Term::LetDef(name, _) => {
      let binder = binder_for_node(binders, node, name)
      LetDef(
        binder,
        lower_child_or_error(node, graph, binders, 0, "let definition init"),
      )
    }
    @ast.Term::Module(defs, _) => lower_module(node, defs, graph, binders)
    @ast.Term::Error(message) => Error(message)
    @ast.Term::Hole(index) => Hole(index)
  }
}
