// ViewUpdater: Computes incremental view patches by diffing ViewNode trees.

///|
#derive(Debug)
priv struct RegisteredDiagnosticFix {
  id : Int32
  fix : @diagnostic.DiagnosticFix
}

///|
fn RegisteredDiagnosticFix::RegisteredDiagnosticFix(
  id : Int32,
  fix : @diagnostic.DiagnosticFix,
) -> RegisteredDiagnosticFix {
  { id, fix, }
}

///|
#derive(Debug)
priv struct DiagnosticFixEntry {
  diagnostic_id : Int32
  fixes : Array[RegisteredDiagnosticFix]
}

///|
#derive(Debug)
priv struct DiagnosticSnapshot {
  snapshot_id : Int32
  source_id : @diagnostic.SourceId
  version : @text.Version
  entries : Array[DiagnosticFixEntry]
}

///|
priv struct PublishedDiagnostic {
  id : Int32
  diagnostic : @diagnostic.Diagnostic
  rendered_message : String?
  fixes : Array[RegisteredDiagnosticFix]
}

///|
fn PublishedDiagnostic::PublishedDiagnostic(
  id : Int32,
  diagnostic : @diagnostic.Diagnostic,
  rendered_message : String?,
  fixes : Array[RegisteredDiagnosticFix],
) -> PublishedDiagnostic {
  { id, diagnostic, rendered_message, fixes, }
}

///|
#derive(Debug)
struct ViewUpdateState {
  mut previous : @protocol.ViewNode?
  mut previous_decorations : Array[@protocol.Decoration]?
  mut had_errors : Bool
  mut next_diagnostic_snapshot_id : Int32
  mut diagnostic_snapshot : DiagnosticSnapshot?
}

///|
pub fn ViewUpdateState::ViewUpdateState() -> ViewUpdateState {
  {
    previous: None,
    previous_decorations: None,
    had_errors: false,
    next_diagnostic_snapshot_id: 0,
    diagnostic_snapshot: None,
  }
}

///|
pub impl Default for ViewUpdateState with fn default() {
  ViewUpdateState()
}

///|
/// Diff `current` against the previously published view tree and update
/// internal snapshot state. When `decorations` or `diagnostics` are supplied,
/// emit `SetDecorations` / `SetDiagnostics` patches only when changed.
pub fn ViewUpdateState::compute_patches(
  self : ViewUpdateState,
  current : @protocol.ViewNode?,
  decorations? : Array[@protocol.Decoration],
  diagnostics? : Array[@protocol.Diagnostic],
) -> Array[@protocol.ViewPatch] {
  let patches : Array[@protocol.ViewPatch] = []
  match (self.previous, current) {
    (None, None) => patches.push(@protocol.ViewPatch::FullTree(root=None))
    (None, Some(curr)) =>
      patches.push(@protocol.ViewPatch::FullTree(root=Some(curr)))
    (Some(_), None) => patches.push(@protocol.ViewPatch::FullTree(root=None))
    (Some(prev), Some(curr)) => diff_view_nodes(prev, curr, patches)
  }
  match decorations {
    Some(current_decorations) => {
      match self.previous_decorations {
        Some(prev) if prev == current_decorations => ()
        _ =>
          if !current_decorations.is_empty() ||
            self.previous_decorations is Some(_) {
            patches.push(
              @protocol.ViewPatch::SetDecorations(
                decorations=current_decorations,
              ),
            )
          }
      }
      self.previous_decorations = Some(current_decorations)
    }
    None => ()
  }
  match diagnostics {
    Some(current_diagnostics) =>
      if !current_diagnostics.is_empty() {
        patches.push(
          @protocol.ViewPatch::SetDiagnostics(diagnostics=current_diagnostics),
        )
        self.had_errors = true
      } else if self.had_errors {
        patches.push(@protocol.ViewPatch::SetDiagnostics(diagnostics=[]))
        self.had_errors = false
      }
    None => ()
  }
  self.previous = current
  patches
}

///|
fn diagnostic_protocol_severity(
  severity : @diagnostic.DiagnosticSeverity,
) -> @protocol.Severity {
  match severity {
    @diagnostic.DiagnosticSeverity::Error => @protocol.SevError
    @diagnostic.DiagnosticSeverity::Warning => @protocol.SevWarning
    @diagnostic.DiagnosticSeverity::Info => @protocol.SevInfo
    @diagnostic.DiagnosticSeverity::Hint => @protocol.SevHint
  }
}

///|
fn diagnostic_fix_applicability(
  applicability : @diagnostic.FixApplicability,
) -> String {
  match applicability {
    @diagnostic.FixApplicability::Always => "always"
    @diagnostic.FixApplicability::MaybeIncorrect => "maybe_incorrect"
  }
}

///|
fn current_source_diagnostic_fixes(
  source_id : @diagnostic.SourceId,
  diagnostic : @diagnostic.Diagnostic,
) -> Array[RegisteredDiagnosticFix] {
  let fixes : Array[@diagnostic.DiagnosticFix] = diagnostic.fixes
    .iter()
    .collect()
  fixes
  .mapi((id, fix) => RegisteredDiagnosticFix(id, fix))
  .filter(registered => registered.fix.source_id == source_id)
}

///|
priv struct CurrentSourceResolver {
  source_id : @diagnostic.SourceId
  snapshot : @diagnostic.SourceSnapshot
}

///|
impl @diagnostic.SourceResolver for CurrentSourceResolver with fn resolve_source(
  self,
  requested_source_id,
) {
  if requested_source_id == self.source_id {
    Some(self.snapshot)
  } else {
    None
  }
}

///|
fn diagnostic_source_resolver(
  source_id : @diagnostic.SourceId,
  source : String,
) -> CurrentSourceResolver {
  { source_id, snapshot: @diagnostic.SourceSnapshot("<input>", source), }
}

///|
fn protocol_diagnostic_rows(
  source_id : @diagnostic.SourceId,
  snapshot_id : Int32,
  published : PublishedDiagnostic,
) -> Iter[@protocol.Diagnostic] {
  let diagnostic = published.diagnostic
  let severity = diagnostic_protocol_severity(diagnostic.severity)
  let code = diagnostic.code.map(code => code.0)
  let summaries = published.fixes.map(registered => {
    @protocol.DiagnosticFixSummary(
      id=registered.id,
      title=registered.fix.title,
      applicability=diagnostic_fix_applicability(registered.fix.applicability),
    )
  })
  let has_actions = published.rendered_message is Some(_) &&
    !summaries.is_empty()
  let message = published.rendered_message.unwrap_or(diagnostic.message)
  let protocol_diagnostic = (from, to) => {
    let protocol_snapshot_id : Int32? = if has_actions {
      Some(snapshot_id)
    } else {
      None
    }
    let protocol_diagnostic_id : Int32? = if has_actions {
      Some(published.id)
    } else {
      None
    }
    @protocol.Diagnostic(
      from~,
      to~,
      severity~,
      message~,
      code?,
      snapshot_id?=protocol_snapshot_id,
      diagnostic_id?=protocol_diagnostic_id,
      fixes=if has_actions { summaries.copy() } else { [] },
    )
  }
  let labels = diagnostic.labels
  if labels.is_empty() {
    Iter::singleton(protocol_diagnostic(0, 0))
  } else {
    labels
    .iter()
    .filter(label => {
      label.style == @diagnostic.LabelStyle::Primary &&
      label.span.source_id == source_id
    })
    .map(label => {
      let range = label.span.range
      protocol_diagnostic(range.start.value, range.end.value)
    })
  }
}

///|
fn[T] ViewUpdateState::publish_diagnostics(
  self : ViewUpdateState,
  editor : SyncEditor[T],
  diagnostics : @loom.DiagnosticSet,
) -> Array[@protocol.Diagnostic] raise Failure {
  if diagnostics.is_empty() {
    self.diagnostic_snapshot = None
    return []
  }
  let snapshot_id = self.next_diagnostic_snapshot_id
  self.next_diagnostic_snapshot_id += 1
  let source_id = editor.parser_source_id()
  let source = editor.get_text()
  let resolver = diagnostic_source_resolver(source_id, source)
  let published = diagnostics
    .iter()
    .collect()
    .mapi((id, diagnostic) => {
      let rendered_message : String? = Some(diagnostic.render(resolver)) catch {
        _ => None
      }
      let fixes = match rendered_message {
        Some(_) => current_source_diagnostic_fixes(source_id, diagnostic)
        None => []
      }
      PublishedDiagnostic(id, diagnostic, rendered_message, fixes)
    })
  let entries = published
    .iter()
    .filter(item => !item.fixes.is_empty())
    .map(item => { diagnostic_id: item.id, fixes: item.fixes, })
    .to_array()
  self.diagnostic_snapshot = Some({
    snapshot_id,
    source_id,
    version: editor.get_version(),
    entries,
  })
  published
  .iter()
  .flat_map(item => protocol_diagnostic_rows(source_id, snapshot_id, item))
  .to_array()
}

///|
pub fn[T] ViewUpdateState::apply_diagnostic_fix(
  self : ViewUpdateState,
  editor : SyncEditor[T],
  snapshot_id~ : Int32,
  diagnostic_id~ : Int32,
  fix_id~ : Int32,
  timestamp_ms~ : Int32,
) -> Bool raise Failure {
  guard snapshot_id >= 0 && diagnostic_id >= 0 && fix_id >= 0 else {
    return false
  }
  guard self.diagnostic_snapshot is Some(snapshot) else { return false }
  guard snapshot.snapshot_id == snapshot_id &&
    snapshot.source_id == editor.parser_source_id() &&
    snapshot.version == editor.get_version() else {
    return false
  }
  guard snapshot.entries.search_by(entry => entry.diagnostic_id == diagnostic_id)
    is Some(diagnostic_index) else {
    return false
  }
  let entry = snapshot.entries[diagnostic_index]
  guard entry.fixes.search_by(registered => registered.id == fix_id)
    is Some(fix_index) else {
    return false
  }
  let registered = entry.fixes[fix_index]
  guard editor.apply_diagnostic_fix_candidate(
    snapshot.source_id,
    registered.fix,
    timestamp_ms,
  ) else {
    return false
  }
  self.diagnostic_snapshot = None
  true
}

///|
pub fn[T] SyncEditor::get_view_tree(
  self : SyncEditor[T],
) -> @protocol.ViewNode? raise Failure {
  match self.get_proj_node() {
    Some(proj_node) => {
      let source_map = self.get_source_map()
      let source_text = Some(self.get_text())
      let annotations = match self.projection.capabilities.get_annotations {
        Some(get_ann) => get_ann()
        None => Map([])
      }
      match self.projection.capabilities.to_view_node {
        Some(convert) =>
          Some(convert(proj_node, source_map, annotations, source_text))
        None =>
          Some(
            @protocol.proj_to_view_node(
              self.projection.capabilities.ops,
              proj_node,
              source_map,
              source_text~,
              annotations~,
            ),
          )
      }
    }
    None => None
  }
}

///|
/// Narrow Loom diagnostics to the existing current-document protocol shape.
/// Label and diagnostic order are preserved. A truly locationless diagnostic
/// keeps the compatibility `0..0` range; labeled diagnostics emit only primary
/// labels belonging to `source_id`.
pub fn project_diagnostics_for_source(
  source_id : @diagnostic.SourceId,
  diagnostics : @loom.DiagnosticSet,
) -> Array[@protocol.Diagnostic] {
  diagnostics
  .items()
  .iter()
  .flat_map(diagnostic => {
    let severity = diagnostic_protocol_severity(diagnostic.severity)
    let code = diagnostic.code.map(code => code.0)
    let protocol_diagnostic = (from, to) => {
      @protocol.Diagnostic(
        from~,
        to~,
        severity~,
        message=diagnostic.message,
        code?,
      )
    }
    let labels = diagnostic.labels
    if labels.is_empty() {
      Iter::singleton(protocol_diagnostic(0, 0))
    } else {
      labels
      .iter()
      .filter(label => {
        label.style == @diagnostic.LabelStyle::Primary &&
        label.span.source_id == source_id
      })
      .map(label => {
        let range = label.span.range
        protocol_diagnostic(range.start.value, range.end.value)
      })
    }
  })
  .to_array()
}

///|
/// Combine diagnostics only when every input belongs to the current source
/// snapshot. The returned set owns its collection and preserves parser-first
/// producer order.
fn merge_current_diagnostics(
  editor_source : String,
  parser_source : String,
  parser_diagnostics : @loom.DiagnosticSet,
  semantic_snapshot : (String, @loom.DiagnosticSet)?,
) -> @loom.DiagnosticSet {
  if editor_source != parser_source {
    return @loom.DiagnosticSet::empty()
  }
  match semantic_snapshot {
    Some((semantic_source, semantic_diagnostics)) if semantic_source ==
      parser_source => {
      let merged : Array[@diagnostic.Diagnostic] = parser_diagnostics
        .iter()
        .collect()
      merged.append(semantic_diagnostics.iter().collect())
      @loom.DiagnosticSet(merged)
    }
    _ => parser_diagnostics
  }
}

///|
pub fn[T] ViewUpdateState::compute_view_patches(
  self : ViewUpdateState,
  editor : SyncEditor[T],
) -> Array[@protocol.ViewPatch] raise Failure {
  let current = editor.get_view_tree()
  let decorations = match editor.projection.capabilities.get_decorations {
    Some(get_decos) => get_decos()
    None => []
  }
  let parser_snapshot = editor.parser_snapshot().read_or_abort()
  let semantic_snapshot = match editor.projection.capabilities.get_diagnostics {
    Some(get_diagnostics) => get_diagnostics()
    None => None
  }
  let current_diagnostics = merge_current_diagnostics(
    editor.get_text(),
    parser_snapshot.source,
    parser_snapshot.diagnostics,
    semantic_snapshot,
  )
  let diagnostics = self.publish_diagnostics(editor, current_diagnostics)
  self.compute_patches(current, decorations~, diagnostics~)
}

///|
fn diff_view_nodes(
  prev : @protocol.ViewNode,
  curr : @protocol.ViewNode,
  patches : Array[@protocol.ViewPatch],
) -> Unit {
  // If node identity changed at this position (e.g., a new block was inserted
  // shifting siblings), emit ReplaceNode so the frontend gets the correct ID.
  if prev.id != curr.id {
    patches.push(@protocol.ViewPatch::ReplaceNode(node_id=prev.id, node=curr))
    return
  }
  if prev.kind_tag != curr.kind_tag {
    patches.push(@protocol.ViewPatch::ReplaceNode(node_id=prev.id, node=curr))
    return
  }
  // token_spans changes require ReplaceNode because UpdateNode doesn't carry spans
  if prev.token_spans != curr.token_spans {
    patches.push(@protocol.ViewPatch::ReplaceNode(node_id=prev.id, node=curr))
    return
  }
  // annotation changes require ReplaceNode because UpdateNode doesn't carry annotations
  if prev.annotations != curr.annotations {
    patches.push(@protocol.ViewPatch::ReplaceNode(node_id=prev.id, node=curr))
    return
  }
  if prev.label != curr.label ||
    prev.css_class != curr.css_class ||
    prev.text != curr.text {
    patches.push(
      @protocol.ViewPatch::UpdateNode(
        node_id=curr.id,
        label=curr.label,
        css_class=curr.css_class,
        text=curr.text,
      ),
    )
  }
  let prev_len = prev.children.length()
  let curr_len = curr.children.length()
  let min_len = if prev_len < curr_len { prev_len } else { curr_len }
  for i in 0..<min_len {
    diff_view_nodes(prev.children[i], curr.children[i], patches)
  }
  if curr_len > prev_len {
    for i in prev_len..<curr_len {
      patches.push(
        @protocol.ViewPatch::InsertChild(
          parent_id=curr.id,
          index=i,
          child=curr.children[i],
        ),
      )
    }
  }
  // Remove from end to start for stable indices
  if prev_len > curr_len {
    for i = prev_len - 1; i >= curr_len; i = i - 1 {
      patches.push(
        @protocol.ViewPatch::RemoveChild(
          parent_id=curr.id,
          index=i,
          child_id=prev.children[i].id,
        ),
      )
    }
  }
}
