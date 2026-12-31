///|
fn ext4_error(err : @ext4.Ext4Error) -> VfsError {
  match err {
    UnsupportedFeature(_) => Unsupported(reason=@ext4.describe_error(err))
    _ => Corrupt(reason=@ext4.describe_error(err))
  }
}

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

///|
fn open_ext4(
  img : @block.Image,
  sb : @ext4.Superblock,
  path : String,
) -> File raise VfsError {
  let inode = resolve_ext4(img, sb, path)
  if inode.is_directory() {
    raise Unsupported(reason=path + " is a directory")
  }
  let reader = @ext4.open_inode(img, sb, inode) catch {
    err => raise ext4_error(err)
  }
  { size: reader.size, content: Ext4File(reader), }
}

///|
fn describe_ext4(sb : @ext4.Superblock) -> String {
  let label = if sb.volume_name == "" { "(unnamed)" } else { sb.volume_name }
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
