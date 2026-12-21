// Text diffing utilities for deriving exact `@text_change.Edit`s from a
// before/after source pair when the actual edit is unknown.

///|
/// The single grapheme-aligned splice that turns `old_text` into `new_text`:
/// the longest common prefix and suffix of whole grapheme clusters are kept
/// and the middle is replaced. Equal texts yield an empty splice at the end of
/// the text.
///
/// ASCII appends without a CR/LF join take a fast path; every other change
/// uses the cluster scan so a splice never cuts a grapheme or surrogate pair.
pub fn compute_edit(old_text : String, new_text : String) -> @text_change.Edit {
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

///|
priv enum DiffStep {
  Equal(Int32)
  Insert(Int32)
  Delete(Int32)
}

///|
/// Sequential edits turning `old_text` into `new_text`: each edit is expressed
/// against the text produced by the edits before it. Disjoint changes stay
/// separate while the cluster LCS matrix stays bounded.
fn compute_text_edits(
  old_text : String,
  new_text : String,
) -> Array[@text_change.Edit] {
  if old_text == new_text {
    return []
  }
  let old_boundaries = @moji.grapheme_boundaries(old_text)
  let new_boundaries = @moji.grapheme_boundaries(new_text)
  let prefix_count = find_common_prefix_cluster_count(
    old_text, old_boundaries, new_text, new_boundaries,
  )
  let suffix_count = find_common_suffix_cluster_count(
    old_text, old_boundaries, new_text, new_boundaries, prefix_count,
  )
  let old_cluster_count = old_boundaries.length() - 1
  let new_cluster_count = new_boundaries.length() - 1
  let old_mid_count = old_cluster_count - prefix_count - suffix_count
  let new_mid_count = new_cluster_count - prefix_count - suffix_count
  let start_offset = old_boundaries[prefix_count]
  let old_mid_utf16_len = old_boundaries[prefix_count + old_mid_count] -
    start_offset
  let new_mid_utf16_len = new_boundaries[prefix_count + new_mid_count] -
    new_boundaries[prefix_count]
  let old_cells = old_mid_count + 1
  let new_cells = new_mid_count + 1
  // Preserve separated edits only while the LCS matrix stays bounded.
  // Large changed middles use one grapheme-aligned replacement instead.
  if old_mid_count == 0 || new_mid_count == 0 || old_cells > 65536 / new_cells {
    let new_start = new_boundaries[prefix_count]
    return [
      {
        start: start_offset,
        end: start_offset + old_mid_utf16_len,
        text: new_text[new_start:new_start + new_mid_utf16_len].to_owned(),
      },
    ]
  }
  let steps = compute_diff_steps(
    old_text, old_boundaries, prefix_count, old_mid_count, new_text, new_boundaries,
    prefix_count, new_mid_count,
  )
  diff_steps_to_edits(steps, start_offset, new_text)
}

///|
fn compute_diff_steps(
  old_text : String,
  old_boundaries : Array[Int32],
  old_start : Int32,
  old_count : Int32,
  new_text : String,
  new_boundaries : Array[Int32],
  new_start : Int32,
  new_count : Int32,
) -> Array[DiffStep] {
  let dp : Array[Array[Int32]] = []
  for i = 0; i <= old_count; i = i + 1 {
    let row : Array[Int32] = []
    for j = 0; j <= new_count; j = j + 1 {
      row.push(0)
    }
    dp.push(row)
  }
  for i = 1; i <= old_count; i = i + 1 {
    for j = 1; j <= new_count; j = j + 1 {
      let old_idx = old_start + i - 1
      let new_idx = new_start + j - 1
      if cluster_equal_at(
          old_text, old_boundaries, old_idx, new_text, new_boundaries, new_idx,
        ) {
        dp[i][j] = dp[i - 1][j - 1] + 1
      } else if dp[i][j - 1] >= dp[i - 1][j] {
        dp[i][j] = dp[i][j - 1]
      } else {
        dp[i][j] = dp[i - 1][j]
      }
    }
  }
  let reversed : Array[DiffStep] = []
  let mut i = old_count
  let mut j = new_count
  while i > 0 || j > 0 {
    let old_idx = old_start + i - 1
    let new_idx = new_start + j - 1
    if i > 0 &&
      j > 0 &&
      cluster_equal_at(
        old_text, old_boundaries, old_idx, new_text, new_boundaries, new_idx,
      ) {
      reversed.push(
        Equal(old_boundaries[old_idx + 1] - old_boundaries[old_idx]),
      )
      i = i - 1
      j = j - 1
    } else if j > 0 && (i == 0 || dp[i][j - 1] >= dp[i - 1][j]) {
      reversed.push(
        Insert(new_boundaries[new_idx + 1] - new_boundaries[new_idx]),
      )
      j = j - 1
    } else {
      reversed.push(
        Delete(old_boundaries[old_idx + 1] - old_boundaries[old_idx]),
      )
      i = i - 1
    }
  }
  let steps : Array[DiffStep] = []
  for idx = reversed.length() - 1; idx >= 0; idx = idx - 1 {
    steps.push(reversed[idx])
  }
  steps
}

///|
/// `pending_start` is a position in the evolving text, which equals the same
/// position in `new_text` because every earlier edit has already been applied.
fn push_pending_edit(
  edits : Array[@text_change.Edit],
  new_text : String,
  pending_start : Int32,
  pending_delete_len : Int32,
  pending_insert_len : Int32,
  has_pending : Bool,
) -> Unit {
  if has_pending {
    edits.push({
      start: pending_start,
      end: pending_start + pending_delete_len,
      text: new_text[pending_start:pending_start + pending_insert_len].to_owned(),
    })
  }
}

///|
fn diff_steps_to_edits(
  steps : Array[DiffStep],
  start_offset : Int32,
  new_text : String,
) -> Array[@text_change.Edit] {
  let edits : Array[@text_change.Edit] = []
  let mut cursor = start_offset
  let mut pending_start = 0
  let mut pending_delete_len = 0
  let mut pending_insert_len = 0
  let mut has_pending = false
  // cursor tracks position in the *new* text. Delete consumes from old
  // text only (no cursor advance); Insert and Equal advance in new text.
  for step in steps {
    match step {
      Equal(width) => {
        push_pending_edit(
          edits, new_text, pending_start, pending_delete_len, pending_insert_len,
          has_pending,
        )
        has_pending = false
        pending_delete_len = 0
        pending_insert_len = 0
        cursor = cursor + width
      }
      Delete(width) => {
        if !has_pending {
          pending_start = cursor
          has_pending = true
        }
        pending_delete_len = pending_delete_len + width
      }
      Insert(width) => {
        if !has_pending {
          pending_start = cursor
          has_pending = true
        }
        pending_insert_len = pending_insert_len + width
        cursor = cursor + width
      }
    }
  }
  push_pending_edit(
    edits, new_text, pending_start, pending_delete_len, pending_insert_len, has_pending,
  )
  edits
}

///|
fn cluster_equal_at(
  s1 : String,
  s1_boundaries : Array[Int32],
  s1_idx : Int32,
  s2 : String,
  s2_boundaries : Array[Int32],
  s2_idx : Int32,
) -> Bool {
  s1[s1_boundaries[s1_idx]:s1_boundaries[s1_idx + 1]] ==
  s2[s2_boundaries[s2_idx]:s2_boundaries[s2_idx + 1]]
}

///|
fn find_common_prefix_cluster_count(
  s1 : String,
  s1_boundaries : Array[Int32],
  s2 : String,
  s2_boundaries : Array[Int32],
) -> Int32 {
  let s1_count = s1_boundaries.length() - 1
  let s2_count = s2_boundaries.length() - 1
  let mut prefix_count = 0
  while prefix_count < s1_count &&
        prefix_count < s2_count &&
        cluster_equal_at(
          s1, s1_boundaries, prefix_count, s2, s2_boundaries, prefix_count,
        ) {
    prefix_count += 1
  }
  prefix_count
}

///|
fn find_common_suffix_cluster_count(
  s1 : String,
  s1_boundaries : Array[Int32],
  s2 : String,
  s2_boundaries : Array[Int32],
  prefix_count : Int32,
) -> Int32 {
  let s1_count = s1_boundaries.length() - 1
  let s2_count = s2_boundaries.length() - 1
  let mut suffix_count = 0
  while suffix_count < s1_count - prefix_count &&
        suffix_count < s2_count - prefix_count &&
        cluster_equal_at(
          s1,
          s1_boundaries,
          s1_count - suffix_count - 1,
          s2,
          s2_boundaries,
          s2_count - suffix_count - 1,
        ) {
    suffix_count += 1
  }
  suffix_count
}
