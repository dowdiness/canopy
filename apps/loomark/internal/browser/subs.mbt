///|
priv enum RenderWait {
  Scheduled
  Connected
  Released
}

///|
fn after_render(connect : () -> Unit) -> @cmd.Cmd {
  @cmd.custom_cmd(kind=@cmd.after_render, _ => connect())
}

///|
fn sync_after_render(
  scheduler : &@cmd.Scheduler,
  draw : () -> Unit,
  update~ : (Error) -> Bool,
  unload~ : () -> Unit = () => (),
) -> @sub.RunningSub? {
  let mut wait = Scheduled
  let sync = after_render(() => {
    guard wait is Scheduled else { return }
    wait = Connected
    draw()
  })
  scheduler.queue_command(sync)
  Some({
    unload: _ => {
      wait = Released
      unload()
    },
    update_tagger: payload => {
      if update(payload) && wait is Connected {
        wait = Scheduled
        scheduler.queue_command(sync)
      }
    },
  })
}

///|
fn rendered_element(element_id : String) -> @dom.HTMLElement {
  guard @dom.document().get_element_by_id(element_id).to_option()
    is Some(element) &&
    element.to_html_element() is Some(target) else {
    abort("#\{element_id} must be rendered before use")
  }
  target
}

///|
priv suberror SubPayload {
  TabPair((String, String)?)
  WhenDrawn(() -> @cmd.Cmd)
  RenderedWidth(String, @cmd.Emit[Double])
  FontsLoaded(@dom.EventTarget, @cmd.Cmd)
  HighlightOccurrences(@text_search.Query)
}

///|
pub fn focus_after_render(element_id : String) -> @cmd.Cmd {
  after_render(() => rendered_element(element_id).focus())
}

///|
extern "js" fn select_text(field : @dom.HTMLElement) -> Unit = "field => field.select()"

///|
/// Show a modal dialog, unless an answer has already closed it by the time the
/// page is drawn.
pub fn show_dialog_if_rendered(dialog_id : String) -> @cmd.Cmd {
  after_render(() => {
    if @dom.document().get_element_by_id(dialog_id).to_option() is Some(element) &&
      element.to_html_element() is Some(target) &&
      target.to_html_dialog_element() is Some(dialog) {
      dialog.show_modal()
    }
  })
}

///|
/// Focus an element that may be gone by the time the page is drawn, as when a
/// dialog closes just after an answer arrives. `select` also selects the text
/// of a field, ready to copy.
pub fn focus_if_rendered(
  element_id : String,
  select~ : Bool = false,
) -> @cmd.Cmd {
  after_render(() => {
    guard @dom.document().get_element_by_id(element_id).to_option()
      is Some(element) &&
      element.to_html_element() is Some(target) else {
      return
    }
    target.focus()
    if select {
      select_text(target)
    }
  })
}

///|
fn when_drawn(key : String, draw : () -> @cmd.Cmd) -> @sub.Sub {
  @sub.custom_sub(key, Local, WhenDrawn(draw), (payload, scheduler) => {
    guard payload is WhenDrawn(initial) else { return None }
    let mut current = initial
    sync_after_render(scheduler, () => scheduler.queue_command(current()), update=p => {
      if p is WhenDrawn(next) {
        current = next
      }
      false
    })
  })
}

///|
pub fn focus_when_drawn(element_id : String, focused : @cmd.Cmd) -> @sub.Sub {
  when_drawn("browser.focus_when_drawn(\{element_id})", () => {
    rendered_element(element_id).focus()
    focused
  })
}

///|
pub fn[T] rendered_heights(
  id : String,
  layer_id : String,
  items : Array[T],
  measured : @cmd.Emit[Array[(T, Int32)]],
) -> @sub.Sub {
  when_drawn("browser.rendered_heights(\{id})", () => {
    let heights = rendered_element(layer_id)
      .get_children()
      .iter()
      .map(c => c.get_bounding_client_rect().get_height().ceil().to_int())
      .collect()
    guard heights.length() == items.length() else {
      abort("#\{layer_id} must hold one child per item")
    }
    measured(items.zip(heights))
  })
}

///|
pub fn rendered_width(
  element_id : String,
  measured : @cmd.Emit[Double],
) -> @sub.Sub {
  @sub.custom_sub(
    "browser.rendered_width(\{element_id})",
    Local,
    RenderedWidth(element_id, measured),
    (payload, scheduler) => {
      guard payload is RenderedWidth(element_id, tagger) else { return None }
      let mut tagger = tagger
      let mut disconnect = () => ()
      sync_after_render(
        scheduler,
        () => {
          let el = rendered_element(element_id)
          let observer = @dom.ResizeObserver::new((_, _) => {
            scheduler.queue_command(tagger(el.get_client_width()))
          })
          observer.observe(el.as_element())
          disconnect = () => observer.disconnect()
        },
        update=p => {
          if p is RenderedWidth(_, next) {
            tagger = next
          }
          false
        },
        unload=() => disconnect(),
      )
    },
  )
}

///|
pub fn roving_tab_pair(
  list_id : String,
  selected : (String, String)?,
) -> @sub.Sub {
  @sub.custom_sub(
    "browser.roving_tab_pair(\{list_id})",
    Local,
    TabPair(selected),
    (payload, scheduler) => {
      guard payload is TabPair(initial) else { return None }
      let mut current = initial
      let mut previous : Array[@dom.HTMLElement] = []
      let select = (next : Array[@dom.HTMLElement]) => {
        for n in previous {
          if !next.any(x => physical_equal(x, n)) {
            n.set_tab_index(-1)
          }
        }
        for n in next {
          if n.get_tab_index() != 0 {
            n.set_tab_index(0)
          }
        }
        previous = next
      }
      sync_after_render(
        scheduler,
        () => {
          select(
            match current {
              Some((a, b)) => [rendered_element(a), rendered_element(b)]
              None => []
            },
          )
        },
        update=p => {
          guard p is TabPair(next) else { return false }
          current = next
          true
        },
        unload=() => select([]),
      )
    },
  )
}

///|
pub fn on_fonts_loaded(
  fonts : @dom.EventTarget,
  loaded : () -> Unit,
) -> () -> Unit {
  let mut active = true
  let listener : @dom.Listener = _ => {
    when_fonts_ready(fonts, () => if active { loaded() })
  }
  fonts.add_event_listener("loading", listener)
  () => {
    active = false
    fonts.remove_event_listener("loading", listener)
  }
}

///|
pub fn fonts_loaded(fonts : @dom.EventTarget, loaded : @cmd.Cmd) -> @sub.Sub {
  @sub.custom_sub("browser.fonts_loaded", Local, FontsLoaded(fonts, loaded), (
    payload,
    scheduler,
  ) => {
    guard payload is FontsLoaded(fonts, tagger) else { return None }
    let mut tagger = tagger
    let stop = on_fonts_loaded(fonts, () => scheduler.queue_command(tagger))
    Some({
      unload: _ => stop(),
      update_tagger: p => if p is FontsLoaded(_, next) { tagger = next },
    })
  })
}

///|
extern "js" fn paint_highlight(
  name : String,
  element : @dom.HTMLElement,
  visit : (String, (Int32, Int32) -> Unit) -> Unit,
) -> Unit =
  #| (name, el, visit) => {
  #|   const h = new Highlight();
  #|   const w = el.ownerDocument.createTreeWalker(el, NodeFilter.SHOW_TEXT);
  #|   while (w.nextNode()) {
  #|     const node = w.currentNode;
  #|     visit(node.nodeValue || '', (s, e) => {
  #|       const r = node.ownerDocument.createRange();
  #|       r.setStart(node, s); r.setEnd(node, e); h.add(r);
  #|     });
  #|   }
  #|   CSS.highlights.set(name, h);
  #| }

///|
extern "js" fn delete_highlight(name : String) -> Unit = "n => CSS.highlights.delete(n)"

///|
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
      guard payload is HighlightOccurrences(initial) else { return None }
      let mut query = initial
      let paint = () => {
        paint_highlight(name, rendered_element(element_id), (text, add) => {
          for (s, e) in query.occurrences(text) {
            add(s, e)
          }
        })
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
        update=p => {
          guard p is HighlightOccurrences(next) && next != query else {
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
