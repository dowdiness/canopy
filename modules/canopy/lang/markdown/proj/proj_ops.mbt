///| Projection operations and semantic equality for `@markdown.Node` (`dowdiness/markdown/ir`).
///
/// Ported from Loom `277544f:examples/markdown/proj_traits.mbt` so kind tags,
/// labels, placeholders, and unparse outputs stay aligned with the legacy
/// `Block` surface while handling `#non_exhaustive` `@markdown.View` arms
/// conservatively.

///|
fn inline_markdown_text_to(
  nodes : ArrayView[@markdown.Node],
  buf : StringBuilder,
) -> Unit {
  for node in nodes {
    match node.view() {
      @markdown.View::Text(value~) => buf.write_string(value)
      @markdown.View::Strong => {
        buf.write_string("**")
        inline_markdown_text_to(node.children()[:], buf)
        buf.write_string("**")
      }
      @markdown.View::Emphasis => {
        buf.write_string("*")
        inline_markdown_text_to(node.children()[:], buf)
        buf.write_string("*")
      }
      @markdown.View::InlineCode(value~) => {
        buf.write_string("`")
        buf.write_string(value)
        buf.write_string("`")
      }
      @markdown.View::Link(destination~, ..) => {
        buf.write_string("[")
        inline_markdown_text_to(node.children()[:], buf)
        buf.write_string("](")
        buf.write_string(destination)
        buf.write_string(")")
      }
      @markdown.View::Image(destination~, ..) => {
        buf.write_string("![")
        inline_markdown_text_to(node.children()[:], buf)
        buf.write_string("](")
        buf.write_string(destination)
        buf.write_string(")")
      }
      @markdown.View::Autolink(display~, ..) => {
        buf.write_string("<")
        buf.write_string(display)
        buf.write_string(">")
      }
      @markdown.View::InlineHtml(value~) => buf.write_string(value)
      @markdown.View::SoftBreak | @markdown.View::HardBreak(..) =>
        buf.write_string("\n")
      @markdown.View::Unsupported(message~) => {
        buf.write_string("<error: ")
        buf.write_string(message)
        buf.write_string(">")
      }
      @markdown.View::Recovered(value~) | @markdown.View::Raw(value~) =>
        buf.write_string(value)
      _ => inline_markdown_text_to(node.children()[:], buf)
    }
  }
}

///|
fn inline_markdown_text(nodes : ArrayView[@markdown.Node]) -> String {
  let buf = StringBuilder()
  inline_markdown_text_to(nodes, buf)
  buf.to_string()
}

///|
fn plain_inline_text_to(
  nodes : ArrayView[@markdown.Node],
  buf : StringBuilder,
) -> Unit {
  for node in nodes {
    match node.view() {
      @markdown.View::Text(value~) => buf.write_string(value)
      @markdown.View::Strong
      | @markdown.View::Emphasis
      | @markdown.View::Link(..)
      | @markdown.View::Image(..) =>
        plain_inline_text_to(node.children()[:], buf)
      @markdown.View::InlineCode(value~) => buf.write_string(value)
      @markdown.View::Autolink(display~, ..) => buf.write_string(display)
      @markdown.View::InlineHtml(value~) => buf.write_string(value)
      @markdown.View::SoftBreak | @markdown.View::HardBreak(..) =>
        buf.write_string("\n")
      @markdown.View::Recovered(value~) | @markdown.View::Raw(value~) =>
        buf.write_string(value)
      @markdown.View::Unsupported(message~) => buf.write_string(message)
      _ => plain_inline_text_to(node.children()[:], buf)
    }
  }
}

///|
/// Render inline nodes as plain text with Markdown emphasis/link markers stripped.
pub fn plain_inline_text(nodes : ArrayView[@markdown.Node]) -> String {
  let buf = StringBuilder()
  plain_inline_text_to(nodes, buf)
  buf.to_string()
}

///|
fn list_item_inline_text(node : @markdown.Node) -> String {
  match node.children()[:] {
    [first] if first.view() is @markdown.View::Paragraph =>
      inline_markdown_text(first.children()[:])
    children => children.iter().map(unparse_node).collect().join("\n")
  }
}

///|
fn truncate_with_ellipsis(text : String, max_len : Int32) -> String {
  if text.length() > max_len {
    text[:max_len].to_owned() + "..."
  } else {
    text
  }
}

///|
fn ordered_marker_text(
  marker : @markdown.OrderedListMarker?,
  fallback_start : Int32,
  fallback_delimiter : @markdown.OrderedListDelimiter,
) -> String {
  match marker {
    Some(marker) => marker.text()
    None => fallback_start.to_string() + fallback_delimiter.text()
  }
}

///|
fn unparse_node(node : @markdown.Node) -> String {
  match node.view() {
    @markdown.View::Document =>
      node.children().iter().map(unparse_node).collect().join("\n\n")
    @markdown.View::Heading(depth~) =>
      "#".repeat(depth) + " " + inline_markdown_text(node.children()[:])
    @markdown.View::Paragraph => inline_markdown_text(node.children()[:])
    @markdown.View::BlockQuote =>
      node
      .children()
      .iter()
      .map(child => "> " + unparse_node(child))
      .collect()
      .join("\n")
    @markdown.View::UnorderedList(..) =>
      node.children().iter().map(unparse_node).collect().join("\n")
    @markdown.View::OrderedList(marker~, ..) => {
      let start = match marker {
        Some(m) => m.start()
        None => 1
      }
      let delimiter = match marker {
        Some(m) => m.delimiter()
        None => @markdown.OrderedListDelimiter::Period
      }
      node
      .children()
      .iter()
      .mapi((index, item) => {
        match item.view() {
          @markdown.View::OrderedListItem(marker=item_marker, ..) =>
            ordered_marker_text(item_marker, start + index, delimiter) +
            " " +
            list_item_inline_text(item)
          _ => unparse_node(item)
        }
      })
      .collect()
      .join("\n")
    }
    @markdown.View::ListItem(..) => "- " + list_item_inline_text(node)
    @markdown.View::OrderedListItem(marker~, ..) =>
      ordered_marker_text(marker, 1, @markdown.OrderedListDelimiter::Period) +
      " " +
      list_item_inline_text(node)
    @markdown.View::CodeBlock(kind=Indented, value~) =>
      value
      .split("\n")
      .map(line => if line.is_empty() { "" } else { "    \{line}" })
      .collect()
      .join("\n")
    @markdown.View::CodeBlock(kind=Fenced(info~, closed~), value~) => {
      let mut max_run = 0
      let mut cur_run = 0
      for i = 0; i < value.length(); i = i + 1 {
        match value.code_unit_at(i).to_char() {
          Some('`') => {
            cur_run = cur_run + 1
            if cur_run > max_run {
              max_run = cur_run
            }
          }
          _ => cur_run = 0
        }
      }
      let fence_width = if max_run >= 3 { max_run + 1 } else { 3 }
      let fence = "`".repeat(fence_width)
      let info_str = info.unwrap_or("")
      if closed {
        "\{fence}\{info_str}\n\{value}\n\{fence}"
      } else {
        "\{fence}\{info_str}\n\{value}"
      }
    }
    @markdown.View::HtmlBlock(value~) => value
    @markdown.View::ThematicBreak => "---"
    @markdown.View::Unsupported(message~) => "<error: " + message + ">"
    @markdown.View::Recovered(value~) | @markdown.View::Raw(value~) => value
    _ => inline_markdown_text([node][:])
  }
}

///|
/// How generic projection code reads `@markdown.Node` kinds.
pub let markdown_ops : @core.ProjKindOps[@markdown.Node] = @core.ProjKindOps(
  same_kind=(left, right) => {
    match (left.view(), right.view()) {
      (@markdown.View::Document, @markdown.View::Document) => true
      (@markdown.View::Heading(depth=a), @markdown.View::Heading(depth=b)) =>
        a == b
      (@markdown.View::Paragraph, @markdown.View::Paragraph) => true
      (@markdown.View::BlockQuote, @markdown.View::BlockQuote) => true
      (@markdown.View::UnorderedList(..), @markdown.View::UnorderedList(..)) =>
        true
      (@markdown.View::OrderedList(..), @markdown.View::OrderedList(..)) => true
      (@markdown.View::ListItem(..), @markdown.View::ListItem(..)) => true
      (@markdown.View::OrderedListItem(..), @markdown.View::OrderedListItem(..)) =>
        true
      (
        @markdown.View::CodeBlock(kind=Indented, ..),
        @markdown.View::CodeBlock(kind=Indented, ..),
      ) => true
      (
        @markdown.View::CodeBlock(kind=Fenced(info=a, closed=_), ..),
        @markdown.View::CodeBlock(kind=Fenced(info=b, closed=_), ..),
      ) => a == b
      (@markdown.View::HtmlBlock(..), @markdown.View::HtmlBlock(..)) => true
      (@markdown.View::ThematicBreak, @markdown.View::ThematicBreak) => true
      (@markdown.View::Recovered(..), @markdown.View::Recovered(..)) => true
      (@markdown.View::Unsupported(..), @markdown.View::Unsupported(..)) => true
      (@markdown.View::Raw(..), @markdown.View::Raw(..)) => true
      _ => false
    }
  },
  kind_tag=node => {
    match node.view() {
      @markdown.View::Document => "Document"
      @markdown.View::Heading(depth~) => "H" + depth.to_string()
      @markdown.View::Paragraph => "Paragraph"
      @markdown.View::BlockQuote => "BlockQuote"
      @markdown.View::UnorderedList(..) => "List"
      @markdown.View::OrderedList(..) => "OrderedList"
      @markdown.View::ListItem(..) => "UnorderedListItem"
      @markdown.View::OrderedListItem(..) => "OrderedListItem"
      @markdown.View::CodeBlock(kind=Fenced(info=Some(info), ..), ..) =>
        "Code(\{info})"
      @markdown.View::CodeBlock(..) => "Code"
      @markdown.View::HtmlBlock(..) => "HtmlBlock"
      @markdown.View::ThematicBreak => "ThematicBreak"
      @markdown.View::Recovered(..)
      | @markdown.View::Unsupported(..)
      | @markdown.View::Raw(..) => "Error"
      _ => "Node"
    }
  },
  label=node => {
    match node.view() {
      @markdown.View::Document =>
        "[" + node.children().length().to_string() + " blocks]"
      @markdown.View::Heading(..) => inline_markdown_text(node.children()[:])
      @markdown.View::Paragraph =>
        truncate_with_ellipsis(inline_markdown_text(node.children()[:]), 40)
      @markdown.View::UnorderedList(..) | @markdown.View::OrderedList(..) =>
        "[" + node.children().length().to_string() + " items]"
      @markdown.View::ListItem(..) | @markdown.View::OrderedListItem(..) =>
        list_item_inline_text(node)
      @markdown.View::CodeBlock(value~, ..) => truncate_with_ellipsis(value, 30)
      @markdown.View::HtmlBlock(value~) => truncate_with_ellipsis(value, 40)
      @markdown.View::BlockQuote =>
        truncate_with_ellipsis(unparse_node(node), 40)
      @markdown.View::ThematicBreak => "---"
      @markdown.View::Unsupported(message~) => "Error: " + message
      @markdown.View::Recovered(value~) | @markdown.View::Raw(value~) =>
        "Error: " + value
      _ => ""
    }
  },
  placeholder=_ => "...",
  unparse=unparse_node,
  is_error=node => node.view() is (Recovered(..) | Unsupported(..) | Raw(..)),
)

///|
fn task_checked(task : @markdown.Task?) -> Bool? {
  match task {
    Some(t) => Some(t.checked)
    None => None
  }
}

///|
/// Semantic equality over `@markdown.Node` ignoring all source `Origin` offsets.
/// When `ignore_ordered_item_marker` is true, ordered-list item markers are
/// ignored at the current node (used when comparing move payloads that renumber).
pub fn node_semantic_eq(
  left : @markdown.Node,
  right : @markdown.Node,
  ignore_ordered_item_marker~ : Bool = false,
) -> Bool {
  let view_eq = match (left.view(), right.view()) {
    (@markdown.View::Document, @markdown.View::Document) => true
    (@markdown.View::Heading(depth=ld), @markdown.View::Heading(depth=rd)) =>
      ld == rd
    (@markdown.View::Paragraph, @markdown.View::Paragraph) => true
    (@markdown.View::BlockQuote, @markdown.View::BlockQuote) => true
    (
      @markdown.View::UnorderedList(spread=ls, marker=lm),
      @markdown.View::UnorderedList(spread=rs, marker=rm),
    ) => ls == rs && lm == rm
    (
      @markdown.View::OrderedList(spread=ls, marker=lm),
      @markdown.View::OrderedList(spread=rs, marker=rm),
    ) => ls == rs && lm == rm
    (
      @markdown.View::ListItem(spread=ls, marker=lm, task=lt),
      @markdown.View::ListItem(spread=rs, marker=rm, task=rt),
    ) => ls == rs && lm == rm && task_checked(lt) == task_checked(rt)
    (
      @markdown.View::OrderedListItem(spread=ls, marker=lm, task=lt),
      @markdown.View::OrderedListItem(spread=rs, marker=rm, task=rt),
    ) =>
      if ignore_ordered_item_marker {
        task_checked(lt) == task_checked(rt)
      } else {
        ls == rs && lm == rm && task_checked(lt) == task_checked(rt)
      }
    (
      @markdown.View::CodeBlock(kind=lk, value=lv),
      @markdown.View::CodeBlock(kind=rk, value=rv),
    ) => lk == rk && lv == rv
    (@markdown.View::HtmlBlock(value=lv), @markdown.View::HtmlBlock(value=rv)) =>
      lv == rv
    (@markdown.View::ThematicBreak, @markdown.View::ThematicBreak) => true
    (@markdown.View::Text(value=lv), @markdown.View::Text(value=rv)) => lv == rv
    (@markdown.View::Strong, @markdown.View::Strong) => true
    (@markdown.View::Emphasis, @markdown.View::Emphasis) => true
    (@markdown.View::InlineCode(value=lv), @markdown.View::InlineCode(value=rv)) =>
      lv == rv
    (
      @markdown.View::Link(destination=ld, title=lt, surface=ls),
      @markdown.View::Link(destination=rd, title=rt, surface=rs),
    ) => ld == rd && lt == rt && ls.form == rs.form
    (
      @markdown.View::Image(destination=ld, title=lt, surface=ls),
      @markdown.View::Image(destination=rd, title=rt, surface=rs),
    ) => ld == rd && lt == rt && ls.form == rs.form
    (
      @markdown.View::Autolink(kind=lk, display=ld, destination=ldest, ..),
      @markdown.View::Autolink(kind=rk, display=rd, destination=rdest, ..),
    ) => lk == rk && ld == rd && ldest == rdest
    (@markdown.View::InlineHtml(value=lv), @markdown.View::InlineHtml(value=rv)) =>
      lv == rv
    (@markdown.View::SoftBreak, @markdown.View::SoftBreak) => true
    (
      @markdown.View::HardBreak(surface=ls),
      @markdown.View::HardBreak(surface=rs),
    ) => ls == rs
    (
      @markdown.View::Unsupported(message=lm),
      @markdown.View::Unsupported(message=rm),
    ) => lm == rm
    (@markdown.View::Raw(value=lv), @markdown.View::Raw(value=rv)) => lv == rv
    (@markdown.View::Recovered(value=lv), @markdown.View::Recovered(value=rv)) =>
      lv == rv
    _ => false
  }
  if !view_eq {
    return false
  }
  let left_children = left.children()
  let right_children = right.children()
  if left_children.length() != right_children.length() {
    return false
  }
  for i in 0..<left_children.length() {
    if !node_semantic_eq(
        left_children[i],
        right_children[i],
        ignore_ordered_item_marker=false,
      ) {
      return false
    }
  }
  true
}

///|
/// Semantic payload equality for move matching: ignores source `Origin` offsets
/// and ordered-list item markers (which renumber on move).
pub fn node_move_payload_eq(
  left : @markdown.Node,
  right : @markdown.Node,
) -> Bool {
  node_semantic_eq(left, right, ignore_ordered_item_marker=true)
}
