///|
/// After the next render, read the height of every child of `#layer_id` in
/// one pass, rounded up to whole pixels, and send them paired with `items`
/// in order. The view must draw one child per item. A new `id` measures
/// again; ending the subscription first cancels the measurement.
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
      .map(child => {
        child.get_bounding_client_rect().get_height().ceil().to_int()
      })
      .collect()
    guard heights.length() == items.length() else {
      abort("#\{layer_id} must hold one child per item")
    }
    measured(items.zip(heights))
  })
}

///|
priv suberror RenderedWidth {
  RenderedWidth(String, @cmd.Emit[Double])
}

///|
/// After the next render, report the width of `#element_id`, then again
/// whenever it changes, while the subscription is active. For an element the
/// app draws itself, so it cannot be resolved at startup.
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
          let element = rendered_element(element_id)
          let observer = @dom.ResizeObserver::new((_, _) => {
            scheduler.queue_command(tagger(element.get_client_width()))
          })
          observer.observe(element.as_element())
          disconnect = () => observer.disconnect()
        },
        update=payload => {
          if payload is RenderedWidth(_, next) {
            tagger = next
          }
          false
        },
        unload=() => disconnect(),
      )
    },
  )
}
