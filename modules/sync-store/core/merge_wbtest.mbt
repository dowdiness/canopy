///|
test "changes to different lines are both kept" {
  let base = "# Title\n\none\ntwo\nthree"
  assert_eq(
    merge(
      base=Some(base),
      mine="# Title\n\none\ntwo\nthree!",
      theirs="# New title\n\none\ntwo\nthree",
    ),
    "# New title\n\none\ntwo\nthree!",
  )
  // Several changes on both sides, one between the others.
  assert_eq(
    merge(
      base=Some(base),
      mine="# Mine\n\none\ntwo\nthree, mine",
      theirs="# Title\n\none\ntwo, theirs\nthree",
    ),
    "# Mine\n\none\ntwo, theirs\nthree, mine",
  )
}

///|
test "of a line that both changed mine counts and the lines beside it stay" {
  assert_eq(
    merge(
      base=Some("- a\n- b\n- c"),
      mine="- a\n- B\n- c",
      theirs="- A\n- x\n- C",
    ),
    "- A\n- B\n- C",
  )
  assert_eq(
    merge(base=Some("red fox"), mine="blue fox", theirs="red cat"),
    "blue fox",
  )
  // Deleted there and changed here, and the other way round.
  assert_eq(
    merge(base=Some("a\nb\nc"), mine="a\nB\nc", theirs="a\nc"),
    "a\nB\nc",
  )
  assert_eq(merge(base=Some("a\nb\nc"), mine="a\nc", theirs="a\nB\nc"), "a\nc")
}

///|
test "insertions in one place are both kept" {
  assert_eq(
    merge(base=Some("s\n"), mine="s\nat\n", theirs="s\ncats\n"),
    "s\ncats\nat\n",
  )
  // The same one only once.
  assert_eq(merge(base=Some("s\n"), mine="s\na\n", theirs="s\na\n"), "s\na\n")
}

///|
test "a merge splits no character and invents nothing" {
  assert_eq(
    merge(base=Some("a😀b"), mine="a😁b", theirs="a😀bc"),
    "a😁b",
  )
  assert_eq(merge(base=Some(""), mine="mine", theirs="theirs"), "mine")
  assert_eq(merge(base=None, mine="mine", theirs="theirs"), "theirs\nmine")
  for text in ["", "\n", "a", "a\n", "\n\na\n\n"] {
    for other in ["", "\n", "b", "a\nb", "\na"] {
      assert_eq(merge(base=Some(text), mine=other, theirs=text), other)
      assert_eq(merge(base=Some(text), mine=text, theirs=other), other)
      assert_eq(merge(base=Some(text), mine=other, theirs=other), other)
    }
  }
}

///|
test "a place stays in its line" {
  let before = "head\nmid\ntail"
  // Above, below, and in the line itself.
  assert_eq(moved_place(8, before~, after="new\nhead\nmid\ntail"), 12)
  assert_eq(moved_place(8, before~, after="head\nmid\ntail\nnew"), 8)
  assert_eq(moved_place(8, before~, after="mid\ntail"), 3)
  assert_eq(moved_place(8, before~, after="head\nmiddle\ntail"), 8)
  assert_eq(moved_place(8, before~, after="head\nm\ntail"), 6)
  // The line went, or everything.
  assert_eq(moved_place(8, before~, after="head\ntail"), 3)
  assert_eq(moved_place(8, before~, after=""), 0)
  assert_eq(moved_place(13, before~, after=before), 13)
  assert_eq(moved_place(0, before="", after="a\nb"), 0)
  assert_eq(moved_place(1, before="ab", after="😀"), 0)
}

///|
test "every place of every text has a place in every other" {
  let texts = ["", "a", "\n", "a\nb", "b\na", "a\n\nb\n", "x\na\nb\ny", "b"]
  for before in texts {
    for after in texts {
      for place in 0..<=before.length() {
        let moved = moved_place(place, before~, after~)
        assert_true(moved >= 0 && moved <= after.length())
      }
    }
  }
}

///|
test "among many changes insertions in one place keep their order" {
  for lines in 1..<40 {
    for place in 0..<lines {
      let mine : Array[String] = []
      let theirs : Array[String] = []
      let both : Array[String] = []
      for i in 0..<lines {
        if i == place {
          mine.push("M")
          theirs.push("T")
          both.append(["T", "M"])
        }
        // An insertion beside a rewritten line would be a part of it.
        let rewritten = i < place - 1 || i > place
        mine.push(if rewritten && i % 2 == 0 { "\{i}m" } else { "\{i}" })
        theirs.push(if rewritten && i % 2 == 1 { "\{i}t" } else { "\{i}" })
        both.push(
          if !rewritten {
            "\{i}"
          } else if i % 2 == 0 {
            "\{i}m"
          } else {
            "\{i}t"
          },
        )
      }
      let base = Array::makei(lines, i => "\{i}").join("\n")
      assert_eq(
        merge(base=Some(base), mine=mine.join("\n"), theirs=theirs.join("\n")),
        both.join("\n"),
      )
    }
  }
}
