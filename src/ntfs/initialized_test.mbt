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

///|
test "NTFS: run reads cross large sparse spans without truncating offsets" {
  let calls : Array[(Int64, Int32)] = []
  let img = @block.Image::from_reader(0x100010000L, fn(at, count) {
    calls.push((at, count))
    Ok(Bytes::make(count, b'Z'))
  })
  let runs : Array[@ntfs.Run] = [
    { vcn: 0L, lcn: -1L, clusters: 0x800000L, sparse: true, },
    { vcn: 0x800000L, lcn: 0x800001L, clusters: 3L, sparse: false, },
    { vcn: 0x800003L, lcn: -1L, clusters: 2L, sparse: true, },
  ]
  let result = @ntfs.read_from_runs(img, 0L, 512, runs, 0xFFFFFFFEL, 1540L)
  assert_eq(result, b"\x00\x00" + Bytes::make(1536, b'Z') + b"\x00\x00")
  assert_eq(calls.length(), 1)
  assert_eq(calls[0], (0x100000200L, 1536))
  for
    (at, count) in [
      (-1L, 1L),
      (0L, -1L),
      (0L, 0x100000000L),
      (0x7FFFFFFFFFFFFFFFL, 1L),
    ] {
    let bad = Ok(@ntfs.read_from_runs(img, 0L, 512, runs, at, count)) catch {
      err => Err(err)
    }
    assert_true(bad is Err(Corrupt(_)))
  }
  let wrapped = [{ ..runs[1], vcn: 0L, lcn: 1L << 55, }]
  let bad = Ok(@ntfs.read_from_runs(img, 0L, 512, wrapped, 0L, 1L)) catch {
    err => Err(err)
  }
  assert_true(bad is Err(Corrupt(_)))
  assert_eq(calls.length(), 1)
}
