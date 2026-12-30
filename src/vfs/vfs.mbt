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
}

///|
pub fn describe_error(err : VfsError) -> String {
  match err {
    NotFound(path~) => "no such file or directory: " + path
    Unsupported(reason~) => reason
    Corrupt(reason~) => reason
  }
}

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
    Ntfs(vol, mft) =>
      "ntfs " +
      ntfs_version(self.img, vol, mft) +
      "  cluster=" +
      vol.cluster_size.to_string() +
      " B  mft_record=" +
      vol.mft_record_size.to_string() +
      " B  index_record=" +
      vol.index_record_size.to_string() +
      " B  serial=" +
      hex_serial(vol.serial_number)
    Ext4(sb) => {
      let label = if sb.volume_name == "" {
        "(unnamed)"
      } else {
        sb.volume_name
      }
      "ext4  block=" +
      sb.block_size.to_string() +
      " B  blocks=" +
      sb.blocks_count.to_string() +
      "  inodes=" +
      sb.inodes_count.to_string() +
      "  inode_size=" +
      sb.inode_size.to_string() +
      " B  groups=" +
      sb.groups_count.to_string() +
      "  label=" +
      label
    }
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
/// 单个目录项的读取结果。issue 非空时 entry 仅用于辨认名称、底层编号与
/// 目录提示，大小和标记可能是索引值或占位值。需要精确元数据时使用 stat。
pub struct ListedEntry {
  entry : Entry
  issue : VfsError?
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
pub fn Volume::read(self : Volume, path : String) -> Bytes raise VfsError {
  self.read_prefix(path, 0x7FFFFFFFFFFFFFFFL).0
}

///|
/// 返回至多 limit 字节和文件逻辑大小。预览无需先构造整个稀疏文件。
pub fn Volume::read_prefix(
  self : Volume,
  path : String,
  limit : Int64,
) -> (Bytes, Int64) raise VfsError {
  if limit < 0L {
    raise Unsupported(reason="negative read limit")
  }
  match self.fs {
    Ntfs(vol, mft) => {
      let number = resolve_ntfs(self.img, vol, mft, path)
      @ntfs.read_file_prefix(self.img, vol, mft, number, limit) catch {
        err => raise ntfs_read_error(err, path)
      }
    }
    Ext4(sb) => {
      let inode = resolve_ext4(self.img, sb, path)
      if inode.is_directory() {
        raise Unsupported(reason=path + " is a directory")
      }
      let bytes = @ext4.read_inode_prefix(self.img, sb, inode, limit) catch {
        err => raise ext4_error(err)
      }
      (bytes, inode.size)
    }
  }
}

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
/// CLI 的 path:stream 只在 NTFS 上拆分。ext4 文件名可以包含冒号。
pub fn Volume::read_spec(self : Volume, spec : String) -> Bytes raise VfsError {
  if self.fs is Ntfs(_, _) {
    if spec.split_once(":") is Some((file, stream)) {
      if stream.is_empty() {
        return self.read(file.to_owned())
      }
      return self.read_stream(file.to_owned(), stream.to_owned())
    }
  }
  self.read(spec)
}

///|
/// 读命名数据流（`path:stream`）。ext4 没有这个概念，明确报不支持，
/// 而不是返回默认流冒充。
pub fn Volume::read_stream(
  self : Volume,
  path : String,
  stream : String,
) -> Bytes raise VfsError {
  match self.fs {
    Ntfs(vol, mft) => {
      let number = resolve_ntfs(self.img, vol, mft, path)
      @ntfs.read_named_stream(self.img, vol, mft, number, stream) catch {
        err => raise ntfs_read_error(err, path + ":" + stream)
      }
    }
    Ext4(_) => raise Unsupported(reason="ext4 has no named data streams")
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
    Ntfs(vol, mft) => {
      let number = resolve_ntfs(self.img, vol, mft, path)
      let raw = @ntfs.list_streams(self.img, vol, mft, number) catch {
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
    Ext4(sb) => {
      let _ = resolve_ext4(self.img, sb, path)
      []
    }
  }
}

// ---------------------------------------------------------------------------
// NTFS 侧
// ---------------------------------------------------------------------------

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

// ---------------------------------------------------------------------------
// ext4 侧
// ---------------------------------------------------------------------------

///|
fn list_ext4(
  img : @block.Image,
  sb : @ext4.Superblock,
  path : String,
) -> Array[ListedEntry] raise VfsError {
  let dir = resolve_ext4(img, sb, path)
  if !dir.is_directory() && dir.number != 2L {
    raise Unsupported(reason=path + " is not a directory")
  }
  let raw = @ext4.list_directory(img, sb, dir) catch {
    err => raise ext4_error(err)
  }
  let out : Array[ListedEntry] = []
  for e in raw {
    if e.name == "." || e.name == ".." {
      continue
    }
    out.push(entry_of_ext4(img, sb, e))
  }
  out
}

///|
fn entry_of_ext4(
  img : @block.Image,
  sb : @ext4.Superblock,
  e : @ext4.DirEntry,
) -> ListedEntry {
  // 单个坏条目不能让兄弟项消失。只有列表允许降级，stat 会返回原始错误。
  let inode = @ext4.read_inode(img, sb, e.inode) catch {
    err =>
      return {
        issue: Some(ext4_error(err)),
        entry: {
          name: e.name,
          size: 0L,
          allocated: 0L,
          directory: e.is_directory(),
          symlink: false,
          compressed: false,
          sparse: false,
          encrypted: false,
          reparse: "",
          link_target: "",
          reference: "inode " + e.inode.to_string(),
          mode: 0,
        },
      }
  }
  let mut issue : VfsError? = None
  let usage = @ext4.inode_usage(img, sb, inode) catch {
    err => {
      issue = Some(ext4_error(err))
      (0L, false)
    }
  }
  let target = link_target_ext4(img, sb, inode) catch {
    err => {
      if issue is None {
        issue = Some(ext4_error(err))
      }
      ""
    }
  }
  { entry: ext4_entry(e.name, inode, usage, target), issue, }
}

///|
fn stat_ext4(
  img : @block.Image,
  sb : @ext4.Superblock,
  path : String,
) -> Entry raise VfsError {
  let inode = resolve_ext4(img, sb, path)
  let usage = @ext4.inode_usage(img, sb, inode) catch {
    err => raise ext4_error(err)
  }
  let target = link_target_ext4(img, sb, inode) catch {
    err => raise ext4_error(err)
  }
  ext4_entry(last_segment(path), inode, usage, target)
}

///|
fn ext4_entry(
  name : String,
  inode : @ext4.Inode,
  usage : (Int64, Bool),
  target : String,
) -> Entry {
  {
    name,
    size: inode.size,
    allocated: usage.0,
    directory: inode.is_directory(),
    symlink: inode.is_symlink(),
    compressed: false,
    sparse: usage.1,
    encrypted: inode.is_encrypted(),
    reparse: "",
    link_target: target,
    reference: "inode " + inode.number.to_string(),
    mode: inode.mode.to_int(),
  }
}

///|
fn link_target_ext4(
  img : @block.Image,
  sb : @ext4.Superblock,
  inode : @ext4.Inode,
) -> String raise @ext4.Ext4Error {
  if !inode.is_symlink() || inode.is_encrypted() {
    return ""
  }
  @utf8.decode_lossy(@ext4.read_inode_data(img, sb, inode))
}

///|
fn resolve_ext4(
  img : @block.Image,
  sb : @ext4.Superblock,
  path : String,
) -> @ext4.Inode raise VfsError {
  // 根目录固定是 inode 2
  let mut inode = @ext4.read_inode(img, sb, 2L) catch {
    err => raise ext4_error(err)
  }
  for name in segments(path) {
    if !inode.is_directory() && inode.number != 2L {
      raise NotFound(path~)
    }
    let entries = @ext4.list_directory(img, sb, inode) catch {
      err => raise ext4_error(err)
    }
    let mut next : Int64? = None
    for e in entries {
      if e.name == name {
        next = Some(e.inode)
      }
    }
    let number = match next {
      None => raise NotFound(path~)
      Some(n) => n
    }
    inode = @ext4.read_inode(img, sb, number) catch {
      err => raise ext4_error(err)
    }
  }
  inode
}

// ---------------------------------------------------------------------------
// 小工具
// ---------------------------------------------------------------------------

///|
fn segments(path : String) -> Array[String] {
  let out : Array[String] = []
  for seg in path.split("/") {
    let s = seg.to_owned()
    if s != "" && s != "." {
      out.push(s)
    }
  }
  out
}

///|
fn last_segment(path : String) -> String {
  let segs = segments(path)
  if segs.is_empty() {
    "/"
  } else {
    segs[segs.length() - 1]
  }
}
