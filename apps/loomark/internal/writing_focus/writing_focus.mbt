///|
pub struct Range {
  start : Double
  end : Double
}

///|
pub suberror InvalidRange {
  UnorderedEndpoints(start~ : Double, end~ : Double)
}

///|
pub fn Range::Range(start : Double, end : Double) -> Range raise InvalidRange {
  guard start <= end else { raise UnorderedEndpoints(start~, end~) }
  { start, end, }
}

///|
fn Range::intersection(self : Range, other : Range) -> Range? {
  let start = self.start.max(other.start)
  let end = self.end.min(other.end)
  if start < end {
    Some({ start, end, })
  } else {
    None
  }
}

///|
pub struct ShadePlacement {
  top_in_viewport : Double
  top_in_content : Double
  height : Double
}

///|
pub fn calculate_shade_placement(
  content_range : Range,
  viewport_range : Range,
) -> ShadePlacement? {
  content_range
  .intersection(viewport_range)
  .map(visible => {
    top_in_viewport: visible.start - viewport_range.start,
    top_in_content: visible.start,
    height: visible.end - visible.start,
  })
}

///|
pub(all) enum WritingIntent {
  Reading
  Writing
  TabNavigation
}

///|
pub fn WritingIntent::settle(
  self : WritingIntent,
  focused~ : Bool,
) -> WritingIntent {
  match self {
    TabNavigation => if focused { Writing } else { Reading }
    Reading | Writing => self
  }
}

///|
pub(all) struct Presentation {
  range : Range
  engaged : Bool
  reduced_motion : Bool
}

///|
pub enum Dimming {
  Unchanged
  Immediate(Range)
  Animated(Range)
}

///|
pub fn Presentation::dimming(
  self : Presentation,
  previous : Presentation?,
  geometry_changed~ : Bool,
) -> Dimming {
  let animate = match previous {
    None => false
    Some(prev) => {
      let engagement_changed = prev.engaged != self.engaged
      let range_changed = self.engaged &&
        (
          prev.range.start != self.range.start ||
          prev.range.end != self.range.end
        )
      if !geometry_changed &&
        !engagement_changed &&
        prev.reduced_motion == self.reduced_motion &&
        !range_changed {
        return Unchanged
      }
      !self.reduced_motion && (!geometry_changed || engagement_changed)
    }
  }
  let range = if self.engaged {
    self.range
  } else {
    { start: 0.0, end: @double.infinity, }
  }
  if animate {
    Animated(range)
  } else {
    Immediate(range)
  }
}

///|
pub(all) struct Caret {
  x : Double
  y : Double
  scroll_top : Double
}

///|
pub(all) enum CaretCause {
  Navigation
  Edit
  Reflow
}

///|
pub enum CaretMove {
  Still
  Scroll
  Jump
  Glide
}

///|
pub fn caret_move(
  previous : Caret,
  next : Caret,
  cause : CaretCause,
) -> CaretMove {
  let moved = previous.x != next.x || previous.y != next.y
  let scrolled = previous.scroll_top != next.scroll_top
  match (moved, scrolled, cause) {
    (false, false, _) => Still
    (false, true, _) => Scroll
    (true, false, Navigation) => Glide
    (true, _, _) => Jump
  }
}

///|
pub enum SelectionEnd {
  Collapsed(Int32)
  Endpoint(Int32)
}

///|
pub fn selection_end(
  selection_start : Int32,
  selection_end : Int32,
  backward~ : Bool,
  editable_focus~ : Bool,
) -> SelectionEnd {
  if selection_start == selection_end && editable_focus {
    Collapsed(selection_start)
  } else if backward {
    Endpoint(selection_start)
  } else {
    Endpoint(selection_end)
  }
}

///|
pub(all) struct MeasuredCaret {
  offset : Int32
  x : Double
  y : Double
}

///|
pub(all) enum CaretHistory {
  Unmeasured
  OtherText
  SameText(MeasuredCaret)
}

///|
pub enum CaretMeasure {
  Cached(MeasuredCaret)
  Measure(CaretCause)
}

///|
pub fn caret_measure(history : CaretHistory, offset : Int32) -> CaretMeasure {
  match history {
    SameText(measured) if measured.offset == offset => Cached(measured)
    Unmeasured => Measure(Reflow)
    OtherText => Measure(Edit)
    SameText(_) => Measure(Navigation)
  }
}

///|
pub fn drawn_caret_x(
  x : Double,
  layer_width~ : Double,
  half_width~ : Double,
) -> Double {
  x.clamp(min=half_width, max=layer_width - half_width)
}

///|
const DIMMING_DURATION_MS : Double = 220.0

///|
const REVEAL_DURATION_MS : Double = 160.0

///|
const DIMMING_EASING : String = "cubic-bezier(0.215, 0.61, 0.355, 1)"

///|
const REVEAL_EASING : String = "cubic-bezier(0.23, 1, 0.32, 1)"

///|
const UNFOCUSED_TEXT_OPACITY : Double = 0.5

///|
pub(all) struct FadeTiming {
  from_opacity : Double
  to_opacity : Double
  duration_ms : Double
  easing : String
}

///|
pub(all) enum ActiveFade {
  Pending(FadeTiming, current_time_ms~ : Double?, playback_rate~ : Double)
  Running(
    FadeTiming,
    start_time_ms~ : Double,
    current_time_ms~ : Double,
    playback_rate~ : Double,
  )
}

///|
pub enum Fade {
  Continue(ActiveFade)
  Start(FadeTiming)
  SetOpacity(Double)
}

///|
pub(all) enum OpacitySample {
  Still(Double)
  Animating(Double, ActiveFade)
}

///|
pub fn Fade::target_opacity(self : Fade) -> Double {
  match self {
    SetOpacity(opacity) => opacity
    Start(timing) => timing.to_opacity
    Continue(active) => active.timing().to_opacity
  }
}

///|
pub fn ActiveFade::timing(self : ActiveFade) -> FadeTiming {
  match self {
    Pending(timing, ..) | Running(timing, ..) => timing
  }
}

///|
fn ActiveFade::elapsed_ms(
  self : ActiveFade,
  timeline_time_ms : Double?,
) -> Double? {
  match self {
    Pending(_, current_time_ms~, ..) => current_time_ms
    Running(_, start_time_ms~, current_time_ms~, playback_rate~) =>
      Some(
        match timeline_time_ms {
          Some(now) => (now - start_time_ms) * playback_rate
          None => current_time_ms
        },
      )
  }
}

///|
fn calculate_fade(
  current_opacity : Double,
  target_opacity : Double,
  previous : ActiveFade?,
  timeline_time_ms : Double?,
  animate~ : Bool,
) -> Fade {
  guard animate else { return SetOpacity(target_opacity) }
  match previous {
    Some(active) if active.timing().to_opacity == target_opacity =>
      match active.elapsed_ms(timeline_time_ms) {
        Some(elapsed) if elapsed >= active.timing().duration_ms =>
          SetOpacity(target_opacity)
        _ => Continue(active)
      }
    _ if current_opacity == target_opacity => SetOpacity(target_opacity)
    _ => {
      let dimming = target_opacity > current_opacity
      Start({
        from_opacity: current_opacity,
        to_opacity: target_opacity,
        duration_ms: if dimming {
          DIMMING_DURATION_MS
        } else {
          REVEAL_DURATION_MS
        },
        easing: if dimming {
          DIMMING_EASING
        } else {
          REVEAL_EASING
        },
      })
    }
  }
}

///|
fn merge_settled_ranges(
  samples : ArrayView[(Range, OpacitySample)],
) -> ArrayView[(Range, OpacitySample)] {
  let ranges : Array[(Range, OpacitySample)] = []
  for sample in samples {
    let (range, opacity_sample) = sample
    match (ranges.last(), opacity_sample) {
      (_, Still(0.0)) => ()
      (Some((prev_range, Still(prev_opacity))), Still(opacity)) if prev_range.end ==
        range.start &&
        prev_opacity == opacity =>
        ranges[ranges.length() - 1] = (
          { start: prev_range.start, end: range.end, },
          Still(opacity),
        )
      _ => ranges.push(sample)
    }
  }
  ranges[:]
}

///|
pub fn calculate_dimming_ranges(
  focus_range : Range,
  previous : ArrayView[(Range, OpacitySample)],
  timeline_time_ms : Double?,
  animate~ : Bool,
) -> ArrayView[(Range, Fade)] {
  let previous = merge_settled_ranges(previous)
  let boundaries = [0.0, @double.infinity, focus_range.start, focus_range.end]
  for sample in previous {
    boundaries.push(sample.0.start)
    boundaries.push(sample.0.end)
  }
  boundaries.sort()
  boundaries.dedup()
  let ranges : Array[(Range, Fade)] = []
  for i in 0..<(boundaries.length() - 1) {
    let start = boundaries[i]
    let end = boundaries[i + 1]
    let overlay_opacity = if start >= focus_range.start &&
      end <= focus_range.end {
      0.0
    } else {
      1.0 - UNFOCUSED_TEXT_OPACITY
    }
    let sample = match
      previous.binary_search_by(s => {
        if s.0.end <= start {
          -1
        } else if s.0.start > start {
          1
        } else {
          0
        }
      }) {
      Ok(idx) => previous[idx].1
      Err(_) => Still(0.0)
    }
    let (visible_opacity, active) = match sample {
      Still(opacity) => (opacity, None)
      Animating(opacity, active) => (opacity, Some(active))
    }
    match
      calculate_fade(
        visible_opacity,
        overlay_opacity,
        active,
        timeline_time_ms,
        animate~,
      ) {
      SetOpacity(0.0) => ()
      fade => ranges.push(({ start, end, }, fade))
    }
  }
  ranges[:]
}

///|
pub struct LineRange {
  first : Int32
  last : Int32
}

///|
pub struct WritingGroups {
  priv source : @text_lines.TextLines
  priv groups : ArrayView[LineRange]
}

///|
priv struct FenceMarker {
  character : Char
  length : Int32
}

///|
priv enum FenceLine {
  Bare(FenceMarker)
  Annotated(FenceMarker)
}

///|
fn without_quote_prefix(text : StringView) -> StringView {
  for rest = text {
    let unindented = rest.trim_start(chars=" ")
    if rest.length() - unindented.length() > 3 {
      break rest
    }
    match unindented {
      ['>', .. remaining] =>
        continue match remaining {
            [' ' | '\t', .. rest] => rest
            _ => remaining
          }
      _ => break rest
    }
  }
}

///|
fn parse_fence(content : StringView) -> FenceLine? {
  let marker_text = content.trim_start(chars=" ")
  guard content.length() - marker_text.length() <= 3 else { return None }
  let (character, repeated) : (Char, StringView) = match marker_text {
    ['`', ..] => ('`', "`")
    ['~', ..] => ('~', "~")
    _ => return None
  }
  let rest = marker_text.trim_start(chars=repeated)
  let length = marker_text.length() - rest.length()
  guard length >= 3 else { return None }
  let marker = { character, length, }
  if rest.trim().is_empty() {
    Some(Bare(marker))
  } else if character == '`' && rest.contains("`") {
    None
  } else {
    Some(Annotated(marker))
  }
}

///|
fn next_fence(open : FenceMarker?, line : FenceLine?) -> FenceMarker? {
  match (open, line) {
    (Some(open), Some(Bare(close))) if close.character == open.character &&
      close.length >= open.length => None
    (None, Some(Bare(marker) | Annotated(marker))) => Some(marker)
    _ => open
  }
}

///|
fn has_code_indent(content : StringView) -> Bool {
  content.has_prefix("    ") || content.has_prefix("\t")
}

///|
fn find_group_end(lines : ArrayView[String], first : Int32) -> Int32 {
  let indented = has_code_indent(without_quote_prefix(lines[first][:]))
  for end = first, fence = None; end < lines.length(); {
    let content = without_quote_prefix(lines[end][:])
    if fence is None && content.trim().is_empty() {
      let next_content = lines[end + 1:].search_by(line => {
        !without_quote_prefix(line[:]).trim().is_empty()
      })
      match next_content {
        Some(offset) if indented &&
          has_code_indent(without_quote_prefix(lines[end + 1 + offset][:])) =>
          continue end + 1 + offset, fence
        _ => break end
      }
    }
    continue end + 1, next_fence(fence, parse_fence(content))
  } nobreak {
    lines.length()
  }
}

///|
fn group_lines(lines : ArrayView[String]) -> ArrayView[LineRange] {
  let groups : Array[LineRange] = []
  for first = 0; first < lines.length(); {
    if without_quote_prefix(lines[first][:]).trim().is_empty() {
      continue first + 1
    }
    let end = find_group_end(lines, first)
    groups.push({ first, last: end - 1, })
    continue end
  }
  groups[:]
}

///|
pub fn WritingGroups::WritingGroups(
  source : @text_lines.TextLines,
) -> WritingGroups {
  { source, groups: group_lines(source.lines()), }
}

///|
fn group_at(groups : ArrayView[LineRange], line : Int32) -> LineRange? {
  match
    groups.binary_search_by(g => {
      if g.last < line {
        -1
      } else if g.first > line {
        1
      } else {
        0
      }
    }) {
    Ok(idx) => Some(groups[idx])
    Err(_) => None
  }
}

///|
pub fn WritingGroups::focus_lines(
  self : WritingGroups,
  start~ : Int32,
  end~ : Int32,
) -> LineRange raise @text_lines.InvalidSelection {
  let selection = self.source.selected_lines(start~, end~)
  let (first_line, last_line) = match selection {
    Caret(line) => (line, line)
    Span(first~, last~) => (first, last)
  }
  let first = match group_at(self.groups, first_line) {
    Some(group) => group.first
    None if selection is Caret(_) =>
      match self.groups.binary_search_by(g => g.first.compare(first_line)) {
        Err(idx) if idx > 0 => self.groups[idx - 1].first
        _ => first_line
      }
    None => first_line
  }
  let last = match group_at(self.groups, last_line) {
    Some(group) => group.last
    None => last_line
  }
  { first, last, }
}

///|
pub fn WritingGroups::focus_range(
  self : WritingGroups,
  lines : LineRange,
  top~ : Double,
  bottom~ : Double,
) -> Range raise InvalidRange {
  Range(
    if lines.first == 0 {
      0.0
    } else {
      top
    },
    if lines.last == self.source.lines().length() - 1 {
      @double.infinity
    } else {
      bottom
    },
  )
}
