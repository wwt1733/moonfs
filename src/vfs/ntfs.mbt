///|
fn ntfs_read_error(err : @ntfs.NtfsError, path : String) -> VfsError {
  match err {
    Encrypted(_) => Unsupported(reason="encrypted: " + path)
    Reparse(..) => Unsupported(reason=@ntfs.describe_error(err))
    WrongType(_) => Unsupported(reason=path + " is a directory")
    NotFound(_) => NotFound(path~)
    _ => Corrupt(reason=@ntfs.describe_error(err))
  }
}

///|
fn list_ntfs(
  img : @block.Image,
  vol : @ntfs.Volume,
  mft : @ntfs.Mft,
  path : String,
) -> Array[ListedEntry] raise VfsError {
  let number = resolve_ntfs(img, vol, mft, path)
  let raw = @ntfs.list_directory(img, vol, mft, number) catch {
    WrongType(_) if number != 5L =>
      raise Unsupported(reason=path + " is not a directory")
    err => raise Corrupt(reason=@ntfs.describe_error(err))
  }
  let out : Array[ListedEntry] = []
  for e in raw {
    // "." 与 ".." 是目录自引用，不是子项
    if e.name == "." || e.name == ".." {
      continue
    }
    out.push(entry_of_ntfs(img, vol, mft, e))
  }
  out
}

///|
fn entry_of_ntfs(
  img : @block.Image,
  vol : @ntfs.Volume,
  mft : @ntfs.Mft,
  e : @ntfs.DirEntry,
) -> ListedEntry {
  // 个别记录损坏时，目录索引里仍有名称和大小提示。
  let entry = ntfs_entry(img, vol, mft, e.record_number, e.name) catch {
    err =>
      return {
        issue: Some(err),
        entry: {
          name: e.name,
          size: e.logical_size,
          allocated: e.allocated_size,
          directory: e.is_directory(),
          symlink: false,
          compressed: false,
          sparse: false,
          encrypted: false,
          reparse: "",
          link_target: "",
          reference: "record " + e.record_number.to_string(),
          mode: 0,
        },
      }
  }
  { entry, issue: None, }
}

///|
fn stat_ntfs(
  img : @block.Image,
  vol : @ntfs.Volume,
  mft : @ntfs.Mft,
  path : String,
) -> Entry raise VfsError {
  let number = resolve_ntfs(img, vol, mft, path)
  ntfs_entry(img, vol, mft, number, last_segment(path))
}

///|
/// 列表和单项查询使用相同的元数据，只有前者可以降级到目录索引。
fn ntfs_entry(
  img : @block.Image,
  vol : @ntfs.Volume,
  mft : @ntfs.Mft,
  number : Int64,
  name : String,
) -> Entry raise VfsError {
  let info = @ntfs.stat_record(img, vol, mft, number) catch {
    err => raise Corrupt(reason=@ntfs.describe_error(err))
  }
  let mut reparse = ""
  let mut link_target = ""
  let mut symlink = false
  let point = @ntfs.reparse_of(img, vol, mft, number) catch {
    err => raise Corrupt(reason=@ntfs.describe_error(err))
  }
  match point {
    Some(rp) => {
      reparse = rp.kind
      symlink = rp.kind == "symlink"
      link_target = rp.print_name
    }
    None => ()
  }
  {
    name,
    size: info.logical_size,
    allocated: info.allocated_size,
    directory: info.is_directory,
    symlink,
    compressed: info.compressed,
    sparse: info.sparse,
    encrypted: info.encrypted,
    reparse,
    link_target,
    reference: "record " + number.to_string(),
    mode: 0,
  }
}

///|
/// 路径 → MFT 记录号。根目录固定是 5。
fn resolve_ntfs(
  img : @block.Image,
  vol : @ntfs.Volume,
  mft : @ntfs.Mft,
  path : String,
) -> Int64 raise VfsError {
  let mut current = 5L
  for name in segments(path) {
    let entries = @ntfs.list_directory(img, vol, mft, current) catch {
      WrongType(_) if current != 5L => raise NotFound(path~)
      err => raise Corrupt(reason=@ntfs.describe_error(err))
    }
    let mut next : Int64? = None
    for e in entries {
      if e.name == name {
        next = Some(e.record_number)
      }
    }
    match next {
      None => raise NotFound(path~)
      Some(n) => current = n
    }
  }
  current
}

///|
fn ntfs_version(
  img : @block.Image,
  vol : @ntfs.Volume,
  mft : @ntfs.Mft,
) -> String {
  let version = @ntfs.read_volume_version(img, vol, mft) catch {
    _ => return "?"
  }
  version.major.to_string() + "." + version.minor.to_string()
}

///|
/// 卷序列号按 Windows `dir` 的样子打印：8 位十六进制，中间一个连字符。
fn hex_serial(serial : Int64) -> String {
  let chars : Array[Char] = []
  for i in 0..<8 {
    if i == 4 {
      chars.push('-')
    }
    let nibble = ((serial >> ((7 - i) * 4)) & 0xFL).to_int()
    let code = if nibble < 10 { 48 + nibble } else { 55 + nibble }
    if code.to_char() is Some(c) {
      chars.push(c)
    }
  }
  String::from_array(chars)
}

///|
fn open_ntfs(
  img : @block.Image,
  vol : @ntfs.Volume,
  mft : @ntfs.Mft,
  path : String,
  stream : String,
) -> File raise VfsError {
  let number = resolve_ntfs(img, vol, mft, path)
  let label = if stream == "" { path } else { path + ":" + stream }
  let reader = @ntfs.open_stream(img, vol, mft, number, name=stream) catch {
    err => raise ntfs_read_error(err, label)
  }
  { size: reader.size, content: NtfsFile(reader, label), }
}

///|
fn describe_ntfs(
  img : @block.Image,
  vol : @ntfs.Volume,
  mft : @ntfs.Mft,
) -> String {
  "ntfs " +
  ntfs_version(img, vol, mft) +
  "  cluster=" +
  vol.cluster_size.to_string() +
  " B  mft_record=" +
  vol.mft_record_size.to_string() +
  " B  index_record=" +
  vol.index_record_size.to_string() +
  " B  serial=" +
  hex_serial(vol.serial_number)
}

///|
fn streams_ntfs(
  img : @block.Image,
  vol : @ntfs.Volume,
  mft : @ntfs.Mft,
  path : String,
) -> Array[Stream] raise VfsError {
  let number = resolve_ntfs(img, vol, mft, path)
  let raw = @ntfs.list_streams(img, vol, mft, number) catch {
    err => raise Corrupt(reason=@ntfs.describe_error(err))
  }
  let out : Array[Stream] = []
  for s in raw {
    out.push({
      name: s.name,
      size: s.size,
      allocated: s.allocated,
      compressed: s.compressed,
      sparse: s.sparse,
      encrypted: s.encrypted,
    })
  }
  out
}
