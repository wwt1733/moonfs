///|
/// 一个目录项。字段是两种文件系统的并集，读不出来的那侧保持默认值。
pub(all) struct Entry {
  name : String
  size : Int64
  /// 数据占用字节数。ext4 按 extent 覆盖的块算，含未初始化段。
  allocated : Int64
  directory : Bool
  symlink : Bool
  compressed : Bool
  sparse : Bool
  encrypted : Bool
  /// NTFS 重解析点的类型（`symlink` / `mount` …），ext4 上恒为空。
  reparse : String
  /// 链接目标原文。不是链接就是空串——不跟随，只把目标交回调用方。
  link_target : String
  /// 底层标识：`record 5` 或 `inode 2`。排查问题时用得上。
  reference : String
  /// POSIX 权限位（含 `S_IFMT`）。ext4 直接取 `i_mode`；NTFS 没有这个概念，
  /// 留 0——用 0 而不是编一个 0644 出来，调用方才判断得出"这一侧没有"。
  mode : Int32
}

///|
/// 目录项右侧的标记，顺序固定，保证跨后端逐字节一致。
pub fn Entry::marks(self : Entry) -> String {
  let mut out = ""
  if self.directory {
    out = out + " dir"
  }
  if self.compressed {
    out = out + " compressed (" + self.allocated.to_string() + " B allocated)"
  }
  if self.sparse {
    out = out + " sparse"
  }
  if self.encrypted {
    out = out + " encrypted"
  }
  if self.reparse != "" {
    out = out + " reparse:" + self.reparse
  }
  // ext4 的符号链接没有 reparse tag，单独标一下；NTFS 侧已经由
  // `reparse:symlink` 覆盖，不重复打印。
  if self.symlink && self.reparse == "" {
    out = out + " link"
  }
  out
}

///|
/// 命名数据流。只有 NTFS 有这个概念。
pub(all) struct Stream {
  name : String
  size : Int64
  allocated : Int64
  compressed : Bool
  sparse : Bool
  encrypted : Bool
}

///|
/// 单个目录项的读取结果。issue 非空时 entry 仅用于辨认名称、底层编号与
/// 目录提示，大小和标记可能是索引值或占位值。需要精确元数据时使用 stat。
pub struct ListedEntry {
  entry : Entry
  issue : VfsError?
}
