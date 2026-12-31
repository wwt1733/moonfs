///|
test "volume numbers reject overflow before wrapping to a valid volume" {
  assert_eq(parse_index("0"), Some(0))
  assert_eq(parse_index("0001"), Some(1))
  assert_eq(parse_index("2147483647"), Some(2147483647))
  for
    bad in [
      "", "-1", "+1", " 0", "abc", "2147483648", "4294967296", "4294967297", "9999999999999999999999",
    ] {
    assert_true(parse_index(bad) is None)
  }
}

///|
test "CLI rejects missing operands, unknown commands and misplaced flags" {
  for
    args in [
      [],
      ["unknown", "ls", "x"],
      ["ls"],
      ["cat", "x"],
      ["stat", "x"],
      ["export", "x", "/a"],
      ["ls", "x", "/", "extra"],
      ["ls", "x", "--volume"],
      ["ls", "x", "--volume", "0", "--volume", "1"],
      ["partitions", "x", "--volume", "0"],
      ["info", "x", "--volume", "5"],
      ["cat", "x", "/a", "--out"],
      ["cat", "x", "/a", "--out", "--volume", "1"],
      ["stat", "x", "/a", "--out", "tmp"],
      ["cat", "x", "/a", "--bad"],
      ["cat", "x", "/a", "--out", "a", "--out", "b"],
    ] {
    assert_true(parse_command(args) is Err(_))
  }
}

///|
test "CLI options can be interleaved and -- protects literal paths" {
  guard parse_command([
      "cat", "--volume", "1", "x", "--out", "file", "--", "--name",
    ])
    is Ok(cmd) else {
    fail("expected valid cat command")
  }
  assert_eq(cmd.volume, 1)
  assert_eq(cmd.path, "--name")
  assert_eq(cmd.output, Some("file"))
  guard parse_command(["ls", "image"]) is Ok(ls) else { fail("expected ls") }
  assert_eq(ls.volume, 0)
  assert_eq(ls.path, "/")
}

///|
test "JSON is opt-in only for metadata commands and respects literal paths" {
  for action in ["info", "partitions", "ls", "streams"] {
    guard parse_command(["--json", action, "disk"]) is Ok(cmd) else {
      fail(action)
    }
    assert_true(cmd.json)
  }
  guard parse_command([
      "stat", "disk", "--json", "--volume", "1", "--", "--json",
    ])
    is Ok(stat) else {
    fail("stat --json")
  }
  assert_true(stat.json)
  assert_eq(stat.path, "--json")
  assert_eq(stat.volume, 1)
  guard parse_command(["ls", "disk", "--", "--json"]) is Ok(ls) else {
    fail("literal")
  }
  assert_false(ls.json)
  for
    args in [
      ["ls", "disk", "--json", "--json"],
      ["cat", "disk", "/foo", "--json"],
      ["export", "disk", "/foo", "dest", "--json"],
    ] {
    assert_true(parse_command(args) is Err(_))
  }
}

///|
test "CLI accepts unsigned decimal byte ranges without narrowing to 32 bits" {
  guard parse_command([
      "cat", "--length", "0", "disk", "/x", "--offset", "4294967297",
    ])
    is Ok(cat) else {
    fail("valid window rejected")
  }
  assert_eq(cat.offset, 4294967297L)
  assert_eq(cat.length, 0L)
  guard parse_command([
      "export", "disk", "/x", "out", "--length", "9223372036854775807",
    ])
    is Ok(cmd) else {
    fail("max length rejected")
  }
  assert_eq(cmd.offset, 0L)
  assert_eq(cmd.length, 0x7FFFFFFFFFFFFFFFL)
  for flag in ["--offset", "--length"] {
    for
      bad in [
        "", "+1", "-1", " 2", "2.0", "0x10", "9223372036854775808", "18446744073709551616",
      ] {
      assert_true(parse_command(["cat", "d", "p", flag, bad]) is Err(_))
    }
    assert_true(parse_command(["stat", "d", "p", flag, "0"]) is Err(_))
    assert_true(
      parse_command(["export", "d", "p", "f", flag, "1", flag, "1"]) is Err(_),
    )
    assert_true(parse_command(["cat", "d", "p", flag]) is Err(_))
  }
}
