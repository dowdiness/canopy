///|
#external
priv type Highlight

///|
extern "js" fn each_text(
  element : @dom.HTMLElement,
  visit : (@dom.Node) -> Unit,
) -> Unit =
  #| (element, visit) => {
  #|   const walker = element.ownerDocument.createTreeWalker(element, NodeFilter.SHOW_TEXT);
  #|   while (walker.nextNode()) visit(walker.currentNode);
  #| }

///|
extern "js" fn Highlight::new() -> Highlight = "() => new Highlight()"

///|
/// Adding directly avoids the JS argument limit for frequent matches.
extern "js" fn Highlight::add_match(
  self : Highlight,
  text : @dom.Node,
  start : Int32,
  end : Int32,
) -> Unit =
  #| (highlight, text, start, end) => {
  #|   const range = text.ownerDocument.createRange();
  #|   range.setStart(text, start);
  #|   range.setEnd(text, end);
  #|   highlight.add(range);
  #| }

///|
extern "js" fn set_highlight(name : String, highlight : Highlight) -> Unit =
  #| (name, highlight) => CSS.highlights.set(name, highlight)

///|
extern "js" fn delete_highlight(name : String) -> Unit =
  #| (name) => CSS.highlights.delete(name)

///|
priv suberror HighlightOccurrences {
  HighlightOccurrences(@text_search.Query)
}

///|
/// The grid stays mounted. Only its text nodes and the normalized query
/// determine the ranges. Painting never edits the DOM or interrupts Undo.
pub fn highlight_occurrences(
  name : String,
  element_id : String,
  query : @text_search.Query,
) -> @sub.Sub {
  @sub.custom_sub(
    "browser.highlight_occurrences(\{name},\{element_id})",
    Local,
    HighlightOccurrences(query),
    (payload, scheduler) => {
      guard payload is HighlightOccurrences(query) else { return None }
      let mut query = query
      let paint = () => {
        let highlight = Highlight::new()
        each_text(rendered_element(element_id), text => {
          for (start, end) in query.occurrences(text.get_node_value()) {
            highlight.add_match(text, start, end)
          }
        })
        set_highlight(name, highlight)
      }
      let observer = @dom.MutationObserver::new((_, _) => paint())
      sync_after_render(
        scheduler,
        () => {
          observer.observe(
            rendered_element(element_id).as_node(),
            child_list=true,
            character_data=true,
            subtree=true,
          )
          paint()
        },
        update=payload => {
          guard payload is HighlightOccurrences(next) && next != query else {
            return false
          }
          query = next
          observer.disconnect()
          true
        },
        unload=() => {
          observer.disconnect()
          delete_highlight(name)
        },
      )
    },
  )
}
