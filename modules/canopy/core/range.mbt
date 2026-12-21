///|
/// A half-open UTF-16 source range `[start, end)` for projection nodes,
/// source maps, selections and move validation.
///
/// Canopy owns this location type: Loom no longer exposes a source range, and
/// `@seam` / `@diagnostic` ranges belong to syntax and diagnostics. Do not pass
/// eg-walker item-space ranges here.
#derive(Debug, Eq, Hash, Compare)
pub(all) struct Range {
  start : Int32
  end : Int32
}

///|
pub impl Show for Range with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub fn Range::new(start : Int32, end : Int32) -> Range {
  { start, end, }
}

///|
/// Whether `pos` lies in `[start, end)`.
pub fn Range::contains(self : Range, pos : Int32) -> Bool {
  pos >= self.start && pos < self.end
}

///|
pub fn Range::length(self : Range) -> Int32 {
  self.end - self.start
}

///|
/// The shorter of two ranges; `self` wins a tie.
pub fn Range::minimum_by_length(self : Range, other : Range) -> Range {
  @cmp.minimum_by_key(self, other, Range::length)
}
