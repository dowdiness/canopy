///|
fn fitted_top(
  requested : Double,
  line_height : Double,
  readable_top : Double,
  readable_bottom : Double,
) -> Double {
  if requested + line_height > readable_bottom {
    readable_bottom - line_height
  } else if requested < readable_top {
    readable_top
  } else {
    requested
  }
}

///|
priv struct TextViewport {
  top : Double
  height : Double
  scroll_top : Double
  padding_top : Double
  scroll_padding_bottom : Double
}

///|
fn TextViewport::content_origin(self : TextViewport) -> Double {
  self.top - self.scroll_top
}

///|
fn TextViewport::readable(self : TextViewport) -> (Double, Double) {
  (
    self.top + self.padding_top,
    self.top + self.height - self.scroll_padding_bottom,
  )
}

///|
priv enum ScrollAdjustment {
  Keep
  Move(Double)
}

///|
fn scroll_adjustment(delta : Double) -> ScrollAdjustment {
  if delta.abs() >= 0.5 {
    Move(delta)
  } else {
    Keep
  }
}

///|
fn at_scroll_end(top : Double, height : Double, scroll_height : Double) -> Bool {
  top > 0.0 && top + height >= scroll_height - 0.5
}

///|
fn viewport_layout_height(visible_height : Double, scale : Double) -> Double {
  visible_height * scale
}

///|
fn viewport_layout_top(
  visible_top : Double,
  scale : Double,
  previous_top : Double,
  layout_height : Double,
  height : Double,
) -> Double {
  if (scale - 1.0).abs() < 0.01 {
    visible_top
  } else {
    previous_top.clamp(
      min=0.0,
      max=if height < layout_height { layout_height - height } else { 0.0 },
    )
  }
}

///|
fn bottom_bar_obscured(
  visible_height : Double,
  layout_height : Double,
  baseline_height : Double,
) -> Bool {
  visible_height < layout_height - 1.0 ||
  layout_height < baseline_height - 100.0
}

///|
fn viewport_baseline_height(
  previous_height : Double,
  previous_outer_height : Double,
  previous_width : Double,
  layout_height : Double,
  outer_height : Double,
  width : Double,
) -> Double {
  if width != previous_width ||
    outer_height <= 0.0 ||
    previous_outer_height <= 0.0 {
    layout_height
  } else {
    Double::max(
      layout_height,
      previous_height + outer_height - previous_outer_height,
    )
  }
}
