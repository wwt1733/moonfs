///|
/// 打开时只解析一次 extent 树。快符号链接的目标直接保存在 inode 中。
pub struct InodeReader {
  size : Int64
  priv img : @block.Image
  priv sb : Superblock
  priv runs : Array[ExtentRun]
  priv inline_data : Bytes?
}

///|
/// 准备按逻辑字节偏移读取。特殊文件、加密文件等在打开时报告错误。
pub fn open_inode(
  img : @block.Image,
  sb : Superblock,
  inode : Inode,
) -> InodeReader raise Ext4Error {
  check_readable_inode(inode)
  let size = inode.size
  if size < 0L {
    raise Corrupt(reason="negative inode size")
  }
  if size == 0L {
    return { img, sb, size, runs: [], inline_data: None, }
  }
  if inode.is_symlink() && !inode.uses_extents() {
    if size > 60L {
      raise UnsupportedFeature(feature="slow symlink target")
    }
    if size > inode.block.length().to_int64() {
      raise Corrupt(reason="symlink target is outside i_block")
    }
    return { img, sb, size, runs: [], inline_data: Some(inode.block), }
  }
  { img, sb, size, runs: extent_runs(img, sb, inode), inline_data: None, }
}

///|
/// 从 offset 起读取至多 limit 个字节。洞及未初始化段保留零，不读取旧数据。
pub fn InodeReader::read_at(
  self : InodeReader,
  offset : Int64,
  limit : Int64,
) -> Bytes raise Ext4Error {
  if offset < 0L || limit < 0L {
    raise Corrupt(reason="negative read offset or limit")
  }
  if offset >= self.size || limit == 0L {
    return b""
  }
  let length = Int64::min(limit, self.size - offset)
  if length > 0x7FFFFFFFL {
    raise UnsupportedFeature(feature="file too large for an in-memory read")
  }
  let end = offset + length
  if self.inline_data is Some(bytes) {
    return bytes[offset.to_int():end.to_int()].to_owned()
  }
  let out = FixedArray::make(length.to_int(), b'\x00')
  let block = self.sb.block_size.to_int64()
  // extent_runs 保证区间有序且互不相交，跳过完全位于请求之前的段。
  let mut left = 0
  let mut right = self.runs.length()
  while left < right {
    let mid = left + (right - left) / 2
    let run = self.runs[mid]
    if run.logical + run.length <= offset / block {
      left = mid + 1
    } else {
      right = mid
    }
  }
  for index in left..<self.runs.length() {
    let run = self.runs[index]
    let start = run.logical * block
    if start >= end {
      break
    }
    if run.uninitialized {
      continue
    }
    let from = Int64::max(start, offset)
    let to = Int64::min(start + run.length * block, end)
    let count = (to - from).to_int()
    let at = self.sb.read_offset(run.physical, from - start, count)
    let data = self.img.read(at, count) catch {
      err =>
        raise Io(
          reason="cannot read data block " +
            run.physical.to_string() +
            ": " +
            @block.reason_of(err),
        )
    }
    out.blit_from_bytes((from - offset).to_int(), data, 0, count)
  }
  Bytes::from_array(out)
}

///|
/// 读出一个 inode 的完整内容。
pub fn read_inode_data(
  img : @block.Image,
  sb : Superblock,
  inode : Inode,
) -> Bytes raise Ext4Error {
  read_inode_prefix(img, sb, inode, inode.size)
}

///|
/// 只为预览范围分配缓冲区。inode.size 仍保留完整的逻辑长度。
pub fn read_inode_prefix(
  img : @block.Image,
  sb : Superblock,
  inode : Inode,
  limit : Int64,
) -> Bytes raise Ext4Error {
  open_inode(img, sb, inode).read_at(0L, limit)
}
