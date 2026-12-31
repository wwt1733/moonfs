///|
fn sample_image(bytes : Int32) -> @block.Image raise {
  @block.Image::from_bytes(Bytes::makei(bytes, i => i.to_byte()))
}

///|
test "default sector size is 512" {
  let img = sample_image(1024)
  assert_eq(img.sector_size(), 512)
  assert_eq(img.size(), 1024L)
  assert_eq(img.sector_count(), 2L)
}

///|
test "unsupported sector size is rejected" {
  let data = Bytes::makei(4096, i => i.to_byte())
  let result = Ok(@block.Image::from_bytes(data, sector_size=600)) catch {
    e => Err(e)
  }
  assert_true(result is Err(@block.InvalidSectorSize(_)))
}

///|
test "custom sector size changes sector count" {
  let img = @block.Image::from_bytes(
    Bytes::makei(4096, i => i.to_byte()),
    sector_size=4096,
  )
  assert_eq(img.sector_count(), 1L)
}

///|
test "read returns the requested window" {
  let img = sample_image(2048)
  assert_eq(img.read(1L, 3), b"\x01\x02\x03")
}

///|
test "read past the end raises instead of truncating" {
  let img = sample_image(512)
  let result = Ok(img.read(500L, 20)) catch { e => Err(e) }
  assert_true(result is Err(@block.OutOfBounds(_)))
}

///|
test "negative offset is rejected" {
  let img = sample_image(512)
  let result = Ok(img.read(-1L, 4)) catch { e => Err(e) }
  assert_true(result is Err(@block.OutOfBounds(_)))
}

///|
test "read_sector returns exactly one sector" {
  let img = sample_image(2048)
  let sector = img.read_sector(1L)
  assert_eq(sector.length(), 512)
  assert_eq(sector.at(0), (0).to_byte())
}

///|
test "read_sectors spans consecutive sectors" {
  let img = sample_image(2048)
  let region = img.read_sectors(1L, 2L)
  assert_eq(region.length(), 1024)
}

///|
test "sector arithmetic never wraps around to the beginning of the image" {
  let img = sample_image(1024)
  // At 512 B per sector, 2^55 sectors would wrap to zero bytes.
  for n in [1L << 55, -(1L << 55), 0x7FFFFFFFFFFFFFFFL] {
    let sector = Ok(img.read_sector(n)) catch { err => Err(err) }
    assert_true(sector is Err(@block.OutOfBounds(_)))
    let region = Ok(img.read_sectors(0L, n)) catch { err => Err(err) }
    assert_true(region is Err(@block.OutOfBounds(_)))
  }
  assert_eq(img.read_sectors(2L, 0L), b"")
}

///|
test "reader keeps 64-bit offsets and never fetches zero-length or invalid requests" {
  let calls : Array[(Int64, Int32)] = []
  let img = @block.Image::from_reader(
    0x7FFFFFFFFFFFFFFFL,
    fn(at, count) {
      calls.push((at, count))
      Ok(Bytes::make(count, b'Q'))
    },
    sector_size=4096,
  )
  assert_false(img.is_memory())
  assert_eq(img.data(), b"")
  assert_true(sample_image(0).is_memory())
  assert_eq(img.size(), 0x7FFFFFFFFFFFFFFFL)
  assert_eq(img.read(0x100000003L, 3), b"QQQ")
  assert_eq(img.read_sector(0x100001L).length(), 4096)
  assert_eq(img.read(img.size(), 0), b"")
  assert_eq(img.read(img.size() - 1L, 1), b"Q")
  for (at, n) in [(-1L, 1), (0L, -1), (img.size(), 1), (img.size() - 1L, 2)] {
    let bad = Ok(img.read(at, n)) catch { err => Err(err) }
    assert_true(bad is Err(OutOfBounds(..)))
  }
  for (lba, n) in [(1L << 51, 0L), (0L, 1L << 20), (0L, 1L << 54), (-1L, 0L)] {
    let bad = Ok(img.read_sectors(lba, n)) catch { err => Err(err) }
    assert_true(bad is Err(OutOfBounds(..)))
  }
  assert_eq(calls.length(), 3)
  assert_eq(calls[0], (0x100000003L, 3))
  assert_eq(calls[1], (0x100001000L, 4096))
  assert_eq(calls[2], (img.size() - 1L, 1))
}

///|
test "reader rejects malformed geometry, short/long results and host errors" {
  let reader = fn(_at, _count) { Ok(b"abc") }
  let size = Ok(@block.Image::from_reader(-1L, reader)) catch {
    err => Err(err)
  }
  let unit = Ok(@block.Image::from_reader(8L, reader, sector_size=513)) catch {
    err => Err(err)
  }
  assert_true(size is Err(InvalidSize(_)))
  assert_true(unit is Err(InvalidSectorSize(_)))
  let img = @block.Image::from_reader(8L, reader)
  for count in [2, 4] {
    let wrong = Ok(img.read(1L, count)) catch { err => Err(err) }
    assert_true(wrong is Err(ReadFailed(..)))
  }
  let broken = @block.Image::from_reader(8L, fn(_, _) { Err("offline") })
  let io = Ok(broken.read(3L, 2)) catch { err => Err(err) }
  guard io is Err(err) else { fail("accepted failed reader") }
  assert_eq(@block.reason_of(err), "cannot read 2 byte(s) at 3: offline")
}
