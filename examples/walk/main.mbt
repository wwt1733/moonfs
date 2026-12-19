// 递归遍历一块镜像，打印整棵目录树。
//
// 这是库 API 的最小完整用法：读镜像 → 探测卷 → 列目录 → 读命名流。全程
// 不经过 CLI 的参数解析。卷探测和路径解析走 `@vfs`，所以
// 同一份示例对 NTFS 与 ext4 都成立——这正是加这一层的目的。
//
//   moon run examples/walk -- testdata/synth-ntfs.img
//   moon run examples/walk -- testdata/ext4.img
//
// 示例刻意不跟随链接。目标可能根本不在镜像里，跟过去等于凭空造出一条
// 镜像中并不存在的路径；能读到的是链接本身——类型与目标字符串，原样
// 打印出来。

///|
/// 递归深度上限。
///
/// 不跟随链接已经挡住了大多数环，但目录联接仍可能指回祖先。用上限兜底，
/// 比相信"镜像里不会有环"可靠。
const MAX_DEPTH : Int32 = 32

///|
/// 文件名右侧的标记。顺序固定，保证跨后端逐字节一致。
fn marks_of(entry : @vfs.Entry) -> String {
  let mut marks = ""
  if entry.compressed {
    marks = marks + " compressed"
  }
  if entry.encrypted {
    marks = marks + " encrypted"
  }
  if entry.sparse {
    marks = marks + " sparse"
  }
  if entry.link_target != "" {
    let kind = if entry.reparse == "" { "link" } else { entry.reparse }
    marks = marks + " " + kind + " -> " + entry.link_target + " (not followed)"
  }
  marks
}

///|
fn walk(vol : @vfs.Volume, prefix : String, depth : Int32) -> Unit {
  if depth > MAX_DEPTH {
    println(prefix + "  ... (depth limit)")
    return
  }
  let entries = vol.list(prefix) catch {
    err => {
      println("walk stopped: " + @vfs.describe_error(err))
      return
    }
  }
  for entry in entries {
    let path = prefix + "/" + entry.name
    if entry.directory && !entry.symlink && entry.reparse == "" {
      println(path + "/")
      walk(vol, path, depth + 1)
    } else {
      println(path + "  " + entry.size.to_string() + " B" + marks_of(entry))
      if !vol.supports_streams() {
        continue
      }
      // 命名流与默认流分开列出。
      let streams : Array[@vfs.Stream] = vol.streams(path) catch { _ => [] }
      for stream in streams {
        println("    :" + stream.name + "  " + stream.size.to_string() + " B")
      }
    }
  }
}

///|
fn main {
  let args = @env.args()
  // 各后端对 argv 的处理不同：js 会把解释器与脚本路径都带进来，wasm-gc
  // 只有一个程序名。镜像路径固定是最后一个参数。
  if args.length() < 2 {
    println("usage: moon run examples/walk -- <image>")
    return
  }
  let path = args[args.length() - 1]
  let bytes = @fs.read_file_to_bytes(path) catch {
    _ => {
      println("cannot read " + path)
      println("usage: moon run examples/walk -- <image>")
      return
    }
  }
  let img = @block.Image::from_bytes(bytes) catch {
    err => {
      println("bad image: " + @block.reason_of(err))
      return
    }
  }
  let scan = @vfs.scan(img)
  for issue in scan.issues {
    println("warning: " + @vfs.describe_error(issue))
  }
  if scan.volumes.is_empty() {
    println("no readable volume in " + path)
    @env.exit(1)
  }
  for i, vol in scan.volumes {
    println(
      "#" +
      i.to_string() +
      " /  (" +
      (vol.size_bytes() / 1024L).to_string() +
      " KiB, " +
      vol.kind() +
      ")",
    )
    if vol.notes() != "" {
      println(vol.notes())
    }
    walk(vol, "", 0)
  }
}
