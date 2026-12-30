///|
test "stat mode formatting includes special permissions" {
  assert_eq(octal4(0x81A0), "0640")
  assert_eq(mode_text(0x81A0), "-rw-r-----")
  assert_eq(mode_text(0x89ED), "-rwsr-xr-x")
  assert_eq(mode_text(0x47FF), "drwxrwsrwt")
}

///|
test "JSON integers retain the exact decimal digits of a large file offset" {
  assert_eq(number(9007199254740993L).stringify(), "9007199254740993")
  assert_eq(number(9223372036854775807L).stringify(), "9223372036854775807")
}
