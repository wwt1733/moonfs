// 固定 PCG 种子，四个目标以相同顺序覆盖边界值和随机样本。

///|
test "随机扇区区间与原字节切片等价，超界与溢出一律拒绝" {
  let rng = @random.Rand::pcg(1733UL, 512UL)
  let raw = load_for_vfs("synth-ntfs.img").unwrap().data()
  for unit in [512, 1024, 2048, 4096] {
    let img = @block.Image::from_bytes(raw, sector_size=unit)
    let n = raw.length() / unit
    for _ in 0..<96 {
      let start = rng.int(limit=n + 4) - 1
      let count = rng.int(limit=n + 4) - 1
      let result = Ok(img.read_sectors(start.to_int64(), count.to_int64())) catch {
        err => Err(err)
      }
      if start >= 0 && count >= 0 && start + count <= n {
        guard result is Ok(bytes) else { fail("valid range rejected") }
        assert_eq(bytes, raw[start * unit:(start + count) * unit].to_owned())
      } else {
        assert_true(result is Err(OutOfBounds(..)))
      }
      let wrap = (1L << 55) + rng.int64(limit=n.to_int64())
      let bad = Ok(img.read_sector(wrap)) catch { err => Err(err) }
      assert_true(bad is Err(OutOfBounds(..)))
    }
  }
}

///|
test "随机长度的前缀等于完整读取切片，逻辑大小不随预览长度变化" {
  let scan = @vfs.scan(load_for_vfs("mixed-gpt.img").unwrap())
  let rng = @random.Rand::pcg(1733UL, 8192UL)
  for
    (volume, path) in [
      (0, "/hello.txt"),
      (0, "/compressed.txt"),
      (0, "/sparse.bin"),
      (0, "/split.bin"),
      (0, "/deep.bin"),
      (0, "/big.bin"),
      (1, "/link.txt"),
      (1, "/sub/nested.txt"),
      (1, "/big.bin"),
      (1, "/unwritten.bin"),
    ] {
    let vol = scan.volume(volume)
    let full = vol.read(path)
    let size = full.length()
    assert_eq(vol.stat(path).size, size.to_int64())
    let limits = [
      0,
      1,
      511,
      512,
      513,
      4095,
      4096,
      4097,
      size - 1,
      size,
      size + 1,
    ]
    for _ in 0..<12 {
      limits.push(rng.int(limit=size + 2))
    }
    for limit in limits {
      let (prefix, total) = vol.read_prefix(path, limit.to_int64())
      assert_eq(total, size.to_int64())
      assert_eq(prefix, full[:limit.min(size)].to_owned())
    }
  }
}

///|
test "同一卷单独打开或放进 GPT，随机切换目录项时元数据和内容一致" {
  let scan = @vfs.scan(load_for_vfs("mixed-gpt.img").unwrap())
  let rng = @random.Rand::pcg(1733UL, 85UL)
  let volumes = [
    @vfs.open(load_for_vfs("synth-ntfs.img").unwrap()),
    @vfs.open(load_for_vfs("ext4.img").unwrap()),
  ]
  for i, bare in volumes {
    let mixed = scan.volume(i)
    let names = bare.list("/")
    let items = mixed.list_with_status("/")
    assert_eq(items.length(), names.length())
    for j in rng.permutation(length=names.length()) {
      let item = items[j]
      let entry = item.entry
      let path = "/" + entry.name
      assert_true(item.issue is None)
      assert_eq(entry.name, names[j].name)
      let stat = bare.stat(path)
      assert_eq(entry.reference, stat.reference)
      assert_eq(entry.size, stat.size)
      assert_eq(entry.allocated, stat.allocated)
      assert_eq(entry.mode, stat.mode)
      assert_eq(entry.marks(), stat.marks())
      assert_eq(entry.link_target, stat.link_target)
      if !entry.directory {
        let limit = rng.int64(limit=8193L)
        assert_eq(mixed.read_prefix(path, limit), bare.read_prefix(path, limit))
      }
    }
  }
}

///|
test "NTFS 索引仍可列出损坏记录并区分真正的零占用" {
  let raw = load_for_vfs("synth-ntfs.img").unwrap().data().to_fixedarray()
  raw[512 + 7 * 1024] = b'\x00'
  let vol = @vfs.open(@block.Image::from_bytes(Bytes::from_array(raw)))
  let items = vol.list_with_status("/")
  let bad = items.filter(fn(item) { item.issue is Some(_) })
  assert_eq(bad.length(), 1)
  assert_eq(bad[0].entry.name, "big.bin")
  assert_eq(bad[0].entry.size, 1000L)
  assert_true(bad[0].issue is Some(Corrupt(_)))
  assert_eq(vfs_entry_named(vol.list("/"), "sparse.bin").unwrap().allocated, 0L)
  assert_eq(vol.read("/hello.txt"), b"hello, moonfs\n")
}

///|
test "损坏的重解析点不能降格成普通文件，目录仍保留兄弟项" {
  let raw = load_for_vfs("synth-mft-split.img").unwrap().data()
  // 样本只有一个驻留重解析点。保留合法记录，缩短驻留值使其不足 8 字节。
  let tag = 10504
  assert_eq(raw[tag:tag + 4].to_owned(), b"\x0c\x00\x00\xa0")
  let damaged = raw.to_fixedarray()
  damaged[tag - 8] = b'\x04'
  let vol = @vfs.open(@block.Image::from_bytes(Bytes::from_array(damaged)))
  let stat = Ok(vol.stat("/link.txt")) catch { err => Err(err) }
  assert_true(stat is Err(Corrupt(_)))
  let items = vol.list_with_status("/")
  let bad = items.filter(fn(item) { item.issue is Some(_) })
  assert_eq(bad.length(), 1)
  assert_eq(bad[0].entry.name, "link.txt")
  assert_true(vol.stat("/secret.bin").encrypted)
}
