///|
test "卷的起始 LBA 不能溢出后落到另一个有效卷" {
  let img = load_for_vfs("mixed-gpt.img").unwrap()
  let wrap = 1L << 55
  let ntfs = Ok(@ntfs.Volume::open(img, wrap + 40L)) catch { err => Err(err) }
  let ext4 = Ok(@ext4.Superblock::open(img, wrap + 85L)) catch {
    err => Err(err)
  }
  assert_true(ntfs is Err(@ntfs.Io(_)))
  assert_true(ext4 is Err(@ext4.Io(_)))
}

///|
test "可读卷与分区槽号独立，跳过未识别分区后默认卷仍是 0" {
  let source = load_for_vfs("synth-ntfs.img").unwrap().data()
  // MBR：槽 0 未识别，槽 1 空缺，槽 2 放可读 NTFS。
  let mbr = FixedArray::make(512, b'\x00')
  mbr[510] = b'\x55'
  mbr[511] = b'\xaa'
  mbr[446 + 4] = b'\x83'
  mbr[446 + 8] = b'\x01'
  mbr[446 + 12] = b'\x04'
  mbr[478 + 4] = b'\x07'
  mbr[478 + 8] = b'\x05'
  mbr[478 + 12] = b'\x2d'
  let img = @block.Image::from_bytes(
    Bytes::from_array(mbr) + Bytes::make(2048, b'\x00') + source,
  )
  let scan = @vfs.scan(img)
  assert_eq(scan.partitions.length(), 2)
  assert_eq(scan.volumes.length(), 1)
  let vol = scan.volume(0)
  assert_eq(scan.partition_index(vol), Some(2))
  assert_eq(vol.start_lba, 5L)
  assert_eq(@vfs.open(img).stat("/big.bin").reference, "record 7")
  for i in [-1, 1, 2] {
    let result = Ok(scan.volume(i)) catch { err => Err(err) }
    assert_true(result is Err(Unsupported(_)))
  }
}

///|
test "前缀读取保留实际大小，拒绝把目录当作文件" {
  let scan = @vfs.scan(load_for_vfs("mixed-gpt.img").unwrap())
  for vol in scan.volumes {
    let (head, size) = vol.read_prefix("/big.bin", 13L)
    assert_eq(head, vol.read("/big.bin")[:13].to_owned())
    assert_eq(size, vol.stat("/big.bin").size)
    assert_eq(vol.read_prefix("/hello.txt", 0L), (b"", 14L))
    assert_eq(vol.read_prefix("/hello.txt", 50L), (b"hello, moonfs\n", 14L))
    let dir = Ok(vol.read("/")) catch { err => Err(err) }
    assert_true(dir is Err(Unsupported(_)))
    let list = Ok(vol.list("/hello.txt")) catch { err => Err(err) }
    assert_true(list is Err(Unsupported(_)))
    let child = Ok(vol.stat("/hello.txt/child")) catch { err => Err(err) }
    assert_true(child is Err(NotFound(_)))
    let negative = Ok(vol.read_prefix("/big.bin", -1L)) catch {
      err => Err(err)
    }
    assert_true(negative is Err(Unsupported(_)))
  }
  assert_eq(scan.volume(0).read_prefix("/compressed.txt", 4L), (b"AAAA", 1024L))
  assert_eq(scan.volume(1).read_prefix("/link.txt", 6L), (b"target", 14L))
}

///|
test "ext4 特性诊断保留位值，恢复标记可见且不重放日志" {
  let raw = load_for_vfs("ext4.img").unwrap().data()
  // 只测试超级块和卷探测，无需复制 inode 表和文件载荷。
  let header = raw[:2048].to_fixedarray()
  for
    (flag, expected) in [
      (0x10, "META_BG 0x00000010"),
      (0x1000, "DIRDATA 0x00001000"),
      (0x8000, "INLINE_DATA 0x00008000"),
      (0x20000, "CASEFOLD 0x00020000"),
    ] {
    for i in 0..<4 {
      let pos = 1024 + 0x60 + i
      header[pos] = (raw[pos].to_int() | ((flag >> (8 * i)) & 255)).to_byte()
    }
    let img = @block.Image::from_bytes(Bytes::from_array(header))
    let result = Ok(@vfs.open(img)) catch { err => Err(err) }
    guard result is Err(err) else { fail("unsupported feature accepted") }
    assert_true(err is Unsupported(_))
    assert_eq(@vfs.describe_error(err), "unsupported ext4 feature: " + expected)
  }
  // RECOVER + CSUM_SEED + ENCRYPT（不开启不支持的 CASEFOLD）
  header[1120] = b'\xc6'
  header[1121] = b'\x22'
  header[1122] = b'\x01'
  let img = @block.Image::from_bytes(Bytes::from_array(header))
  let vol = @vfs.open(img)
  assert_eq(
    vol.notes(),
    "journal recovery pending (read-only view, not replayed)",
  )
}

///|
test "ext4 单条 extent 损坏仅列表降级，stat 和 read 仍报告错误" {
  let img = load_for_vfs("ext4.img").unwrap()
  let sb = @ext4.Superblock::open(img, 0L)
  let group = @ext4.read_group_desc(img, sb, 0L)
  let at = sb.block_offset(group.inode_table).to_int() + 12 * sb.inode_size
  let bytes = img.data().to_fixedarray()
  bytes[at + 0x28] = b'\x00'
  let vol = @vfs.open(@block.Image::from_bytes(Bytes::from_array(bytes)))
  let stat = Ok(vol.stat("/big.bin")) catch { err => Err(err) }
  let read = Ok(vol.read("/big.bin")) catch { err => Err(err) }
  assert_true(stat is Err(Corrupt(_)))
  assert_true(read is Err(Corrupt(_)))
  for item in vol.list_with_status("/") {
    if item.entry.name == "big.bin" {
      assert_true(item.issue is Some(Corrupt(_)))
    } else {
      assert_true(item.issue is None)
    }
  }
  let root = vol.list("/")
  assert_eq(vfs_entry_named(root, "hello.txt").unwrap().size, 14L)
  assert_eq(vfs_entry_named(root, "big.bin").unwrap().allocated, 0L)
  // 加密标志可经 stat 与 list 读取，文件内容拒绝读取。
  bytes[at + 0x28] = img.data()[at + 0x28]
  bytes[at + 0x21] = b'\x08'
  let encrypted = @vfs.open(@block.Image::from_bytes(Bytes::from_array(bytes)))
  assert_true(encrypted.stat("/big.bin").encrypted)
  assert_true(
    vfs_entry_named(encrypted.list("/"), "big.bin").unwrap().encrypted,
  )
  let data = Ok(encrypted.read("/big.bin")) catch { err => Err(err) }
  assert_true(data is Err(Unsupported(_)))
}

///|
test "ext4 卷尾不可回绕，过大的 inode 表指针不触发第二次磁盘读取" {
  let raw = load_for_vfs("ext4.img").unwrap().data()
  let sb = raw[1024:2048].to_owned()
  let bad = Ok(@ext4.parse_superblock(sb, 0x7FFFFFFFFFFFFFFFL - 4096L)) catch {
    err => Err(err)
  }
  assert_true(bad is Err(Corrupt(_)))
  let header = sb.to_fixedarray()
  header[0x150 + 2] = b'\x08' // 2^51 个块，每块 4096 字节。
  let huge = Ok(@ext4.parse_superblock(Bytes::from_array(header), 0L)) catch {
    err => Err(err)
  }
  assert_true(huge is Err(Corrupt(_)))
  let mut reads = 0
  let img = @block.Image::from_reader(0x7FFFFFFFFFFFFFFFL, fn(at, n) {
    reads += 1
    if at != 4096L || n != 64 {
      return Err("unexpected inode read")
    }
    let desc = raw[4096:4160].to_fixedarray()
    desc[0x28] = b'\xff'
    desc[0x29] = b'\xff'
    Ok(Bytes::from_array(desc))
  })
  let invalid = Ok(@ext4.read_inode(img, @ext4.parse_superblock(sb, 0L), 12L)) catch {
    err => Err(err)
  }
  assert_true(invalid is Err(Io(_)))
  assert_eq(reads, 1)
}
