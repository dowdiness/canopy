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
