///|
/// 统一卷接口的跨格式断言。
///
/// 这里刻意不重复 `ext4_test.mbt` / `e2e_test.mbt` 里已经钉过的字节级
/// 断言——那些是结构层的事。这一层要证明的是另一件事：**同一组调用在
/// 两种文件系统上给出同样的语义**，差异只出现在该出现的地方（命名流、
/// 重解析点）。
fn load_for_vfs(name : String) -> @block.Image? {
  let candidates = [
    "testdata/" + name,
    "../testdata/" + name,
    "../../testdata/" + name,
  ]
  for path in candidates {
    let bytes = @fs.read_file_to_bytes(path) catch { _ => continue }
    let img = @block.Image::from_bytes(bytes) catch { _ => continue }
    return Some(img)
  }
  None
}

///|
fn first_volume(img : @block.Image) -> @vfs.Volume? {
  let found = @vfs.detect(img)
  if found.is_empty() {
    return None
  }
  Some(found[0])
}

///|
fn vfs_entry_named(entries : Array[@vfs.Entry], name : String) -> @vfs.Entry? {
  for entry in entries {
    if entry.name == name {
      return Some(entry)
    }
  }
  None
}

///|
test "vfs：裸 ext4 卷的几何与原样打印" {
  let img = match load_for_vfs("ext4.img") {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let found = @vfs.detect(img)
  assert_eq(found.length(), 1)
  let vol = found[0]
  assert_eq(vol.kind(), "ext4")
  assert_eq(vol.start_lba, 0L)
  // 16 MiB：blocks_count × block_size，与 dumpe2fs 的 Block count 一致
  assert_eq(vol.size_bytes(), 16777216L)
  assert_eq(
    vol.describe(),
    "ext4  block=4096 B  blocks=4096  inodes=4096  inode_size=256 B  groups=1  label=(unnamed)",
  )
}

///|
test "vfs：分区内的 NTFS 卷能定位到，起点不是 0" {
  let img = match load_for_vfs("win-ntfs.img") {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let found = @vfs.detect(img)
  assert_eq(found.length(), 1)
  let vol = found[0]
  assert_eq(vol.kind(), "ntfs")
  // MBR 里唯一那个分区从 LBA 128 起；序列号是 Windows 自己写的
  assert_eq(vol.start_lba, 128L)
  assert_true(vol.describe().length() > 0)
}

///|
test "vfs：一块 GPT 上两个分区，两种文件系统各读各的" {
  let img = match load_for_vfs("mixed-gpt.img") {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let found = @vfs.detect(img)
  // 多卷循环在这块 fixture 之前从未被执行过：其余镜像最多一个卷
  assert_eq(found.length(), 2)
  assert_eq(found[0].kind(), "ntfs")
  assert_eq(found[1].kind(), "ext4")
  // 起点来自 GPT 分区项，不是 0——卷基址必须是 start_lba × 扇区大小
  assert_eq(found[0].start_lba, 40L)
  assert_eq(found[1].start_lba, 85L)
  let scan = @vfs.scan(img)
  assert_eq(scan.volume(0).stat("/big.bin").size, 1000L)
  assert_eq(scan.volume(0).stat("/big.bin").reference, "record 7")
  assert_eq(scan.volume(1).stat("/big.bin").size, 300000L)
  assert_eq(scan.volume(1).stat("/big.bin").reference, "inode 13")
  assert_eq(scan.partition_index(scan.volume(1)), Some(1))
  assert_true(scan.issues.is_empty())
  // ext4 搬进分区后几何不变，说明块号换算没把基址算进去两次
  assert_eq(found[1].size_bytes(), 16777216L)
  assert_eq(
    found[1].describe(),
    "ext4  block=4096 B  blocks=4096  inodes=4096  inode_size=256 B  groups=1  label=(unnamed)",
  )

  // 同一份内容在"独立镜像"与"分区内"必须逐字节相同
  let standalone = match load_for_vfs("ext4.img") {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let plain = first_volume(standalone)
  let in_partition = Some(found[1])
  match (plain, in_partition) {
    (Some(a), Some(b)) => {
      let x = a.read("/big.bin") catch {
        _ => {
          assert_true(false)
          return
        }
      }
      let y = b.read("/big.bin") catch {
        _ => {
          assert_true(false)
          return
        }
      }
      assert_eq(x.length(), y.length())
      assert_true(x == y)
      // 占用也一致：洞、未初始化段在两种取法下都得算成同一批块
      let sa = a.stat("/unwritten.bin") catch {
        _ => {
          assert_true(false)
          return
        }
      }
      let sb = b.stat("/unwritten.bin") catch {
        _ => {
          assert_true(false)
          return
        }
      }
      assert_eq(sa.allocated, 40960L)
      assert_eq(sb.allocated, sa.allocated)
    }
    _ => assert_true(false)
  }

  // NTFS 那一侧同样要能读，且读的是它自己的内容
  let ntfs_hello = found[0].read("/hello.txt") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  let ext4_hello = found[1].read("/hello.txt") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_eq(@utf8.decode_lossy(ntfs_hello), @utf8.decode_lossy(ext4_hello))

  // 命名流只在 NTFS 侧存在；ext4 侧必须是空表而不是默认流
  assert_eq(found[1].streams("/hello.txt").length(), 0)

  // 权限位只在 ext4 侧提供。0o100644 是普通文件 0644，0o40755 是目录 0755；
  // NTFS 侧必须是 0（"这一侧没有这个概念"），不能编一个 0644 出来冒充。
  let ext4_hello = found[1].stat("/hello.txt") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_eq(ext4_hello.mode, 33188) // 0o100644
  let ext4_dir = found[1].stat("/sub") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_eq(ext4_dir.mode, 16877) // 0o40755
  let ntfs_big = found[0].stat("/big.bin") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_eq(ntfs_big.mode, 0)
}

///|
test "vfs：只有分区表、没有可识别卷时返回空而不是乱猜" {
  let img = match load_for_vfs("mbr-ntfs.img") {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let found = @vfs.detect(img)
  assert_eq(found.length(), 0)
  // 合成镜像保留了 NTFS 卷头，但没有可读的 MFT。
  let result = Ok(@vfs.open(img)) catch { err => Err(err) }
  assert_true(result is Err(Corrupt(_)))
}

///|
test "vfs：同一组调用在两种文件系统上读到同一份内容" {
  let ext4_img = match load_for_vfs("ext4.img") {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let ext4_vol = match first_volume(ext4_img) {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let hello = ext4_vol.read("/hello.txt") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_eq(@utf8.decode_lossy(hello), "hello, moonfs\n")

  let ntfs_img = match load_for_vfs("synth-ntfs.img") {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let ntfs_vol = match first_volume(ntfs_img) {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let compressed = ntfs_vol.read("/compressed.txt") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  // LZNT1 压缩在卷层之下，调用方看到的必须是解压后的 1024 个 'A'
  assert_eq(compressed.length(), 1024)
  let mut bad = -1
  for i in 0..<1024 {
    if compressed.at(i) != b'A' {
      bad = i
      break
    }
  }
  if bad >= 0 {
    println("compressed.txt differs at " + bad.to_string())
    assert_true(false)
  }
}

///|
test "vfs：ext4 的分配大小按 extent 覆盖的块算" {
  let img = match load_for_vfs("ext4.img") {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let vol = match first_volume(img) {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  // big.bin 300000 字节，逻辑块 30..40 被 punch：63 个块被占
  let big = vol.stat("/big.bin") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_eq(big.size, 300000L)
  assert_eq(big.allocated, 258048L)
  assert_true(big.sparse)
  // unwritten.bin 内容读出来全是零，但那 10 个块确实在磁盘上被占着。
  // 两件事都要对：内容为零，占用不为零。
  let uninit = vol.stat("/unwritten.bin") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_eq(uninit.size, 40000L)
  assert_eq(uninit.allocated, 40960L)
  assert_true(!uninit.sparse)
  // 全空洞文件一个块都没占
  let sparse = vol.stat("/sparse.bin") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_eq(sparse.allocated, 0L)
  assert_true(sparse.sparse)
  let root = vol.list("/")
  assert_true(vfs_entry_named(root, "sparse.bin").unwrap().sparse)
  assert_true(vfs_entry_named(root, "big.bin").unwrap().sparse)
  assert_true(!vfs_entry_named(root, "unwritten.bin").unwrap().sparse)
}

///|
test "vfs：命名流只在 NTFS 上存在，ext4 返回空表而不报错" {
  let ext4_img = match load_for_vfs("ext4.img") {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let ext4_vol = match first_volume(ext4_img) {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let none = ext4_vol.streams("/hello.txt") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_eq(none.length(), 0)
  let missing = Ok(ext4_vol.streams("/missing")) catch { err => Err(err) }
  assert_true(missing is Err(NotFound(_)))
  assert_true(!ext4_vol.supports_streams())

  let ntfs_img = match load_for_vfs("synth-ntfs.img") {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let ntfs_vol = match first_volume(ntfs_img) {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let streams = ntfs_vol.streams("/hello.txt") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_eq(streams.length(), 1)
  assert_eq(streams[0].name, "meta")
  assert_eq(streams[0].size, 9L)
  assert_true(ntfs_vol.supports_streams())
  assert_eq(ntfs_vol.read_spec("/hello.txt:meta"), b"ads:meta\n")
  let unknown = Ok(ntfs_vol.read_spec("/hello.txt:missing")) catch {
    err => Err(err)
  }
  assert_true(unknown is Err(NotFound(_)))
  // 默认流不受命名流影响，仍然是 14 字节
  let body = ntfs_vol.read("/hello.txt") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_eq(body.length(), 14)
}

///|
test "vfs：ext4 符号链接只交出目标，不跟随" {
  let img = match load_for_vfs("ext4.img") {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let vol = match first_volume(img) {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let entry = vol.stat("/link.txt") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_true(entry.symlink)
  assert_eq(entry.link_target, "target-of-link")
  // 读链接拿到的是目标字符串本身，不是目标文件的内容
  let body = vol.read("/link.txt") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  assert_eq(@utf8.decode_lossy(body), "target-of-link")
  // `ls` 的标记里要能看出这是链接
  let root = vol.list("/") catch {
    _ => {
      assert_true(false)
      return
    }
  }
  let link = match vfs_entry_named(root, "link.txt") {
    Some(e) => e
    None => {
      assert_true(false)
      return
    }
  }
  assert_eq(link.marks(), " link")
}

///|
test "vfs：路径不存在时给出明确的错误文字" {
  let img = match load_for_vfs("ext4.img") {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let vol = match first_volume(img) {
    Some(v) => v
    None => {
      assert_true(false)
      return
    }
  }
  let mut text = ""
  let _ = vol.read("/no-such-file") catch {
    err => {
      text = @vfs.describe_error(err)
      b""
    }
  }
  assert_eq(text, "no such file or directory: /no-such-file")
  // 中间路径不存在也一样，不能悄悄返回根目录
  let mut deep = ""
  let _ = vol.read("/sub/not-there/deeper") catch {
    err => {
      deep = @vfs.describe_error(err)
      b""
    }
  }
  assert_eq(deep, "no such file or directory: /sub/not-there/deeper")
}
