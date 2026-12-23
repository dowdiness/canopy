///|
priv enum RenderPosition {
  Flow
  Phrasing
}

///|
fn plain_text(node : @markdown.Node) -> String {
  match node.view() {
    @markdown.View::Text(value~)
    | @markdown.View::InlineHtml(value~)
    | @markdown.View::Raw(value~) => value
    @markdown.View::Autolink(display~, ..) => display
    @markdown.View::InlineCode(value~) | @markdown.View::HtmlBlock(value~) =>
      value
    @markdown.View::HardBreak(..) | @markdown.View::SoftBreak => "\n"
    @markdown.View::Unsupported(message~) => message
    @markdown.View::Recovered(value~) => value
    @markdown.View::ThematicBreak => ""
    @markdown.View::CodeBlock(value~, ..) => value
    @markdown.View::Document
    | @markdown.View::Heading(..)
    | @markdown.View::Paragraph
    | @markdown.View::BlockQuote
    | @markdown.View::UnorderedList(..)
    | @markdown.View::OrderedList(..)
    | @markdown.View::ListItem(..)
    | @markdown.View::OrderedListItem(..)
    | @markdown.View::Strong
    | @markdown.View::Emphasis
    | @markdown.View::Link(..)
    | @markdown.View::Image(..) =>
      node.children().iter().map(plain_text).collect().join("")
    @markdown.View::.. => ""
  }
}

///|
fn link_form(form : @markdown.LinkReferenceForm) -> String {
  match form {
    @markdown.LinkReferenceForm::Inline => "inline"
    @markdown.LinkReferenceForm::FullReference => "full-reference"
    @markdown.LinkReferenceForm::CollapsedReference => "collapsed-reference"
    @markdown.LinkReferenceForm::ShortcutReference => "shortcut-reference"
  }
}

///|
fn unordered_marker(marker : @markdown.UnorderedListMarker?) -> String {
  match marker {
    Some(@markdown.UnorderedListMarker::Dash) => "-"
    Some(@markdown.UnorderedListMarker::Star) => "*"
    Some(@markdown.UnorderedListMarker::Plus) => "+"
    None => ""
  }
}

///|
fn ordered_marker(marker : @markdown.OrderedListMarker?) -> String {
  match marker {
    Some(marker) => marker.text()
    None => ""
  }
}

///|
const FORBIDDEN_URL_CHARS = "\u0000\u0001\u0002\u0003\u0004\u0005\u0006\u0007\u0008\u0009\u000A\u000B\u000C\u000D\u000E\u000F\u0010\u0011\u0012\u0013\u0014\u0015\u0016\u0017\u0018\u0019\u001A\u001B\u001C\u001D\u001E\u001F\u007F"

///|
fn safe_destination(destination : String, image~ : Bool) -> String? {
  let trimmed = destination.trim().to_owned()
  if trimmed != destination ||
    destination.contains_any(chars=FORBIDDEN_URL_CHARS) {
    return None
  }
  let lowercase = destination.to_lower()
  if lowercase.has_prefix("//") ||
    lowercase.has_prefix("/") ||
    lowercase.has_prefix("#") ||
    lowercase.has_prefix("?") {
    return Some(destination)
  }
  match lowercase.find(":") {
    None => Some(destination)
    Some(scheme_end) => {
      if (lowercase.find("/") is Some(separator) && separator < scheme_end) ||
        (lowercase.find("?") is Some(separator) && separator < scheme_end) ||
        (lowercase.find("#") is Some(separator) && separator < scheme_end) {
        return Some(destination)
      }
      match lowercase[:scheme_end].to_owned() {
        "http" | "https" => Some(destination)
        "mailto" if !image => Some(destination)
        _ => None
      }
    }
  }
}

///|
fn render_children(
  node : @markdown.Node,
  position : RenderPosition,
) -> Array[@rabbita.Html] {
  node.children().iter().map(child => render_node(child, position~)).collect()
}

///|
/// A block whose long lines scroll sideways, named and in Tab order so the
/// keyboard can scroll it. Chromium and Firefox focus such a block on their
/// own, but WebKit does not.
fn scrollable_block(name : String) -> @html.Attrs {
  @html.Attrs::build().tabindex(0).role("region").aria_label(name)
}

///|
fn render_opaque_source(
  value : String,
  position : RenderPosition,
) -> @rabbita.Html {
  match position {
    Phrasing => @html.text(value)
    Flow =>
      @html.pre(
        class="rmd-opaque m-0 whitespace-pre-wrap font-lm-ui text-inherit",
        value,
      )
  }
}

///|
fn render_list_children(
  node : @markdown.Node,
  parent_list_spread : Bool,
) -> Array[@rabbita.Html] {
  node
  .children()
  .iter()
  .map(child => {
    match child.view() {
      @markdown.View::ListItem(..) | @markdown.View::OrderedListItem(..) =>
        render_node(child, position=Flow, list_parent_spread=parent_list_spread)
      _ => render_node(child, position=Flow)
    }
  })
  .collect()
}

///|
fn render_list_item_children(
  node : @markdown.Node,
  render_paragraphs : Bool,
  task_checked : Bool?,
) -> Array[@rabbita.Html] {
  let task_prefix = match task_checked {
    Some(checked) =>
      [
        @html.input(
          input_type=@html.Checkbox,
          checked~,
          attrs=@html.Attrs::build()
            .disabled(true)
            .class(
              "mr-2 size-4 align-[-0.125em] accent-lm-accent disabled:opacity-100",
            )
            .data_set("loomark-task-checkbox", ""),
        ),
        @html.text(" "),
      ]
    None => []
  }
  let item_children = node.children()
  Array::makei(item_children.length(), index => {
    let child = item_children[index]
    match child.view() {
      @markdown.View::Paragraph => {
        let children = render_children(child, Phrasing)
        let children = if index == 0 && task_checked is Some(_) {
          let prefixed = task_prefix.copy()
          prefixed.append(children)
          prefixed
        } else {
          children
        }
        if render_paragraphs {
          @html.p(children)
        } else {
          @html.fragment(children)
        }
      }
      _ => render_node(child, position=Flow)
    }
  })
}

///|
fn render_heading(
  depth : Int32,
  children : Array[@rabbita.Html],
) -> @rabbita.Html {
  match depth {
    1 => @html.h1(children)
    2 => @html.h2(children)
    3 => @html.h3(children)
    4 => @html.h4(children)
    5 => @html.h5(children)
    _ => @html.h6(children)
  }
}

///|
fn render_node(
  node : @markdown.Node,
  position~ : RenderPosition = Flow,
  list_parent_spread~ : Bool = false,
  unwrap_list_item_paragraph~ : Bool = false,
) -> @rabbita.Html {
  let node_view = node.view()
  let children = match node_view {
    @markdown.View::Document | @markdown.View::BlockQuote =>
      render_children(node, Flow)
    @markdown.View::UnorderedList(spread~, ..)
    | @markdown.View::OrderedList(spread~, ..) =>
      render_list_children(node, spread)
    @markdown.View::ListItem(spread~, task~, ..)
    | @markdown.View::OrderedListItem(spread~, task~, ..) =>
      render_list_item_children(
        node,
        spread || list_parent_spread,
        task.map(t => t.checked),
      )
    @markdown.View::Heading(..)
    | @markdown.View::Paragraph
    | @markdown.View::Strong
    | @markdown.View::Emphasis
    | @markdown.View::Link(..) => render_children(node, Phrasing)
    @markdown.View::Image(..)
    | @markdown.View::CodeBlock(..)
    | @markdown.View::HtmlBlock(..)
    | @markdown.View::ThematicBreak
    | @markdown.View::Text(..)
    | @markdown.View::InlineCode(..)
    | @markdown.View::Autolink(..)
    | @markdown.View::InlineHtml(..)
    | @markdown.View::SoftBreak
    | @markdown.View::HardBreak(..)
    | @markdown.View::Unsupported(..)
    | @markdown.View::Raw(..)
    | @markdown.View::Recovered(..) => []
    @markdown.View::.. => []
  }
  match node_view {
    @markdown.View::Document => @html.fragment(children)
    @markdown.View::Heading(depth~) => render_heading(depth, children)
    @markdown.View::Paragraph =>
      if unwrap_list_item_paragraph {
        @html.fragment(children)
      } else {
        @html.p(children)
      }
    @markdown.View::BlockQuote => @html.blockquote(children)
    @markdown.View::UnorderedList(spread~, marker~) =>
      @html.ul(
        attrs=@html.Attrs::build()
          .data_set("loomark-list-spread", spread.to_string())
          .data_set("loomark-list-marker", unordered_marker(marker)),
        children,
      )
    @markdown.View::OrderedList(spread~, marker~) => {
      let attrs = @html.Attrs::build()
        .data_set("loomark-list-spread", spread.to_string())
        .data_set("loomark-list-marker", ordered_marker(marker))
      match marker {
        Some(marker) => @html.ol(start=marker.start(), attrs~, children)
        None => @html.ol(attrs~, children)
      }
    }
    @markdown.View::ListItem(spread~, marker~, ..) =>
      @html.li(
        attrs=@html.Attrs::build()
          .data_set(
            "loomark-list-item-spread",
            (spread || list_parent_spread).to_string(),
          )
          .data_set("loomark-list-marker", unordered_marker(marker)),
        children,
      )
    @markdown.View::OrderedListItem(spread~, marker~, ..) =>
      @html.li(
        attrs=@html.Attrs::build()
          .data_set(
            "loomark-list-item-spread",
            (spread || list_parent_spread).to_string(),
          )
          .data_set("loomark-list-marker", ordered_marker(marker)),
        children,
      )
    @markdown.View::CodeBlock(kind~, value~) => {
      let info = match kind {
        @markdown.CodeBlockKind::Fenced(info=Some(info), ..) => info
        _ => ""
      }
      @html.pre(
        attrs=scrollable_block(
          match info {
            "" => "Code"
            info => "\{info} code"
          },
        ),
        @html.code(
          attrs=@html.Attrs::build().data_set("loomark-code-info", info),
          value,
        ),
      )
    }
    @markdown.View::HtmlBlock(value~) =>
      @html.pre(
        attrs=scrollable_block("HTML").data_set("loomark-preview-html", "block"),
        value,
      )
    @markdown.View::ThematicBreak => @html.hr()
    @markdown.View::Text(value~) => @html.text(value)
    @markdown.View::Strong => @html.strong(children)
    @markdown.View::Emphasis => @html.em(children)
    @markdown.View::InlineCode(value~) => @html.code(value)
    @markdown.View::Link(destination~, title~, surface~) =>
      match safe_destination(destination, image=false) {
        Some(destination) =>
          @html.a(
            href=destination,
            target=@html.Blank,
            rel="noopener noreferrer",
            escape=true,
            title?,
            attrs=@html.Attrs::build().data_set(
              "loomark-link-reference-form",
              link_form(surface.form),
            ),
            children,
          )
        None =>
          @html.span(
            attrs=@html.Attrs::build().data_set(
              "loomark-preview-url-rejected", "link",
            ),
            children,
          )
      }
    @markdown.View::Image(destination~, title~, surface~) => {
      let alt = plain_text(node)
      match safe_destination(destination, image=true) {
        Some(destination) =>
          @html.img(
            src=destination,
            alt~,
            title?,
            attrs=@html.Attrs::build().data_set(
              "loomark-image-reference-form",
              link_form(surface.form),
            ),
          )
        None =>
          @html.span(
            attrs=@html.Attrs::build().data_set(
              "loomark-preview-url-rejected", "image",
            ),
            "Image URL rejected: " + alt,
          )
      }
    }
    @markdown.View::Autolink(kind~, display~, destination~, ..) =>
      match safe_destination(destination, image=false) {
        Some(destination) =>
          @html.a(
            href=destination,
            target=@html.Blank,
            rel="noopener noreferrer",
            escape=true,
            attrs=@html.Attrs::build().data_set(
              "loomark-autolink-kind",
              match kind {
                @markdown.AutolinkKind::Uri => "uri"
                @markdown.AutolinkKind::Email => "email"
              },
            ),
            display,
          )
        None =>
          @html.span(
            attrs=@html.Attrs::build().data_set(
              "loomark-preview-url-rejected", "autolink",
            ),
            display,
          )
      }
    @markdown.View::InlineHtml(value~) =>
      @html.span(
        attrs=@html.Attrs::build().data_set("loomark-preview-html", "inline"),
        value,
      )
    @markdown.View::SoftBreak => @html.text("\n")
    @markdown.View::HardBreak(surface~) =>
      @html.br(
        attrs=@html.Attrs::build().data_set(
          "loomark-hard-break-form",
          match surface {
            @markdown.HardBreakSurface::TrailingSpaces(_) => "trailing-spaces"
            @markdown.HardBreakSurface::Backslash => "backslash"
          },
        ),
      )
    @markdown.View::Unsupported(message~) =>
      @html.div(
        attrs=@html.Attrs::build().data_set(
          "loomark-preview-fallback", "unsupported",
        ),
        "Unsupported Markdown: " + message,
      )
    @markdown.View::Raw(value~) => render_opaque_source(value, position)
    @markdown.View::Recovered(value~) => render_opaque_source(value, position)
    @markdown.View::.. => render_opaque_source(plain_text(node), position)
  }
}

///|
/// Render one opaque semantic Markdown root as typed Rabbita Html.
#warnings("-unused_value")
fn render(root : @markdown.Node) -> @rabbita.Html {
  render_node(root)
}

///|
/// Render top-level Markdown blocks with Loomark-owned Rabbita lazy keys.
fn render_top_level_blocks(
  blocks : ArrayView[@markdown.TopLevelBlock],
  keys : ArrayView[Int32],
) -> @rabbita.Html {
  guard blocks.length() == keys.length() else {
    abort("Markdown renderer key count mismatch")
  }
  @html.fragment(
    blocks.mapi((index, block) => {
      let node = block.node
      @html.memo_by(node, node => render_node(node), by=_ => keys[index])
    }),
  )
}

///|
/// Report whether a semantic root has no renderable top-level children.
#warnings("-unused_value")
fn is_empty(root : @markdown.Node) -> Bool {
  root.children().is_empty()
}
