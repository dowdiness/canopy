///|
#derive(Eq)
pub struct ReadingAnchor {
  offset : Int32
  top : Double
}

///|
#derive(Eq)
pub(all) enum TextPlacement {
  RevealCaret
  HoldAnchor(ReadingAnchor)
  FollowPreview
}

///|
pub struct SplitFollowing {
  priv resync : () -> Unit
  priv disconnect : () -> Unit
}

///|
pub fn SplitFollowing::resync(self : Self) -> Unit {
  (self.resync)()
}

///|
pub fn SplitFollowing::disconnect(self : Self) -> Unit {
  (self.disconnect)()
}

///|
pub struct TextPlacing {
  priv place : (TextPlacement) -> Unit
  priv disconnect : () -> Unit
}

///|
pub fn TextPlacing::place(self : Self, placement : TextPlacement) -> Unit {
  (self.place)(placement)
}

///|
pub fn TextPlacing::disconnect(self : Self) -> Unit {
  (self.disconnect)()
}

///|
priv trait ReadingGeometry {
  fn top_of(Self, Int32) -> Double
  fn offset_at(Self, Double) -> Int32
  fn line_height(Self) -> Double
  fn readable(Self) -> (Double, Double)
  fn scroll_by(Self, Double) -> Unit
}

///|
impl ReadingGeometry for @preview.PreviewGeometry with fn top_of(self, offset) {
  self.top_of(offset)
}

///|
impl ReadingGeometry for @preview.PreviewGeometry with fn offset_at(self, top) {
  self.offset_at(top)
}

///|
impl ReadingGeometry for @preview.PreviewGeometry with fn line_height(_) {
  0.0
}

///|
impl ReadingGeometry for @preview.PreviewGeometry with fn readable(self) {
  self.readable()
}

///|
impl ReadingGeometry for @preview.PreviewGeometry with fn scroll_by(self, delta) {
  self.scroll_by(delta)
}

///|
priv struct TextGeometry {
  area : @text_layout.TextArea
  layout : @text_layout.MeasuredText
}

///|
fn TextGeometry::measure(area : @text_layout.TextArea) -> TextGeometry? {
  guard @dom.IsElement::get_client_height(area.element) > 0.0 else {
    return None
  }
  Some({ area, layout: @text_layout.measure(area), })
}

///|
fn TextGeometry::viewport(self : TextGeometry) -> TextViewport {
  let el = @dom.IsElement::as_element(self.area.element)
  {
    top: el.get_bounding_client_rect().get_top() + el.get_client_top(),
    height: el.get_client_height(),
    scroll_top: el.get_scroll_top(),
    padding_top: self.layout.metrics.padding_top,
    scroll_padding_bottom: self.layout.metrics.scroll_padding_bottom,
  }
}

///|
impl ReadingGeometry for TextGeometry with fn top_of(self, offset) {
  let clamped = offset.clamp(min=0, max=self.area.element.get_value().length())
  self.viewport().content_origin() +
  @text_layout.measure_line_top(self.area, clamped)
}

///|
impl ReadingGeometry for TextGeometry with fn offset_at(self, top) {
  let text = self.layout.source.text()
  let mut low = @text_layout.measure_offset_at(
    self.area,
    top - self.viewport().content_origin(),
  )
  while low < text.length() && text.code_unit_at(low) == '\n' {
    low += 1
  }
  low
}

///|
impl ReadingGeometry for TextGeometry with fn line_height(self) {
  self.layout.metrics.line_height
}

///|
impl ReadingGeometry for TextGeometry with fn readable(self) {
  self.viewport().readable()
}

///|
impl ReadingGeometry for TextGeometry with fn scroll_by(self, delta) {
  let el = @dom.IsElement::as_element(self.area.element)
  el.set_scroll_top(el.get_scroll_top() + delta)
}

///|
fn caret_offset(area : @dom.HTMLTextAreaElement) -> Int32 {
  if area.get_selection_direction() == "backward" {
    area.get_selection_start()
  } else {
    area.get_selection_end()
  }
}

///|
fn[G : ReadingGeometry] fitted(g : G, top : Double) -> Double {
  let (rtop, rbot) = g.readable()
  fitted_top(top, g.line_height(), rtop, rbot)
}

///|
fn[G : ReadingGeometry] misalignment(g : G, anchor : ReadingAnchor) -> Double {
  g.top_of(anchor.offset) - fitted(g, anchor.top)
}

///|
fn[G : ReadingGeometry] align(g : G, anchor : ReadingAnchor) -> Unit {
  if scroll_adjustment(misalignment(g, anchor)) is Move(delta) {
    g.scroll_by(delta)
  }
}

///|
fn[G : ReadingGeometry] reading_anchor(g : G, caret : Int32) -> ReadingAnchor {
  let at_caret : ReadingAnchor = { offset: caret, top: g.top_of(caret), }
  if fitted(g, at_caret.top) == at_caret.top {
    at_caret
  } else {
    let off = g.offset_at(g.readable().0)
    { offset: off, top: g.top_of(off), }
  }
}

///|
pub fn text_reading_anchor(area : @dom.HTMLTextAreaElement) -> ReadingAnchor? {
  TextGeometry::measure(@text_layout.TextArea(area)).map(g => {
    reading_anchor(g, caret_offset(area))
  })
}

///|
pub fn preview_reading_anchor(
  area : @dom.HTMLTextAreaElement,
  preview : @dom.Element,
) -> ReadingAnchor? {
  @preview.PreviewGeometry::measure(preview).map(g => {
    reading_anchor(g, caret_offset(area))
  })
}

///|
priv struct AnchorHold {
  anchor : ReadingAnchor
  mut shortfall : Double
}

///|
fn[G : ReadingGeometry] AnchorHold::realign(self : Self, g : G) -> Unit {
  align(g, self.anchor)
  self.shortfall = misalignment(g, self.anchor)
}

///|
fn[G : ReadingGeometry] AnchorHold::scrolled_away(self : Self, g : G) -> Bool {
  (misalignment(g, self.anchor) - self.shortfall).abs() >= 1.0
}

///|
fn on_resize(el : @dom.Element, cb : () -> Unit) -> () -> Unit {
  let obs = @dom.ResizeObserver::new((_, _) => cb())
  @browser.observe_border_box(obs, el)
  () => obs.disconnect()
}

///|
fn on_fonts(el : @dom.Element, cb : () -> Unit) -> () -> Unit {
  @browser.on_fonts_loaded(
    @browser.document_fonts(@browser.element_document(el)),
    cb,
  )
}

///|
pub fn hold_preview_anchor(
  preview : @dom.Element,
  anchor : ReadingAnchor,
  scrolled_away : () -> Unit,
) -> () -> Unit {
  let hold : AnchorHold = { anchor, shortfall: 0.0, }
  fn realign() {
    if @preview.PreviewGeometry::measure(preview) is Some(g) {
      hold.realign(g)
    }
  }
  realign()
  let listener : @dom.Listener = _ => {
    if @preview.PreviewGeometry::measure(preview) is Some(g) &&
      hold.scrolled_away(g) {
      scrolled_away()
    }
  }
  preview.add_event_listener_with_options("scroll", listener, passive=true)
  let stop_layout = @preview.observe_preview_layout(preview, realign)
  let stop_fonts = on_fonts(preview, realign)
  () => {
    preview.remove_event_listener("scroll", listener)
    stop_layout()
    stop_fonts()
  }
}

///|
fn[R : ReadingGeometry, F : ReadingGeometry] follow(r : R, f : F) -> Unit {
  let top = r.readable().0
  let offset = r.offset_at(top)
  align(f, { offset, top: f.readable().0 + r.top_of(offset) - top, })
}

///|
fn connect_split(
  area : @dom.HTMLTextAreaElement,
  preview : @dom.Element,
  reading~ : @dom.Element,
  following~ : @dom.Element,
  sync : (TextGeometry, @preview.PreviewGeometry) -> Unit,
) -> SplitFollowing {
  let text_area = @text_layout.TextArea(area)
  fn resync() {
    if at_scroll_end(
        reading.get_scroll_top(),
        reading.get_client_height(),
        reading.get_scroll_height(),
      ) {
      following.set_scroll_top(following.get_scroll_height())
    } else if TextGeometry::measure(text_area) is Some(t) &&
      @preview.PreviewGeometry::measure(preview) is Some(p) {
      sync(t, p)
    }
  }
  let listener : @dom.Listener = _ => resync()
  reading.add_event_listener_with_options("scroll", listener, passive=true)
  let stop_r = on_resize(@dom.IsElement::as_element(area), resync)
  let stop_p = @preview.observe_preview_layout(preview, resync)
  let stop_f = on_fonts(preview, resync)
  resync()
  {
    resync,
    disconnect: () => {
      reading.remove_event_listener("scroll", listener)
      stop_r()
      stop_p()
      stop_f()
    },
  }
}

///|
pub fn follow_text_in_preview(
  area : @dom.HTMLTextAreaElement,
  preview : @dom.Element,
) -> SplitFollowing {
  connect_split(
    area,
    preview,
    reading=@dom.IsElement::as_element(area),
    following=preview,
    (t, p) => follow(t, p),
  )
}

///|
pub fn follow_preview_in_text(
  preview : @dom.Element,
  area : @dom.HTMLTextAreaElement,
) -> SplitFollowing {
  connect_split(
    area,
    preview,
    reading=preview,
    following=@dom.IsElement::as_element(area),
    (t, p) => follow(p, t),
  )
}

///|
priv enum Placing {
  Revealing
  Holding(AnchorHold)
  Following
}

///|
pub fn place_text_area(
  area : @dom.HTMLTextAreaElement,
  placement : TextPlacement,
  scrolled_away : () -> Unit,
) -> TextPlacing {
  let text = @text_layout.TextArea(area)
  fn to_placing(p : TextPlacement) -> Placing {
    match p {
      RevealCaret => Revealing
      HoldAnchor(a) => Holding({ anchor: a, shortfall: 0.0, })
      FollowPreview => Following
    }
  }
  let mut placing = to_placing(placement)
  fn resized() {
    guard TextGeometry::measure(text) is Some(g) else { return }
    match placing {
      Revealing => {
        let off = caret_offset(area)
        align(g, { offset: off, top: ReadingGeometry::top_of(g, off), })
      }
      Holding(h) => h.realign(g)
      Following => ()
    }
  }
  fn realign() {
    if placing is Holding(h) && TextGeometry::measure(text) is Some(g) {
      h.realign(g)
    }
  }
  realign()
  let listener : @dom.Listener = _ => {
    if placing is Holding(h) &&
      TextGeometry::measure(text) is Some(g) &&
      h.scrolled_away(g) {
      scrolled_away()
    }
  }
  let el = @dom.IsElement::as_element(area)
  el.add_event_listener_with_options("scroll", listener, passive=true)
  let stop_r = on_resize(el, resized)
  let stop_f = on_fonts(el, realign)
  {
    place: p => {
      placing = to_placing(p)
      realign()
    },
    disconnect: () => {
      el.remove_event_listener("scroll", listener)
      stop_r()
      stop_f()
    },
  }
}

///|
pub fn expose_scroll_top_to_styles(
  area : @dom.HTMLTextAreaElement,
) -> () -> Unit {
  let style = @dom.IsHtmlElement::get_style(area)
  fn expose() {
    style.set_property(
      "--loomark-scroll-top",
      "\{@dom.IsElement::get_scroll_top(area)}px",
    )
  }
  let listener : @dom.Listener = _ => expose()
  @dom.IsEventTarget::add_event_listener(area, "scroll", listener)
  expose()
  () => @dom.IsEventTarget::remove_event_listener(area, "scroll", listener)
}

///|
priv suberror VisualViewportSubscription {
  FollowViewport
}

///|
pub fn visual_viewport_subscription(
  window : @dom.Window,
  viewport : @dom.VisualViewport,
  root : @dom.HTMLElement,
) -> @sub.Sub {
  @sub.custom_sub("loomark.visual-viewport", Local, FollowViewport, (_, _) => {
    let style = root.get_style()
    let mut frame : Double? = None
    let mut top = 0.0
    let mut base_h = window.inner_height()
    let mut prev_oh = @browser.window_outer_height(window)
    let mut prev_w = window.inner_width()
    fn update(_ : Double) {
      frame = None
      let scale = @browser.visual_viewport_scale(viewport)
      guard scale > 0.0 else { return }
      let h = viewport_layout_height(viewport.get_height(), scale)
      let lh = window.inner_height()
      let oh = @browser.window_outer_height(window)
      let w = window.inner_width()
      base_h = viewport_baseline_height(base_h, prev_oh, prev_w, lh, oh, w)
      prev_oh = oh
      prev_w = w
      top = viewport_layout_top(viewport.get_offset_top(), scale, top, lh, h)
      style.set_property("--loomark-viewport-height", "\{h}px")
      style.set_property("--loomark-viewport-top", "\{top}px")
      if bottom_bar_obscured(h, lh, base_h) {
        root.set_attribute("data-loomark-bottom-obscured", "")
      } else {
        root.remove_attribute("data-loomark-bottom-obscured")
      }
    }
    let listener : @dom.Listener = _ => {
      if frame is None {
        frame = Some(window.request_animation_frame(update))
      }
    }
    viewport.add_event_listener("resize", listener)
    viewport.add_event_listener("scroll", listener)
    window.add_event_listener("resize", listener)
    frame = Some(window.request_animation_frame(update))
    Some({
      unload: _ => {
        viewport.remove_event_listener("resize", listener)
        viewport.remove_event_listener("scroll", listener)
        window.remove_event_listener("resize", listener)
        if frame is Some(f) {
          window.cancel_animation_frame(f)
        }
        style.remove_property("--loomark-viewport-height") |> ignore
        style.remove_property("--loomark-viewport-top") |> ignore
        root.remove_attribute("data-loomark-bottom-obscured")
      },
      update_tagger: _ => (),
    })
  })
}
