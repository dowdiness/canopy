///|
fn after_render(connect : () -> Unit) -> @cmd.Cmd {
  @cmd.custom_cmd(kind=@cmd.after_render, _ => connect())
}

///|
/// Rebind every update, but queue at most one draw with the latest input.
/// Returning false from `update` only replaces the callback.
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
/// The app asks only for elements it renders,
/// so a missing one is a programming error.
fn rendered_element(element_id : String) -> @dom.HTMLElement {
  guard @dom.document().get_element_by_id(element_id).to_option()
    is Some(element) &&
    element.to_html_element() is Some(target) else {
    abort("#\{element_id} must be rendered before use")
  }
  target
}

///|
priv suberror TabPair {
  TabPair((String, String)?)
}

///|
/// The view initializes controls to -1. Resolve the selected pair after
/// rendering: replacing a link can keep its ID but change its DOM node.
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
        for node in previous {
          if !next.any(n => physical_equal(n, node)) {
            node.set_tab_index(-1)
          }
        }
        for node in next {
          if node.get_tab_index() != 0 {
            node.set_tab_index(0)
          }
        }
        previous = next
      }
      sync_after_render(
        scheduler,
        () => {
          match current {
            Some((link, button)) =>
              select([rendered_element(link), rendered_element(button)])
            None => select([])
          }
        },
        update=payload => {
          guard payload is TabPair(next) else { return false }
          current = next
          true
        },
        unload=() => select([]),
      )
    },
  )
}

///|
/// Focus `#element_id` once the next render has drawn it.
pub fn focus_after_render(element_id : String) -> @cmd.Cmd {
  after_render(() => rendered_element(element_id).focus())
}

///|
/// Multiple updates can precede one render. Queue one callback for the
/// latest value and cancel it if the subscription ends first.
priv enum RenderWait {
  Scheduled
  Connected
  Released
}

///|
priv suberror WhenDrawn {
  WhenDrawn(() -> @cmd.Cmd)
}

///|
/// One draw per subscription key. Ending the subscription cancels the draw.
fn when_drawn(key : String, draw : () -> @cmd.Cmd) -> @sub.Sub {
  @sub.custom_sub(key, Local, WhenDrawn(draw), (payload, scheduler) => {
    guard payload is WhenDrawn(initial) else { return None }
    let mut current = initial
    sync_after_render(scheduler, () => scheduler.queue_command(current()), update=payload => {
      if payload is WhenDrawn(next) {
        current = next
      }
      false
    })
  })
}

///|
/// Start only once the view draws the element, such as a newly measured card.
pub fn focus_when_drawn(element_id : String, focused : @cmd.Cmd) -> @sub.Sub {
  when_drawn("browser.focus_when_drawn(\{element_id})", () => {
    rendered_element(element_id).focus()
    focused
  })
}
