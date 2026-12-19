///|
/// 可读卷按发现顺序连续编号。分区表保留原始槽号，不能把它当作卷号。
/// 单个分区有错仍可访问其他卷，调用者可检查 issues 取得诊断。
pub struct Scan {
  volumes : Array[Volume]
  partitions : Array[@partition.Partition]
  issues : Array[VfsError]
}

///|
pub fn Scan::volume(self : Scan, index : Int32) -> Volume raise VfsError {
  if self.volumes.is_empty() {
    if self.issues.get(0) is Some(err) {
      raise err
    }
    raise Unsupported(reason="no NTFS or ext4 volume found in this image")
  }
  match self.volumes.get(index) {
    Some(vol) => vol
    None =>
      raise Unsupported(
        reason="no volume #" +
          index.to_string() +
          " (image has " +
          self.volumes.length().to_string() +
          " readable)",
      )
  }
}

///|
/// 裸卷没有分区号。其余卷通过起始 LBA 对应到表项。
pub fn Scan::partition_index(self : Scan, vol : Volume) -> Int32? {
  for part in self.partitions {
    if part.start_lba == vol.start_lba {
      return Some(part.index)
    }
  }
  None
}

///|
fn ext4_error(err : @ext4.Ext4Error) -> VfsError {
  match err {
    UnsupportedFeature(_) => Unsupported(reason=@ext4.describe_error(err))
    _ => Corrupt(reason=@ext4.describe_error(err))
  }
}

///|
/// 无匹配签名返回 None。格式已识别时保留几何、MFT 或特性错误。
fn open_at(img : @block.Image, start_lba : Int64) -> Volume? raise VfsError {
  let ntfs = Some(@ntfs.Volume::open(img, start_lba)) catch {
    NotNtfs => None
    err => raise Corrupt(reason=@ntfs.describe_error(err))
  }
  if ntfs is Some(vol) {
    let mft = @ntfs.Mft::open(img, vol) catch {
      err => raise Corrupt(reason=@ntfs.describe_error(err))
    }
    return Some({ img, start_lba, fs: Fs::Ntfs(vol, mft), })
  }
  // 短镜像可能只有一个 MBR，容不下 ext4 超级块。
  if img.size() - start_lba * img.sector_size().to_int64() < 2048L {
    return None
  }
  let sb = @ext4.Superblock::open(img, start_lba) catch {
    NotExt4 => return None
    err => raise ext4_error(err)
  }
  Some({ img, start_lba, fs: Fs::Ext4(sb), })
}

///|
/// 裸卷优先。只有偏移 0 没有可读卷时才尝试分区表。
pub fn scan(img : @block.Image) -> Scan {
  let volumes : Array[Volume] = []
  let issues : Array[VfsError] = []
  let raw = open_at(img, 0L) catch {
    err => {
      issues.push(err)
      None
    }
  }
  if raw is Some(vol) {
    return { volumes: [vol], partitions: [], issues, }
  }
  let partitions = @partition.read(img) catch {
    BadSignature(_) => []
    Corrupt(reason~) | Io(reason~) => {
      issues.push(Corrupt(reason~))
      []
    }
  }
  for part in partitions {
    let found = open_at(img, part.start_lba) catch {
      err => {
        let prefix = "partition " + part.index.to_string() + ": "
        issues.push(
          match err {
            Unsupported(reason~) => Unsupported(reason=prefix + reason)
            _ => Corrupt(reason=prefix + describe_error(err))
          },
        )
        None
      }
    }
    if found is Some(vol) {
      volumes.push(vol)
    }
  }
  { volumes, partitions, issues, }
}

///|
/// 只关心可读卷时沿用原接口。需要分区信息和错误原因时使用 scan。
pub fn detect(img : @block.Image) -> Array[Volume] {
  scan(img).volumes
}

///|
pub fn open(img : @block.Image) -> Volume raise VfsError {
  scan(img).volume(0)
}
