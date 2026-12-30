// js 后端的浏览器入口。
//
// 只做"把函数挂到 globalThis 上"这一件事，实现全在 `@core`。这样
// `web/wasm`（wasm-gc 后端）能复用同一份逻辑，两个入口的行为不会分叉。

///|
/// 把函数挂到 `globalThis` 上，页面直接调用。
extern "js" fn expose_describe(f : (Bytes) -> String) -> Unit = "(f) => { globalThis.moonfsDescribe = f }"

///|
extern "js" fn expose_list(f : (Bytes, Int32, String) -> String) -> Unit = "(f) => { globalThis.moonfsList = f }"

///|
extern "js" fn expose_read(f : (Bytes, Int32, String, Int32) -> String) -> Unit = "(f) => { globalThis.moonfsRead = f }"

///|
extern "js" fn expose_stat(f : (Bytes, Int32, String) -> String) -> Unit = "(f) => { globalThis.moonfsStat = f }"

///|
fn main {
  expose_stat(@core.stat)
  expose_describe(@core.describe)
  expose_list(@core.list)
  expose_read(@core.read)
}
