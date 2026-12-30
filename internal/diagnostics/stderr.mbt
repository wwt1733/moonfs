// 仅供 CLI 和遍历示例使用。rc3 的 wasm-gc 把 eprintln 转发到 stdout，
// 改用 moonrun 提供的 WASI fd_write。其他目标使用标准库的 stderr。

///|
#cfg(not(target="wasm-gc"))
pub fn write_line(message : String) -> Unit {
  eprintln(message)
}

///|
#cfg(target="wasm-gc")
fn fd_write(fd : Int32, iov : Int32, count : Int32, written : Int32) -> Int32 = "wasi_snapshot_preview1" "fd_write"

///|
#cfg(target="wasm-gc")
extern "wasm" fn reserve_page() -> Int32 =
  #| (func (result i32) (memory.grow (i32.const 1)))

///|
#cfg(target="wasm-gc")
extern "wasm" fn store_word(at : Int32, value : Int32) -> Unit =
  #| (func (param i32 i32) (i32.store (local.get 0) (local.get 1)))

///|
#cfg(target="wasm-gc")
extern "wasm" fn load_word(at : Int32) -> Int32 =
  #| (func (param i32) (result i32) (i32.load (local.get 0)))

///|
#cfg(target="wasm-gc")
extern "wasm" fn store_byte(at : Int32, value : Int32) -> Unit =
  #| (func (param i32 i32) (i32.store8 (local.get 0) (local.get 1)))

///|
#cfg(target="wasm-gc")
// Wasm GC 对象不能直接作为 WASI 指针。仅使用新分配的一页，不占用编译器的数据段。
let page : Int32 = reserve_page()

///|
#cfg(target="wasm-gc")
pub fn write_line(message : String) -> Unit {
  if page < 0 {
    return
  }
  // [0..8) 为 iovec， [8..12) 为实际写入长度，余下空间放 UTF-8 数据。
  let base = page * 65536
  let data = base + 12
  let bytes = @utf8.encode(message + "\n")
  let mut pos = 0
  while pos < bytes.length() {
    let length = (bytes.length() - pos).min(65536 - 12)
    for i in 0..<length {
      store_byte(data + i, bytes[pos + i].to_int())
    }
    let mut sent = 0
    while sent < length {
      store_word(base, data + sent)
      store_word(base + 4, length - sent)
      if fd_write(2, base, 1, base + 8) != 0 {
        return
      }
      let n = load_word(base + 8)
      if n <= 0 || n > length - sent {
        return
      }
      sent += n
    }
    pos += length
  }
}
