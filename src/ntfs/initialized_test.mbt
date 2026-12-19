///|
test "NTFS: valid length limits plain and named data, including a partial cluster" {
  let img = cz_image([0x41, 0x42, 0x43, 0x44], 512)
  let runs : Array[@ntfs.Run] = [
    { vcn: 0L, lcn: 1L, clusters: 1L, sparse: false, },
  ]
  for name in ["", "meta"] {
    let attr = {
      ..cz_attr(0, 4L, 512L),
      flags: 0L,
      name,
      initialized_size: 2L,
      runs,
    }
    assert_eq(
      @ntfs.read_attribute_data(img, cz_volume(), attr, "file"),
      b"AB\x00\x00",
    )
    // Fully uninitialized content must not require any mapped clusters.
    let empty = { ..attr, initialized_size: 0L, runs: [], }
    assert_eq(
      @ntfs.read_attribute_data(img, cz_volume(), empty, "file"),
      Bytes::make(4, b'\x00'),
    )
  }
}

///|
test "NTFS: valid length applies after LZNT1 decompression" {
  let img = cz_image([0x05, 0xB0, 0x02, 0x41, 0x00, 0x00], 512)
  let runs : Array[@ntfs.Run] = [
    { vcn: 0L, lcn: 1L, clusters: 1L, sparse: false, },
  ]
  let attr = { ..cz_attr(2, 4L, 512L), initialized_size: 2L, runs, }
  assert_eq(@ntfs.read_compressed(img, cz_volume(), attr, runs), b"AA\x00\x00")
  assert_eq(
    @ntfs.read_attribute_data(img, cz_volume(), attr, "compressed"),
    b"AA\x00\x00",
  )
}

///|
test "NTFS: no disk read beyond valid length and no logical truncation" {
  let img = cz_image([0x5A], 1023)
  // Only the first cluster is mapped. The last 488 bytes have no valid data.
  let runs : Array[@ntfs.Run] = [
    { vcn: 0L, lcn: 1L, clusters: 1L, sparse: false, },
  ]
  for flags in [0L, 1L] {
    let attr = {
      ..cz_attr(0, 1000L, 512L),
      initialized_size: 512L,
      flags,
      runs,
    }
    let bytes = @ntfs.read_attribute_data(img, cz_volume(), attr, "partial")
    assert_eq(bytes.length(), 1000)
    assert_eq(bytes[511], b'Z')
    assert_eq(bytes[512:].to_owned(), Bytes::make(488, b'\x00'))
  }
}
