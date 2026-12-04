// moonfs 命令行入口。
//
// 这一层只做三件事：读镜像、按子命令取数、打印。文件系统的差异全部
// 收敛在 `@vfs` 里，所以下面没有任何一处判断"这是 NTFS 还是 ext4"。
//
// 用法：
//   moonfs info <image>
//   moonfs partitions <image>
//   moonfs ls <image> [path]
//   moonfs stat <image> <path>
//   moonfs cat <image> <path>[:stream]
//   moonfs streams <image> <path>
//   moonfs export <image> <path> <out>

///|
fn usage() -> Unit {
  println("moonfs — read-only filesystem image inspector")
  println("")
  println("usage:")
  println(
    "  moonfs info <image>                 volume geometry and partition count",
  )
  println("  moonfs partitions <image>           partition table entries")
  println("  moonfs ls <image> [path]            list a directory (default /)")
  println("  moonfs stat <image> <path>          one entry: sizes, type, flags")
  println(
    "  moonfs cat <image> <path>[:stream]   print the default or a named stream",
  )
  println("  moonfs streams <image> <path>       list named data streams (ADS)")
  println("  moonfs export <image> <path> <out>  extract a file to disk")
  println("")
  println("  --volume <n> reads volume #n as printed by `info` (default 0)")
  println(
    "  --out <file>  (cat) write the bytes unchanged instead of printing them",
  )
}

///|
fn format_size(bytes : Int64) -> String {
  if bytes >= 1073741824L {
    (bytes.to_double() / 1073741824.0).to_string() + " GiB"
  } else if bytes >= 1048576L {
    (bytes.to_double() / 1048576.0).to_string() + " MiB"
  } else if bytes >= 1024L {
    (bytes.to_double() / 1024.0).to_string() + " KiB"
  } else {
    bytes.to_string() + " B"
  }
}

///|
fn scheme_name(part : @partition.Partition) -> String {
  match part.scheme {
    Mbr => "mbr"
    Gpt => "gpt"
  }
}

///|
fn partition_error_text(err : @partition.PartitionError) -> String {
  match err {
    Io(reason~) => "cannot read partition table: " + reason
    BadSignature(found~) =>
      "no MBR signature at end of sector 0 (found 0x" + found.to_string() + ")"
    Corrupt(reason~) => reason
  }
}

///|
fn describe_partition(part : @partition.Partition) -> String {
  let mut line = "  #" + part.index.to_string() + "  " + scheme_name(part)
  if part.scheme is Gpt {
    line = line + "  " + part.type_guid
    if part.name != "" {
      line = line + "  \"" + part.name + "\""
    }
  } else {
    line = line +
      "  type=0x" +
      part.mbr_type.to_string() +
      (if part.bootable { "  [active]" } else { "" })
  }
  line +
  "  start=" +
  part.start_lba.to_string() +
  "  sectors=" +
  part.sector_count.to_string() +
  "  size=" +
  format_size(part.sector_count * 512L)
}

///|
/// 读入镜像文件。失败时返回一句人能看懂的话，而不是抛到调用栈上。
fn read_image(path : String) -> Result[@block.Image, String] {
  let bytes = @fs.read_file_to_bytes(path) catch {
    _ => return Err("cannot read " + path)
  }
  let img = @block.Image::from_bytes(bytes) catch {
    err => return Err(@block.reason_of(err))
  }
  Ok(img)
}

///|
/// 打印错误并以非零状态退出。
///
/// 退出码不是装饰：CI 和脚本靠它判断成败。只打印不退出会让调用方以为
/// 命令成功了，而实际上什么都没读到。
fn fail(message : String) -> Unit {
  println("error: " + message)
  let _ : Unit = @env.exit(1)
}

///|
fn pad_right(text : String, width : Int32) -> String {
  let mut out = text
  while out.length() < width {
    out = out + " "
  }
  out
}

///|
/// 低 12 位按八进制打印，固定四位：`0644` / `4755`。
fn octal4(value : Int32) -> String {
  let v = value & 0xFFF
  let mut out = ""
  for shift in [9, 6, 3, 0] {
    out = out + ((v >> shift) & 7).to_string()
  }
  out
}

///|
/// `ls -l` 那种十字符号串。`setuid` / `setgid` / `sticky` 覆盖了执行位，
/// 单独标出来——`4755` 打印成 `-rwsr-xr-x` 才和 `chmod` 对得上。
fn mode_text(mode : Int32) -> String {
  let kind = match mode & 0xF000 {
    0x4000 => "d"
    0xA000 => "l"
    0x8000 => "-"
    0x1000 => "p"
    0x2000 => "c"
    0x6000 => "b"
    0xC000 => "s"
    _ => "?"
  }
  let mut out = kind
  out = out + bit_text(mode, 0x100, "r")
  out = out + bit_text(mode, 0x80, "w")
  out = out + special_text(mode, 0x40, 0x800, "s", "S", "x")
  out = out + bit_text(mode, 0x20, "r")
  out = out + bit_text(mode, 0x10, "w")
  out = out + special_text(mode, 0x8, 0x400, "s", "S", "x")
  out = out + bit_text(mode, 0x4, "r")
  out = out + bit_text(mode, 0x2, "w")
  out = out + special_text(mode, 0x1, 0x200, "t", "T", "x")
  out
}

///|
fn bit_text(mode : Int32, bit : Int32, ch : String) -> String {
  if (mode & bit) != 0 {
    ch
  } else {
    "-"
  }
}

///|
/// 执行位被 `setuid` / `setgid` / `sticky` 占用时的写法：有执行位是小写
/// 字母，没有执行位是大写字母。
fn special_text(
  mode : Int32,
  exec_bit : Int32,
  special_bit : Int32,
  lower : String,
  upper : String,
  exec_letter : String,
) -> String {
  let has_special = (mode & special_bit) != 0
  let has_exec = (mode & exec_bit) != 0
  if has_special {
    if has_exec {
      lower
    } else {
      upper
    }
  } else if has_exec {
    exec_letter
  } else {
    "-"
  }
}

///|
/// 按 `info` 打印的 `#` 号取一个卷。
///
/// 这里的序号跟 `info` 的 `#` 列是同一个：跟着分区表走，裸卷记 0。不用
/// `detect` 返回数组的下标——一个分区不可识别时两者会错开，用户看到的
/// 是 `#2`，按数组下标却取到第 3 个卷，读出的内容跟看到的对不上。
fn select_volume(img : @block.Image, wanted : Int32) -> @vfs.Volume? {
  let found = @vfs.detect(img)
  if found.is_empty() {
    fail("no NTFS or ext4 volume found in this image")
    return None
  }
  let parts = @partition.read(img) catch { _ => [] }
  for vol in found {
    if volume_index(vol, parts) == wanted {
      return Some(vol)
    }
  }
  fail(
    "no volume #" +
    wanted.to_string() +
    " (image has " +
    found.length().to_string() +
    " readable)",
  )
  None
}

///|
/// 从参数里摘出 `--volume N` 与 `--out <path>`，返回剩下的参数。
///
/// 做成前置扫描而不是每个子命令各解一遍：位置参数的数量本来就固定
/// （路径、子路径、输出文件），flag 夹在中间也不会被当成路径。
fn take_flags(args : Array[String]) -> (Array[String], Int32, String) {
  let rest : Array[String] = []
  let mut wanted = 0
  let mut out_path = ""
  let mut i = 0
  while i < args.length() {
    if args[i] == "--volume" {
      if i + 1 < args.length() {
        match parse_index(args[i + 1]) {
          Some(n) => wanted = n
          None => fail("--volume expects a number, got " + args[i + 1])
        }
        i = i + 2
        continue
      } else {
        fail("--volume expects a number")
      }
    }
    if args[i] == "--out" {
      if i + 1 < args.length() {
        out_path = args[i + 1]
        i = i + 2
        continue
      } else {
        fail("--out expects a path")
      }
    }
    rest.push(args[i])
    i = i + 1
  }
  (rest, wanted, out_path)
}

///|
/// 这段字节能不能当文本显示：不能含 NUL，且必须是合法 UTF-8。
///
/// 两个条件都要。NUL 在 UTF-8 里是合法码点，但文本文件里不该出现；
/// 只查 UTF-8 会让一张全零的磁盘页被当成"合法的空字符文本"打到终端上。
fn is_displayable_text(data : Bytes) -> Bool {
  for i in 0..<data.length() {
    if data[i].to_int() == 0 {
      return false
    }
  }
  let mut result = true
  let _ = @utf8.decode(data) catch {
    _ => {
      result = false
      ""
    }
  }
  result
}

///|
fn parse_index(text : String) -> Int32? {
  if text.length() == 0 {
    return None
  }
  let mut value = 0
  for c in text {
    if c < '0' || c > '9' {
      return None
    }
    value = value * 10 + (c.to_int() - 48)
  }
  Some(value)
}

///|
fn cmd_partitions(path : String) -> Unit {
  match read_image(path) {
    Err(message) => fail(message)
    Ok(img) => {
      let result = Ok(@partition.read(img)) catch { e => Err(e) }
      match result {
        Err(err) => fail(partition_error_text(err))
        Ok(parts) =>
          if parts.length() == 0 {
            println("no partitions found")
          } else {
            for part in parts {
              println(describe_partition(part))
            }
          }
      }
    }
  }
}

///|
/// 卷在 `info` 里的序号：跟着分区表走，裸卷记 0。
fn volume_index(
  vol : @vfs.Volume,
  parts : Array[@partition.Partition],
) -> Int32 {
  if vol.start_lba == 0L {
    return 0
  }
  let mut i = 0
  for part in parts {
    if part.start_lba == vol.start_lba {
      return i
    }
    i = i + 1
  }
  0
}

///|
fn cmd_info(path : String) -> Unit {
  match read_image(path) {
    Err(message) => fail(message)
    Ok(img) => {
      println("image:      " + path)
      println("size:       " + format_size(img.size()))
      println(
        "sectors:    " +
        img.sector_count().to_string() +
        " x " +
        img.sector_size().to_string() +
        " B",
      )
      let parts = @partition.read(img) catch { _ => [] }
      println("partitions: " + parts.length().to_string())
      let found = @vfs.detect(img)
      if found.is_empty() {
        println("volumes:    0 (no NTFS or ext4 volume found)")
        return
      }
      for vol in found {
        let mut line = "  #" +
          volume_index(vol, parts).to_string() +
          " " +
          vol.describe()
        let note = vol.notes()
        if note != "" {
          line = line + "  [" + note + "]"
        }
        println(line)
      }
    }
  }
}

///|
fn cmd_ls(image_path : String, sub_path : String, wanted : Int32) -> Unit {
  match read_image(image_path) {
    Err(message) => fail(message)
    Ok(img) =>
      match select_volume(img, wanted) {
        None => ()
        Some(vol) => {
          let entries = vol.list(sub_path) catch {
            err => {
              fail(@vfs.describe_error(err))
              return
            }
          }
          for entry in entries {
            println(
              pad_right(entry.name, 28) +
              pad_right(entry.size.to_string() + " B", 14) +
              entry.marks(),
            )
          }
        }
      }
  }
}

///|
fn entry_type(entry : @vfs.Entry) -> String {
  if entry.directory {
    "directory"
  } else if entry.symlink {
    "symlink"
  } else {
    "file"
  }
}

///|
/// `stat` 的 flags 行。不用 `Entry::marks`：那里带前导空格，是给 `ls`
/// 拼接用的，这里要的是能单独读的一行。
fn flags_text(entry : @vfs.Entry) -> String {
  let parts : Array[String] = []
  if entry.directory {
    parts.push("dir")
  }
  if entry.compressed {
    parts.push("compressed")
  }
  if entry.sparse {
    parts.push("sparse")
  }
  if entry.encrypted {
    parts.push("encrypted")
  }
  if entry.reparse != "" {
    parts.push("reparse:" + entry.reparse)
  }
  if parts.is_empty() {
    return "none"
  }
  let mut out = ""
  for part in parts {
    if out != "" {
      out = out + " "
    }
    out = out + part
  }
  out
}

///|
fn cmd_stat(image_path : String, sub_path : String, wanted : Int32) -> Unit {
  match read_image(image_path) {
    Err(message) => fail(message)
    Ok(img) =>
      match select_volume(img, wanted) {
        None => ()
        Some(vol) => {
          let entry = vol.stat(sub_path) catch {
            err => {
              fail(@vfs.describe_error(err))
              return
            }
          }
          println("path:       " + sub_path)
          println("name:       " + entry.name)
          println("type:       " + entry_type(entry))
          // NTFS 没有 POSIX 权限位，`mode` 为 0；这时不打印一行 0000 让人
          // 以为权限真就是 0000。ext4 一侧才是真的 i_mode。
          if entry.mode != 0 {
            println(
              "mode:       " +
              octal4(entry.mode) +
              " (" +
              mode_text(entry.mode) +
              ")",
            )
          }
          println("size:       " + entry.size.to_string() + " B")
          println("allocated:  " + entry.allocated.to_string() + " B")
          println("reference:  " + entry.reference)
          println("flags:      " + flags_text(entry))
        }
      }
  }
}

///|
fn cmd_cat(
  image_path : String,
  sub_path : String,
  out_path : String,
  wanted : Int32,
) -> Unit {
  match read_image(image_path) {
    Err(message) => fail(message)
    Ok(img) =>
      match select_volume(img, wanted) {
        None => ()
        Some(vol) => {
          // `path:stream` 表示读命名数据流；冒号后没有内容就是默认流
          let pieces : Array[String] = []
          for piece in sub_path.split(":") {
            pieces.push(piece.to_owned())
          }
          let file_part = if pieces.length() > 0 { pieces[0] } else { "" }
          let stream = if pieces.length() > 1 { pieces[1] } else { "" }
          let data = if stream == "" {
            vol.read(file_part) catch {
              err => {
                fail(@vfs.describe_error(err))
                return
              }
            }
          } else {
            vol.read_stream(file_part, stream) catch {
              err => {
                fail(@vfs.describe_error(err))
                return
              }
            }
          }
          if out_path != "" {
            // 写文件这条路是字节保真的（与 export 同一实现）。终端不行：
            // MoonBit 只有 `println`，它必然追加换行，而且非 UTF-8 字节
            // 在转成 String 时会被替换成 U+FFFD。
            @fs.write_bytes_to_file(out_path, data) catch {
              _ => {
                println("error: cannot write " + out_path)
                return
              }
            }
            println(
              "wrote " + out_path + " (" + data.length().to_string() + " bytes)",
            )
            return
          }
          if !is_displayable_text(data) {
            fail(
              file_part +
              " is not text (" +
              data.length().to_string() +
              " bytes, contains NUL or invalid UTF-8); use `cat --out <file>` or `export` to keep the bytes unchanged",
            )
            return
          }
          // 文本：末尾那个换行由 `println` 追加，所以原文自带一个时要先去掉，
          // 否则管道里会多一个字节。
          let text = @utf8.decode_lossy(data)
          let body = if text.has_suffix("\n") {
            text[:text.length() - 1].to_owned()
          } else {
            text
          }
          println(body)
        }
      }
  }
}

///|
fn cmd_streams(image_path : String, sub_path : String, wanted : Int32) -> Unit {
  match read_image(image_path) {
    Err(message) => fail(message)
    Ok(img) =>
      match select_volume(img, wanted) {
        None => ()
        Some(vol) => {
          let streams = vol.streams(sub_path) catch {
            err => {
              fail(@vfs.describe_error(err))
              return
            }
          }
          if streams.length() == 0 {
            println("no named data streams")
            return
          }
          for stream in streams {
            let mut marks = ""
            if stream.compressed {
              marks = marks + " compressed"
            }
            if stream.sparse {
              marks = marks + " sparse"
            }
            if stream.encrypted {
              marks = marks + " encrypted"
            }
            println(
              pad_right(stream.name, 28) +
              pad_right(stream.size.to_string() + " B", 14) +
              marks,
            )
          }
        }
      }
  }
}

///|
fn cmd_export(
  image_path : String,
  sub_path : String,
  out_path : String,
  wanted : Int32,
) -> Unit {
  match read_image(image_path) {
    Err(message) => fail(message)
    Ok(img) =>
      match select_volume(img, wanted) {
        None => ()
        Some(vol) => {
          let data = vol.read(sub_path) catch {
            err => {
              fail(@vfs.describe_error(err))
              return
            }
          }
          @fs.write_bytes_to_file(out_path, data) catch {
            _ => {
              println("error: cannot write " + out_path)
              return
            }
          }
          println(
            "wrote " + out_path + " (" + data.length().to_string() + " bytes)",
          )
        }
      }
  }
}

///|
fn is_command(name : String) -> Bool {
  match name {
    "info" | "partitions" | "ls" | "stat" | "cat" | "export" | "streams" => true
    _ => false
  }
}

///|
fn main {
  // 不同后端对 argv 的处理不一样：js 下 `process.argv` 会把解释器与脚本
  // 路径都带进来，wasm-gc 下只有程序名。所以要找子命令本身，而不是假定
  // 它固定在 args[1]——否则同一份源码在 js 上第一条命令就报 unknown。
  let (args, wanted, out_path) = take_flags(@env.args())
  let mut start = 0
  let mut found = false
  while start < args.length() {
    if is_command(args[start]) {
      found = true
      break
    }
    start = start + 1
  }
  if !found || args.length() < start + 2 {
    usage()
    return
  }
  let command = args[start]
  let path = args[start + 1]
  match command {
    "info" => cmd_info(path)
    "partitions" => cmd_partitions(path)
    "ls" => {
      let sub = if args.length() > start + 2 { args[start + 2] } else { "/" }
      cmd_ls(path, sub, wanted)
    }
    "stat" =>
      if args.length() > start + 2 {
        cmd_stat(path, args[start + 2], wanted)
      } else {
        usage()
      }
    "streams" => {
      let sub = if args.length() > start + 2 { args[start + 2] } else { "/" }
      cmd_streams(path, sub, wanted)
    }
    "cat" =>
      if args.length() > start + 2 {
        cmd_cat(path, args[start + 2], out_path, wanted)
      } else {
        usage()
      }
    "export" =>
      if args.length() > start + 3 {
        cmd_export(path, args[start + 2], args[start + 3], wanted)
      } else {
        usage()
      }
    _ => usage()
  }
}
