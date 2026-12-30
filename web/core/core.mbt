// JS 与 Wasm GC 入口共用的浏览器 API。解码后的镜像字节由调用方管理。
// 不接触 DOM 或宿主文件，卷探测与读操作均复用 CLI 所用的 VFS。

///|
/// 探测镜像：裸卷优先，否则读分区表逐个试。返回卷列表与每个卷的根目录。
pub fn describe(data : Bytes) -> String {
  let img = @block.Image::from_bytes(data) catch {
    _ =>
      return err_json(
        "无法把这个文件当成磁盘镜像：长度或扇区大小不合法",
      )
  }
  let scan = @vfs.scan(img)
  if scan.volumes.is_empty() {
    if scan.issues.get(0) is Some(err) {
      return err_json(@vfs.describe_error(err))
    }
    return err_json(
      "没有找到 NTFS 或 ext4 卷。支持裸卷与 MBR / GPT 分区表镜像。",
    )
  }
  let volumes : Array[Json] = []
  for i, vol in scan.volumes {
    let mut root_error = ""
    let root = entries_json(vol, "/") catch {
      err => {
        root_error = @vfs.describe_error(err)
        if scan.volumes.length() == 1 {
          return err_json(root_error)
        }
        Json::null()
      }
    }
    volumes.push({
      "i": @json.to_json(i),
      "start": @presentation.number(vol.start_lba),
      "partition": match scan.partition_index(vol) {
        Some(index) => @json.to_json(index)
        None => Json::null()
      },
      "fs": @json.to_json(vol.kind()),
      "label": @json.to_json(vol.describe()),
      "note": @json.to_json(vol.notes()),
      "root": root,
      "root_error": @json.to_json(root_error),
    })
  }
  let warnings = scan.issues.map(fn(err) { @vfs.describe_error(err) })
  let result : Json = {
    "ok": true,
    "size": @presentation.number(img.size()),
    "volumes": Json::array(volumes),
    "warnings": @json.to_json(warnings),
  }
  result.stringify()
}

///|
/// 列出某个目录。解析失败必须区别于空目录。
pub fn list(data : Bytes, volume : Int32, path : String) -> String {
  let img = @block.Image::from_bytes(data) catch {
    _ => return err_json("镜像不合法")
  }
  let vol = @vfs.scan(img).volume(volume) catch {
    err => return err_json(@vfs.describe_error(err))
  }
  let entries = entries_json(vol, path) catch {
    err => return err_json(@vfs.describe_error(err))
  }
  let result : Json = {
    "ok": true,
    "path": @json.to_json(path),
    "entries": entries,
  }
  result.stringify()
}

///|
/// 单独读取属性，文件内容不可预览时仍能查看元数据。
pub fn stat(data : Bytes, volume : Int32, path : String) -> String {
  let img = @block.Image::from_bytes(data) catch {
    _ => return err_json("镜像不合法")
  }
  let entry = @vfs.scan(img).volume(volume).stat(path) catch {
      err => return err_json(@vfs.describe_error(err))
    }
  let result : Json = {
    "ok": true,
    "path": @json.to_json(path),
    "entry": @presentation.entry_json(entry),
  }
  result.stringify()
}

///|
/// 预览文件前缀。文件逻辑大小来自元数据，仅读取预览所需的块或压缩单元。
pub fn read(data : Bytes, volume : Int32, path : String, max : Int32) -> String {
  let img = @block.Image::from_bytes(data) catch {
    _ => return err_json("镜像不合法")
  }
  let vol = @vfs.scan(img).volume(volume) catch {
    err => return err_json(@vfs.describe_error(err))
  }
  let cap = if max <= 0 { 4096 } else if max > 65536 { 65536 } else { max }
  let (head, total) = vol.read_prefix(path, cap.to_int64()) catch {
    err => return err_json(@vfs.describe_error(err))
  }
  let (kind, payload) = match preview_text(head) {
    Some(text) => ("text", text)
    None => ("binary", hex(head))
  }
  let result : Json = {
    "ok": true,
    "size": @presentation.number(total),
    "shown": @json.to_json(head.length()),
    "kind": @json.to_json(kind),
    "data": @json.to_json(payload),
  }
  result.stringify()
}

///|
fn entries_json(vol : @vfs.Volume, path : String) -> Json raise @vfs.VfsError {
  let out : Array[Json] = []
  for item in vol.list_with_status(path) {
    let entry = item.entry
    out.push({
      "n": @json.to_json(entry.name),
      "s": @presentation.number(entry.size),
      "d": @json.to_json(entry.directory),
      "issue": match item.issue {
        Some(err) => @json.to_json(@vfs.describe_error(err))
        None => Json::null()
      },
    })
  }
  Json::array(out)
}

///|
fn err_json(msg : String) -> String {
  let result : Json = { "ok": false, "error": @json.to_json(msg) }
  result.stringify()
}

///|
/// 无效 UTF-8（含截在多字节字符中间的预览）回退到十六进制，保留原字节。
fn preview_text(data : Bytes) -> String? {
  let mut bad = 0
  for b in data {
    let v = b.to_int()
    if v == 0 {
      return None
    }
    if v < 0x09 || (v > 0x0D && v < 0x20) {
      bad += 1
    }
  }
  if bad * 20 > data.length() {
    return None
  }
  Some(@utf8.decode(data) catch { _ => return None })
}

///|
fn hex(data : Bytes) -> String {
  let buf = StringBuilder()
  for b in data {
    buf.write_string(b.to_hex())
  }
  buf.to_string()
}
