// wasm-gc 后端的浏览器入口。
//
// 和 js 入口的区别只有一个：字节怎么进来。wasm-gc 里 `Bytes` 是 GC 堆
// 上的数组，JavaScript 无法直接构造，所以约定用 **base64 字符串**过边界
// （`String` 在 `use-js-builtin-string` 下就是 JS 的 String，零拷贝）。
// 解出来的字节交给 `@core`，与 js 入口是同一份实现。
//
// 页面侧（`tools/wasm_loader.js`）负责编码与实例化：
//
//     const bytes = await fetch(url).then(r => r.arrayBuffer());
//     const b64 = btoa(String.fromCharCode(...new Uint8Array(bytes)));
//     instance.exports.describe_b64(b64);
//
// 分块编码的细节见 loader——`String.fromCharCode(...)` 一次性展开大数组
// 会爆栈。

///|
/// base64 失败时不再往下传空字节：一张空镜像会得到"镜像不合法"这种
/// 误导性的错误，掩盖真正的原因。
fn decode_image(b64 : String) -> Bytes? {
  Some(@base64.decode(b64) catch { _ => return None })
}

///|
fn bad_b64() -> String {
  "{\"ok\":false,\"error\":\"镜像数据不是合法的 base64\"}"
}

///|
#export_name("describe_b64")
pub fn describe_b64(b64 : String) -> String {
  match decode_image(b64) {
    None => bad_b64()
    Some(data) => @core.describe(data)
  }
}

///|
#export_name("list_b64")
pub fn list_b64(b64 : String, volume : Int32, path : String) -> String {
  match decode_image(b64) {
    None => bad_b64()
    Some(data) => @core.list(data, volume, path)
  }
}

///|
#export_name("read_b64")
pub fn read_b64(
  b64 : String,
  volume : Int32,
  path : String,
  max : Int32,
) -> String {
  match decode_image(b64) {
    None => bad_b64()
    Some(data) => @core.read(data, volume, path, max)
  }
}
