// 浏览器侧三个出口的公共实现。
//
// 单独拆出来是因为要同时服务两个入口：`web/api` 编译到 js（用
// `extern "js"` 把函数挂到 `globalThis`），`web/wasm` 编译到 wasm-gc
// （用 `link.wasm-gc.exports` 导出）。两者的差别只在"字节怎么进来"：
// js 直接给 `Uint8Array`，wasm-gc 只能给字符串，所以在那一侧先 base64
// 解码再调到这里。
//
// 这里不碰 DOM，也不读文件：进来的是字节，出去的是 JSON。保持无状态
// ——每次调用都从字节重新解析，页面因此不会和解析器持有的中间状态分叉。
// 卷探测与目录/内容读取全部走 `@vfs`，和 CLI、examples/walk 同一条路径。

// ---------------------------------------------------------------------------
// 出口
// ---------------------------------------------------------------------------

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
      "start": Json::number(vol.start_lba.to_double()),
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
    "size": Json::number(img.size().to_double()),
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
    "size": Json::number(total.to_double()),
    "shown": @json.to_json(head.length()),
    "kind": @json.to_json(kind),
    "data": @json.to_json(payload),
  }
  result.stringify()
}

///|
fn entries_json(vol : @vfs.Volume, path : String) -> Json raise @vfs.VfsError {
  let out : Array[Json] = []
  for entry in vol.list(path) {
    out.push({
      "n": @json.to_json(entry.name),
      "s": Json::number(entry.size.to_double()),
      "d": @json.to_json(entry.directory),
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
