///|
/// 在内存镜像上取得基准，外部读取器上的任意区间及分块结果必须与基准切片相同。
fn check_file_ranges(
  file : @vfs.File,
  expected : Bytes,
  chunk : Int32,
) -> Unit raise {
  assert_eq(file.size, expected.length().to_int64())
  let rng = @random.Rand::pcg(1733UL, 65536UL)
  let offsets = [
    0,
    1,
    511,
    512,
    1023,
    4095,
    4096,
    65535,
    65536,
    65537,
    expected.length() - 1,
    expected.length(),
    expected.length() + 1,
  ]
  for _ in 0..<16 {
    offsets.push(rng.int(limit=expected.length() + 3))
  }
  for at in offsets {
    let length = rng.int(limit=8192)
    let start = at.min(expected.length())
    let end = (at + length).min(expected.length())
    assert_eq(
      file.read_at(at.to_int64(), length.to_int64()),
      expected[start:end].to_owned(),
    )
  }
  assert_eq(file.read_at(0L, 0L), b"")
  assert_eq(file.read_at(0x7FFFFFFFFFFFFFFFL, 0x7FFFFFFFFFFFFFFFL), b"")
  let mut cursor = 0
  let copied = file.copy_to(
    fn(data) {
      let end = cursor + data.length()
      if data.length() <= 0 ||
        data.length() > chunk ||
        end > expected.length() ||
        data != expected[cursor:end].to_owned() {
        return Err("chunk has the wrong length or content")
      }
      cursor = end
      Ok(())
    },
    chunk_size=chunk,
  )
  assert_eq(copied, file.size)
  assert_eq(cursor, expected.length())
}

///|
test "按需读取与分块遍历和混合 GPT 上的完整结果一致，覆盖 ADS、链接、稀疏和跨段" {
  let raw = load_for_vfs("mixed-gpt.img").unwrap()
  let source = @block.Image::from_reader(raw.size(), fn(at, n) {
    Ok(raw.read(at, n)) catch {
      err => Err(@block.reason_of(err))
    }
  })
  let baseline = @vfs.scan(raw)
  let scan = @vfs.scan(source)
  for
    (index, path, chunk) in [
      (0, "/hello.txt", 1),
      (0, "/hello.txt:meta", 3),
      (0, "/compressed.txt", 511),
      (0, "/split.bin", 513),
      (0, "/deep.bin", 1023),
      (0, "/sparse.bin", 127),
      (1, "/link.txt", 5),
      (1, "/sparse.bin", 4097),
      (1, "/unwritten.bin", 4095),
      (1, "/sub/nested.txt", 99),
      (1, "/big.bin", 65535),
    ] {
    let file = scan.volume(index).open_spec(path)
    check_file_ranges(file, baseline.volume(index).read_spec(path), chunk)
  }
  let ntfs = scan.volume(0)
  assert_eq(ntfs.read_at("/hello.txt", 7L, 0x7FFFFFFFFFFFFFFFL), b"moonfs\n")
  assert_eq(
    ntfs.open_file("/hello.txt", stream="meta").read_at(4L, 4L),
    b"meta",
  )
  assert_eq(ntfs.open_spec("/hello.txt:").size, 14L)
  let ext4 = scan.volume(1)
  let named = Ok(ext4.open_file("/hello.txt", stream="meta")) catch {
    err => Err(err)
  }
  assert_true(named is Err(Unsupported(_)))
  let literal = Ok(ext4.open_spec("/hello.txt:meta")) catch { err => Err(err) }
  assert_true(literal is Err(NotFound(_)))
}

///|
test "Windows NTFS 跨越 64 KiB 压缩单元，回读后部不重复读取前面的单元" {
  let raw = load_for_vfs("win-ntfs.img").unwrap()
  let calls : Array[Int64] = []
  let source = @block.Image::from_reader(raw.size(), fn(at, n) {
    calls.push(at)
    Ok(raw.read(at, n)) catch {
      err => Err(@block.reason_of(err))
    }
  })
  let ntfs = @vfs.open(source)
  let bare = @vfs.open(raw)
  for name in ["/big.txt", "/mixed.bin"] {
    let file = ntfs.open_file(name)
    let expected = bare.read(name)
    check_file_ranges(file, expected, 65537)
    assert_eq(file.read_at(65530L, 20L), expected[65530:65550].to_owned())
    let first = calls.length()
    ignore(file.read_at(0L, 1L))
    let next = calls.length()
    assert_true(next > first)
    assert_eq(file.read_at(131077L, 3L), expected[131077:131080].to_owned())
    for i in next..<calls.length() {
      for j in first..<next {
        assert_true(calls[i] != calls[j])
      }
    }
  }
}

///|
test "分块导出可限制区间，回调失败立即停止，空区间和非法参数不写入" {
  let vol = @vfs.open(load_for_vfs("synth-ntfs.img").unwrap())
  let file = vol.open_file("/hello.txt")
  let pieces : Array[Bytes] = []
  let write = fn(data) {
    pieces.push(data)
    Ok(())
  }
  assert_eq(file.copy_to(write, chunk_size=4, offset=7L, limit=6L), 6L)
  assert_eq(pieces.length(), 2)
  assert_eq(pieces[0], b"moon")
  assert_eq(pieces[1], b"fs")
  assert_eq(file.copy_to(write, offset=15L), 0L)
  assert_eq(file.copy_to(write, limit=0L), 0L)
  assert_eq(file.copy_to(write, offset=0x7FFFFFFFFFFFFFFFL), 0L)
  for (at, len, n) in [(-1L, 1L, 1), (1L, -1L, 1), (0L, 0L, 0), (0L, 1L, -1)] {
    let bad = Ok(file.copy_to(write, offset=at, limit=len, chunk_size=n)) catch {
      err => Err(err)
    }
    assert_true(bad is Err(Unsupported(_)))
  }
  assert_eq(pieces.length(), 2)
  let mut seen = 0
  let failed = Ok(
    file.copy_to(
      fn(_) {
        seen += 1
        if seen == 2 {
          Err("output full")
        } else {
          Ok(())
        }
      },
      chunk_size=2,
    ),
  ) catch {
    err => Err(err)
  }
  guard failed is Err(err) else { fail("ignored write failure") }
  assert_true(err is WriteFailed(_))
  assert_eq(@vfs.describe_error(err), "output full")
  assert_eq(seen, 2)
  let negative = Ok(file.read_at(-1L, 1L)) catch { err => Err(err) }
  assert_true(negative is Err(Unsupported(_)))
}

///|
test "源读取器中途失败后不再向下游交付数据，已打开的文件不重新解析路径" {
  let raw = load_for_vfs("synth-ntfs.img").unwrap()
  let mut reading = false
  let mut reads = 0
  let img = @block.Image::from_reader(raw.size(), fn(at, n) {
    if reading {
      reads += 1
      if reads > 1 {
        return Err("read interrupted")
      }
    }
    Ok(raw.read(at, n)) catch {
      err => Err(@block.reason_of(err))
    }
  })
  let file = @vfs.open(img).open_file("/big.bin")
  reading = true
  let mut written = 0
  let result = Ok(
    file.copy_to(
      fn(chunk) {
        written += chunk.length()
        Ok(())
      },
      chunk_size=256,
    ),
  ) catch {
    err => Err(err)
  }
  guard result is Err(err) else { fail("expected an I/O error") }
  assert_true(@vfs.describe_error(err).contains("read interrupted"))
  assert_eq(written, 256)
  assert_eq(reads, 2)
}
