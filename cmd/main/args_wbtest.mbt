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
test "stat mode formatting includes special permissions" {
  assert_eq(octal4(0x81A0), "0640")
  assert_eq(mode_text(0x81A0), "-rw-r-----")
  assert_eq(mode_text(0x89ED), "-rwsr-xr-x")
  assert_eq(mode_text(0x47FF), "drwxrwsrwt")
}
