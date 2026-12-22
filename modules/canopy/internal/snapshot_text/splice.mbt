///|
/// The single grapheme-aligned splice that turns `old_text` into `new_text`:
/// the longest common prefix and suffix of whole grapheme clusters are kept
/// and the middle is replaced. Equal texts yield an empty splice at the end of
/// the text.
///
/// ASCII appends without a CR/LF join take a fast path; every other change
/// uses the cluster scan so a splice never cuts a grapheme or surrogate pair.
pub fn plan_splice(old_text : String, new_text : String) -> @text_change.Edit {
  match fast_append_edit(old_text, new_text) {
    Some(edit) => edit
    None => {
      let old_boundaries = @moji.grapheme_boundaries(old_text)
      let new_boundaries = @moji.grapheme_boundaries(new_text)
      let prefix_count = find_common_prefix_cluster_count(
        old_text, old_boundaries, new_text, new_boundaries,
      )
      let suffix_count = find_common_suffix_cluster_count(
        old_text, old_boundaries, new_text, new_boundaries, prefix_count,
      )
      let start = old_boundaries[prefix_count]
      let old_end = old_boundaries[old_boundaries.length() - 1 - suffix_count]
      let new_end = new_boundaries[new_boundaries.length() - 1 - suffix_count]
      { start, end: old_end, text: new_text[start:new_end].to_owned(), }
    }
  }
}

///|
/// Append fast path: `new_text` is `old_text` plus ASCII that starts a new
/// grapheme cluster, so the end of `old_text` stays a cluster boundary.
fn fast_append_edit(old_text : String, new_text : String) -> @text_change.Edit? {
  let end = old_text.length()
  if old_text == new_text {
    return Some({ start: end, end, text: "", })
  }
  guard new_text.has_prefix(old_text) else { return None }
  let suffix = new_text[end:]
  for ch in suffix {
    guard ch.is_ascii() else { return None }
  }
  guard !ascii_append_joins_last_cluster(old_text, suffix) else { return None }
  Some({ start: end, end, text: suffix.to_owned(), })
}

///|
/// Whether a non-empty ASCII `suffix` joins the last grapheme cluster of
/// `text`. Under UAX #29 an ASCII code point is never Extend, ZWJ,
/// SpacingMark, Extended_Pictographic, Regional_Indicator, Hangul or an InCB
/// consonant, so only GB3 (CR × LF) and GB9b (Prepend ×) can hold across the
/// seam.
fn ascii_append_joins_last_cluster(text : String, suffix : StringView) -> Bool {
  guard text.length() > 0 else { return false }
  let last = text.length() - 1
  let (code_point, _) = match
    @moji.decode_codepoint_at(text, if last > 0 { last - 1 } else { last }) {
    // A surrogate pair ending the text decodes as one code point.
    (pair, next) if last > 0 && next == text.length() => (pair, next)
    _ => @moji.decode_codepoint_at(text, last)
  }
  match @moji.gcb_of(code_point) {
    Prepend => true
    CR => suffix.has_prefix("\n")
    _ => false
  }
}
