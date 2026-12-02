// 统一卷接口。
//
// 这一层的存在理由只有一个：让"支持一种新文件系统"变成往 `Fs` 上加一个
// 变体，而不是在 CLI、示例、浏览器入口里各加一遍 if。上层只认 `Volume`
// 与 `Entry`，不认 NTFS 还是 ext4。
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
  /// 实际占用字节数。ext4 上没有单独的分配字段，按 extent 覆盖的块算。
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
/// 每次列目录都重建一遍是白花钱。建不出来就当没识别到——一个连 MFT 都
/// 打不开的 NTFS 卷，列目录和读文件都做不了。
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
// 打开与探测
// ---------------------------------------------------------------------------

///|
fn try_ntfs(img : @block.Image, start_lba : Int64) -> Volume? {
  let vol = @ntfs.Volume::open(img, start_lba) catch { _ => return None }
  let mft = @ntfs.Mft::open(img, vol) catch { _ => return None }
  Some({ img, start_lba, fs: Fs::Ntfs(vol, mft), })
}

///|
fn try_ext4(img : @block.Image, start_lba : Int64) -> Volume? {
  let sb = @ext4.Superblock::open(img, start_lba) catch { _ => return None }
  Some({ img, start_lba, fs: Fs::Ext4(sb), })
}

///|
fn open_at(img : @block.Image, start_lba : Int64) -> Volume? {
  match try_ntfs(img, start_lba) {
    Some(vol) => Some(vol)
    None => try_ext4(img, start_lba)
  }
}

///|
/// 在镜像里找所有能识别的卷。
///
/// 裸卷优先：偏移 0 处的引导扇区如果已经是 NTFS/ext4 卷头，就不再看分区
/// 表——否则会把卷头当 MBR 读，得到一个看起来像分区表的垃圾。
pub fn detect(img : @block.Image) -> Array[Volume] {
  let out : Array[Volume] = []
  match open_at(img, 0L) {
    Some(vol) => {
      out.push(vol)
      return out
    }
    None => ()
  }
  let parts = @partition.read(img) catch { _ => [] }
  for part in parts {
    match open_at(img, part.start_lba) {
      Some(vol) => out.push(vol)
      None => ()
    }
  }
  out
}

///|
/// 打开镜像里的第一个卷。读单卷镜像是常用路径，省得调用方写下标。
pub fn open(img : @block.Image) -> Volume raise VfsError {
  let found = detect(img)
  if found.is_empty() {
    raise Unsupported(reason="no NTFS or ext4 volume found in this image")
  }
  found[0]
}

// ---------------------------------------------------------------------------
// 目录与内容
// ---------------------------------------------------------------------------

///|
pub fn Volume::list(
  self : Volume,
  path : String,
) -> Array[Entry] raise VfsError {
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
  match self.fs {
    Ntfs(vol, mft) => {
      let number = resolve_ntfs(self.img, vol, mft, path)
      @ntfs.read_file(self.img, vol, mft, number) catch {
        err => raise Corrupt(reason=@ntfs.describe_error(err))
      }
    }
    Ext4(sb) => {
      let inode = resolve_ext4(self.img, sb, path)
      @ext4.read_inode_data(self.img, sb, inode) catch {
        err => raise Corrupt(reason=@ext4.describe_error(err))
      }
    }
  }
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
        err => raise Corrupt(reason=@ntfs.describe_error(err))
      }
    }
    Ext4(_) => raise Unsupported(reason="ext4 has no named data streams")
  }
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
    Ext4(_) => []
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
) -> Array[Entry] raise VfsError {
  let number = resolve_ntfs(img, vol, mft, path)
  let raw = @ntfs.list_directory(img, vol, mft, number) catch {
    err => raise Corrupt(reason=@ntfs.describe_error(err))
  }
  let out : Array[Entry] = []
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
) -> Entry {
  // stat_record 会再解一遍记录；失败就退回目录项自带的字段，
  // 宁可少几个标记，也不要因为一条坏记录让整个 ls 失败。
  let mut size = e.logical_size
  let mut allocated = e.allocated_size
  let mut directory = e.is_directory()
  let mut compressed = false
  let mut sparse = false
  let mut encrypted = false
  match stat_or_none(img, vol, mft, e.record_number) {
    Some(info) => {
      size = info.logical_size
      allocated = info.allocated_size
      directory = info.is_directory
      compressed = info.compressed
      sparse = info.sparse
      encrypted = info.encrypted
    }
    None => ()
  }
  let mut reparse = ""
  let mut link_target = ""
  let mut symlink = false
  match reparse_or_none(img, vol, mft, e.record_number) {
    Some(rp) => {
      reparse = rp.kind
      symlink = rp.kind == "symlink"
      link_target = rp.print_name
    }
    None => ()
  }
  {
    name: e.name,
    size,
    allocated,
    directory,
    symlink,
    compressed,
    sparse,
    encrypted,
    reparse,
    link_target,
    reference: "record " + e.record_number.to_string(),
    mode: 0,
  }
}

///|
fn stat_ntfs(
  img : @block.Image,
  vol : @ntfs.Volume,
  mft : @ntfs.Mft,
  path : String,
) -> Entry raise VfsError {
  let number = resolve_ntfs(img, vol, mft, path)
  let info = @ntfs.stat_record(img, vol, mft, number) catch {
    err => raise Corrupt(reason=@ntfs.describe_error(err))
  }
  let mut reparse = ""
  let mut link_target = ""
  let mut symlink = false
  match reparse_or_none(img, vol, mft, number) {
    Some(rp) => {
      reparse = rp.kind
      symlink = rp.kind == "symlink"
      link_target = rp.print_name
    }
    None => ()
  }
  {
    name: last_segment(path),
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
fn stat_or_none(
  img : @block.Image,
  vol : @ntfs.Volume,
  mft : @ntfs.Mft,
  number : Int64,
) -> @ntfs.FileInfo? {
  let info = @ntfs.stat_record(img, vol, mft, number) catch { _ => return None }
  Some(info)
}

///|
fn reparse_or_none(
  img : @block.Image,
  vol : @ntfs.Volume,
  mft : @ntfs.Mft,
  number : Int64,
) -> @ntfs.ReparsePoint? {
  let rp = @ntfs.reparse_of(img, vol, mft, number) catch { _ => return None }
  rp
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
) -> Array[Entry] raise VfsError {
  let dir = resolve_ext4(img, sb, path)
  let raw = @ext4.list_directory(img, sb, dir) catch {
    err => raise Corrupt(reason=@ext4.describe_error(err))
  }
  let out : Array[Entry] = []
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
) -> Entry {
  // 目录项只带 inode 号与类型，大小与链接标记要再读一次 inode。
  // 读不出来退成 0 字节而不是让整次 ls 失败。
  let inode = @ext4.read_inode(img, sb, e.inode) catch {
    _ =>
      return {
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
      }
  }
  {
    name: e.name,
    size: inode.size,
    allocated: allocated_ext4(img, sb, inode),
    directory: inode.is_directory(),
    symlink: inode.is_symlink(),
    compressed: false,
    sparse: false,
    encrypted: false,
    reparse: "",
    link_target: link_target_ext4(img, sb, inode),
    reference: "inode " + e.inode.to_string(),
    mode: inode.mode.to_int(),
  }
}

///|
fn stat_ext4(
  img : @block.Image,
  sb : @ext4.Superblock,
  path : String,
) -> Entry raise VfsError {
  let inode = resolve_ext4(img, sb, path)
  let name = if segments(path).is_empty() { "/" } else { last_segment(path) }
  {
    name,
    size: inode.size,
    allocated: allocated_ext4(img, sb, inode),
    directory: inode.is_directory(),
    symlink: inode.is_symlink(),
    compressed: false,
    sparse: false,
    encrypted: false,
    reparse: "",
    link_target: link_target_ext4(img, sb, inode),
    reference: "inode " + inode.number.to_string(),
    mode: inode.mode.to_int(),
  }
}

///|
/// ext4 的"分配大小"= extent 覆盖的块数 × 块大小。未初始化段也算分配：
/// 那些块在磁盘上确实被占着，只是内容没写过。
fn allocated_ext4(
  img : @block.Image,
  sb : @ext4.Superblock,
  inode : @ext4.Inode,
) -> Int64 {
  let runs = @ext4.extent_runs(img, sb, inode) catch { _ => return 0L }
  let mut blocks = 0L
  for run in runs {
    blocks = blocks + run.length
  }
  blocks * sb.block_size.to_int64()
}

///|
/// ext4 的链接目标就是 inode 内容本身（快链接存在 `i_block` 里）。读不出来
/// 就返回空串，不让一条坏链接毁掉整个目录列表。
fn link_target_ext4(
  img : @block.Image,
  sb : @ext4.Superblock,
  inode : @ext4.Inode,
) -> String {
  if !inode.is_symlink() {
    return ""
  }
  let body = @ext4.read_inode_data(img, sb, inode) catch { _ => return "" }
  @utf8.decode_lossy(body)
}

///|
fn resolve_ext4(
  img : @block.Image,
  sb : @ext4.Superblock,
  path : String,
) -> @ext4.Inode raise VfsError {
  // 根目录固定是 inode 2
  let mut inode = @ext4.read_inode(img, sb, 2L) catch {
    err => raise Corrupt(reason=@ext4.describe_error(err))
  }
  for name in segments(path) {
    let entries = @ext4.list_directory(img, sb, inode) catch {
      err => raise Corrupt(reason=@ext4.describe_error(err))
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
      err => raise Corrupt(reason=@ext4.describe_error(err))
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
