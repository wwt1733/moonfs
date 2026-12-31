///|
extern "js" fn open_fd(path : String, output : Int32) -> Int32 =
  #| (path, output) => {
  #|   try { return require("node:fs").openSync(path, output ? "wx" : "r", 0o600); }
  #|   catch (e) { return e.code === "EEXIST" ? -2 : -1; }
  #| }

///|
extern "js" fn file_size(fd : Int32) -> Int64 =
  #| (fd) => {
  #|   try {
  #|     const s = require("node:fs").fstatSync(fd, { bigint: true });
  #|     return s.isFile() ? s.size : -1n;
  #|   } catch { return -1n; }
  #| }

///|
extern "js" fn read_exact(
  fd : Int32,
  offset : Int64,
  data : Bytes,
  count : Int32,
) -> Int32 =
  #| (fd, offset, data, count) => {
  #|   const fs = require("node:fs");
  #|   try {
  #|     for (let i = 0; i < count;) {
  #|       const n = fs.readSync(fd, data, i, count - i, offset + BigInt(i));
  #|       if (n <= 0) return -1;
  #|       i += n;
  #|     }
  #|     return 0;
  #|   } catch { return -1; }
  #| }

///|
extern "js" fn write_all(fd : Int32, data : Bytes, count : Int32) -> Int32 =
  #| (fd, data, count) => {
  #|   const fs = require("node:fs");
  #|   try {
  #|     for (let i = 0; i < count;) {
  #|       const n = fs.writeSync(fd, data, i, count - i);
  #|       if (n <= 0) return -1;
  #|       i += n;
  #|     }
  #|     return 0;
  #|   } catch { return -1; }
  #| }

///|
extern "js" fn close_fd(fd : Int32) -> Int32 =
  #| (fd) => {
  #|   try { require("node:fs").closeSync(fd); return 0; }
  #|   catch { return -1; }
  #| }
