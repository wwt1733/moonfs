///|
#cfg(platform="windows")
#borrow(path)
extern "C" fn open_fd(path : String, output : Int32) -> Int32 = "moonfs_open_fd"

///|
#cfg(not(platform="windows"))
#borrow(path)
extern "C" fn open_path(path : Bytes, output : Int32) -> Int32 = "moonfs_open_fd"

///|
#cfg(not(platform="windows"))
fn open_fd(path : String, output : Int32) -> Int32 {
  open_path(@utf8.encode(path) + b"\x00", output)
}

///|
extern "C" fn file_size(fd : Int32) -> Int64 = "moonfs_file_size"

///|
#borrow(data)
extern "C" fn read_exact(
  fd : Int32,
  offset : Int64,
  data : Bytes,
  count : Int32,
) -> Int32 = "moonfs_read_exact"

///|
#borrow(data)
extern "C" fn write_all(fd : Int32, data : Bytes, count : Int32) -> Int32 = "moonfs_write_all"

///|
extern "C" fn close_fd(fd : Int32) -> Int32 = "moonfs_close_fd"
