///|
priv enum Content {
  NtfsFile(@ntfs.StreamReader, String)
  Ext4File(@ext4.InodeReader)
}

///|
/// 只读文件。打开一次即可复用路径、MFT 记录或 inode 的映射信息。
/// 文件和卷共用同一镜像，使用期间须保持底层读取器有效。
pub struct File {
  size : Int64
  priv content : Content
}

///|
/// 按路径打开默认内容。stream 仅在 NTFS 上可用。
pub fn Volume::open_file(
  self : Volume,
  path : String,
  stream~ : String = "",
) -> File raise VfsError {
  match self.fs {
    Ntfs(vol, mft) => open_ntfs(self.img, vol, mft, path, stream)
    Ext4(sb) => {
      if stream != "" {
        raise Unsupported(reason="ext4 has no named data streams")
      }
      open_ext4(self.img, sb, path)
    }
  }
}

///|
/// 只有 NTFS 将第一个冒号解释为命名流分隔符，ext4 允许文件名含冒号。
pub fn Volume::open_spec(self : Volume, spec : String) -> File raise VfsError {
  if self.supports_streams() && spec.split_once(":") is Some((file, stream)) {
    return self.open_file(file.to_owned(), stream=stream.to_owned())
  }
  self.open_file(spec)
}

///|
/// 读取逻辑区间，offset 到达或超过 EOF 时返回空字节，负参数报错。
pub fn File::read_at(
  self : File,
  offset : Int64,
  limit : Int64,
) -> Bytes raise VfsError {
  check_range(offset, limit)
  match self.content {
    NtfsFile(reader, path) =>
      reader.read_at(offset, limit) catch {
        err => raise ntfs_read_error(err, path)
      }
    Ext4File(reader) =>
      reader.read_at(offset, limit) catch {
        err => raise ext4_error(err)
      }
  }
}

///|
fn check_range(offset : Int64, limit : Int64) -> Unit raise VfsError {
  if offset < 0L {
    raise Unsupported(reason="negative read offset")
  }
  if limit < 0L {
    raise Unsupported(reason="negative read limit")
  }
}

///|
/// 依次交付不超过 chunk_size 字节的块，返回实际字节数。回调失败立即停止，
/// 已成功交付的块由调用方负责处理。空范围不调用回调。
pub fn File::copy_to(
  self : File,
  write : (Bytes) -> Result[Unit, String],
  chunk_size~ : Int32 = 65536,
  offset~ : Int64 = 0L,
  limit~ : Int64 = 0x7FFFFFFFFFFFFFFFL,
) -> Int64 raise VfsError {
  check_range(offset, limit)
  if chunk_size <= 0 {
    raise Unsupported(reason="chunk size must be positive")
  }
  let count = Int64::min(limit, self.size - offset)
  let mut copied = 0L
  while copied < count {
    let len = Int64::min(count - copied, chunk_size.to_int64())
    let data = self.read_at(offset + copied, len)
    if data.length().to_int64() != len {
      raise Corrupt(reason="incomplete file read")
    }
    if write(data) is Err(reason) {
      raise WriteFailed(reason~)
    }
    copied = copied + len
  }
  copied
}

///|
/// 对单次区间请求，省去显式打开。
pub fn Volume::read_at(
  self : Volume,
  path : String,
  offset : Int64,
  limit : Int64,
) -> Bytes raise VfsError {
  check_range(offset, limit)
  self.open_file(path).read_at(offset, limit)
}

///|
pub fn Volume::read(self : Volume, path : String) -> Bytes raise VfsError {
  self.read_at(path, 0L, 0x7FFFFFFFFFFFFFFFL)
}

///|
/// 返回至多 limit 字节和文件逻辑大小。预览无需先构造整个稀疏文件。
pub fn Volume::read_prefix(
  self : Volume,
  path : String,
  limit : Int64,
) -> (Bytes, Int64) raise VfsError {
  check_range(0L, limit)
  let file = self.open_file(path)
  (file.read_at(0L, limit), file.size)
}

///|
pub fn Volume::read_spec(self : Volume, spec : String) -> Bytes raise VfsError {
  let file = self.open_spec(spec)
  file.read_at(0L, file.size)
}

///|
/// 读 NTFS 命名数据流。
pub fn Volume::read_stream(
  self : Volume,
  path : String,
  stream : String,
) -> Bytes raise VfsError {
  if !self.supports_streams() {
    raise Unsupported(reason="ext4 has no named data streams")
  }
  let file = self.open_file(path, stream~)
  file.read_at(0L, file.size)
}
