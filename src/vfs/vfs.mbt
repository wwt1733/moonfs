// 统一卷接口。
//
// 卷探测、路径解析和各格式的操作分发集中在本包。CLI、示例、浏览器入口
// 通过 `Volume` 与 `Entry` 共享这些行为。
//
// 命名冲突说明：`@ntfs.Volume` 是 NTFS 的卷头结构，这里的 `Volume` 是
// "一块能列目录、能读文件的卷"，两者不是一回事。

///|
/// 卷层错误。
///
/// 不复用 `@ntfs.NtfsError` / `@ext4.Ext4Error`：跨包不能构造别人的
/// suberror 变体，而且调用方只关心"读不了"还是"没有这个文件"。
/// 原始错误的文字原样放进 `reason`，不在这里改写——CLI 的输出、CI 的
/// 断言都依赖那些措辞（比如重解析点那句必须提到目标路径）。
pub suberror VfsError {
  NotFound(path~ : String)
  Unsupported(reason~ : String)
  Corrupt(reason~ : String)
  WriteFailed(reason~ : String)
}

///|
pub fn describe_error(err : VfsError) -> String {
  match err {
    NotFound(path~) => "no such file or directory: " + path
    Unsupported(reason~) => reason
    Corrupt(reason~) | WriteFailed(reason~) => reason
  }
}

///|
/// 已识别的卷。
///
/// NTFS 的 `Mft` 在打开卷时就建好：它要在镜像里解一次 `$MFT` 的 runlist，
/// 列目录时复用。MFT 无法打开时，scan 会保留诊断。
pub(all) enum Fs {
  Ntfs(@ntfs.Volume, @ntfs.Mft)
  Ext4(@ext4.Superblock)
}

///|
pub(all) struct Volume {
  img : @block.Image
  /// 卷在镜像里的起始 LBA。裸卷是 0。
  start_lba : Int64
  fs : Fs
}

///|
pub fn Volume::kind(self : Volume) -> String {
  match self.fs {
    Ntfs(_, _) => "ntfs"
    Ext4(_) => "ext4"
  }
}

///|
/// 卷的字节数。NTFS 按总扇区算，ext4 按块数算。
pub fn Volume::size_bytes(self : Volume) -> Int64 {
  match self.fs {
    Ntfs(vol, _) => vol.total_sectors * vol.bytes_per_sector.to_int64()
    Ext4(sb) => sb.blocks_count * sb.block_size.to_int64()
  }
}

///|
/// `info` 里那一行几何信息。
pub fn Volume::describe(self : Volume) -> String {
  match self.fs {
    Ntfs(vol, mft) => describe_ntfs(self.img, vol, mft)
    Ext4(sb) => describe_ext4(sb)
  }
}

///|
/// 卷末尾的一行补充：`needs_recovery` 这种"能读但要知道"的标志。
pub fn Volume::notes(self : Volume) -> String {
  match self.fs {
    Ntfs(_, _) => ""
    Ext4(sb) =>
      if sb.needs_recovery {
        "journal recovery pending (read-only view, not replayed)"
      } else {
        ""
      }
  }
}

// ---------------------------------------------------------------------------
// 目录与内容
// ---------------------------------------------------------------------------

///|
pub fn Volume::list(
  self : Volume,
  path : String,
) -> Array[Entry] raise VfsError {
  self.list_with_status(path).map(fn(item) { item.entry })
}

///|
/// 和 list 保持相同的顺序与容错策略，同时保留逐条诊断。
pub fn Volume::list_with_status(
  self : Volume,
  path : String,
) -> Array[ListedEntry] raise VfsError {
  match self.fs {
    Ntfs(vol, mft) => list_ntfs(self.img, vol, mft, path)
    Ext4(sb) => list_ext4(self.img, sb, path)
  }
}

///|
pub fn Volume::stat(self : Volume, path : String) -> Entry raise VfsError {
  match self.fs {
    Ntfs(vol, mft) => stat_ntfs(self.img, vol, mft, path)
    Ext4(sb) => stat_ext4(self.img, sb, path)
  }
}

///|
pub fn Volume::supports_streams(self : Volume) -> Bool {
  self.fs is Ntfs(_, _)
}

///|
pub fn Volume::streams(
  self : Volume,
  path : String,
) -> Array[Stream] raise VfsError {
  match self.fs {
    Ntfs(vol, mft) => streams_ntfs(self.img, vol, mft, path)
    Ext4(sb) => {
      let _ = resolve_ext4(self.img, sb, path)
      []
    }
  }
}
