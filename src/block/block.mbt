///|
/// 镜像访问错误。
pub suberror BlockError {
  /// 请求区间超出镜像长度。
  OutOfBounds(offset~ : Int64, need~ : Int64, size~ : Int64)
  /// 扇区大小不是 2 的幂，或不在支持范围内。
  InvalidSectorSize(size~ : Int32)
  /// 外部读取器的长度不能为负。
  InvalidSize(size~ : Int64)
  /// 宿主报告错误，或返回的字节数与请求不一致。
  ReadFailed(offset~ : Int64, need~ : Int32, reason~ : String)
}

///|
priv struct Reader {
  size : Int64
  read_at : (Int64, Int32) -> Result[Bytes, String]
}

///|
/// 只读镜像。通过 from_bytes 或 from_reader 构造，所有解析器都使用 read。
pub struct Image {
  /// 仅内存镜像包含原始数据。外部读取器在这里保留空字节。
  data : Bytes
  sector_size : Int32
  priv reader : Reader?
}

///|
fn check_sector_size(size : Int32) -> Unit raise BlockError {
  match size {
    512 | 1024 | 2048 | 4096 => ()
    _ => raise InvalidSectorSize(size~)
  }
}

///|
/// 保留原始字节，不复制。
pub fn Image::from_bytes(
  data : Bytes,
  sector_size~ : Int32 = 512,
) -> Image raise BlockError {
  check_sector_size(sector_size)
  { data, sector_size, reader: None, }
}

///|
/// 创建有固定长度的只读镜像。回调按字节偏移精确读取指定数量的字节，
/// 短读和超长返回均视为错误。使用期间由调用方保持数据源打开且内容不变。
pub fn Image::from_reader(
  size : Int64,
  read_at : (Int64, Int32) -> Result[Bytes, String],
  sector_size~ : Int32 = 512,
) -> Image raise BlockError {
  check_sector_size(sector_size)
  if size < 0L {
    raise InvalidSize(size~)
  }
  { data: b"", sector_size, reader: Some({ size, read_at, }), }
}

///|
/// 是否持有完整的内存字节。
pub fn Image::is_memory(self : Image) -> Bool {
  self.reader is None
}

///|
/// 兼容内存镜像的原始字节访问。读取器镜像始终返回空字节，不触发 I/O。
pub fn Image::data(self : Image) -> Bytes {
  self.data
}

///|
pub fn Image::sector_size(self : Image) -> Int32 {
  self.sector_size
}

///|
/// 镜像总字节数。
pub fn Image::size(self : Image) -> Int64 {
  match self.reader {
    Some(reader) => reader.size
    None => self.data.length().to_int64()
  }
}

///|
/// 按当前扇区大小可完整读取的扇区数量。
pub fn Image::sector_count(self : Image) -> Int64 {
  self.size() / self.sector_size.to_int64()
}

///|
/// 读取任意区间。
///
/// 区间必须完整落在镜像内；不做"读到多少算多少"的宽容处理，
/// 因为静默截断会让上层把残缺数据结构解析成合法数据。
pub fn Image::read(
  self : Image,
  offset : Int64,
  len : Int32,
) -> Bytes raise BlockError {
  let size = self.size()
  let need = len.to_int64()
  if offset < 0L || need < 0L || offset > size - need {
    raise OutOfBounds(offset~, need~, size~)
  }
  if len == 0 {
    return b""
  }
  if self.reader is Some(reader) {
    match (reader.read_at)(offset, len) {
      Ok(bytes) if bytes.length() == len => return bytes
      Ok(bytes) =>
        raise ReadFailed(
          offset~,
          need=len,
          reason="reader returned " + bytes.length().to_string() + " byte(s)",
        )
      Err(reason) => raise ReadFailed(offset~, need=len, reason~)
    }
  }
  let start = offset.to_int()
  @binio.slice(self.data, start, len) catch {
    _ => raise OutOfBounds(offset~, need~, size~)
  }
}

///|
/// 读取单个扇区。
pub fn Image::read_sector(self : Image, lba : Int64) -> Bytes raise BlockError {
  self.read_sectors(lba, 1L)
}

///|
/// 错误中的字节数超出 Int64 时取边界值，不能回绕成合法偏移。
fn sector_bytes(sectors : Int64, unit : Int64) -> Int64 {
  let max = 0x7FFFFFFFFFFFFFFFL
  let min = -max - 1L
  if sectors > max / unit {
    max
  } else if sectors < min / unit {
    min
  } else {
    sectors * unit
  }
}

///|
/// 连续读取多个扇区。
pub fn Image::read_sectors(
  self : Image,
  lba : Int64,
  count : Int64,
) -> Bytes raise BlockError {
  let unit = self.sector_size.to_int64()
  let offset = sector_bytes(lba, unit)
  let need = sector_bytes(count, unit)
  if need < 0L || need > 0x7FFFFFFFL || lba > 0x7FFFFFFFFFFFFFFFL / unit {
    raise OutOfBounds(offset~, need~, size=self.size())
  }
  self.read(offset, need.to_int())
}

///|
/// 把读取错误转成一行描述，供上层拼接自己的错误信息。
pub fn reason_of(err : BlockError) -> String {
  match err {
    OutOfBounds(offset~, need~, size~) =>
      "need " +
      need.to_string() +
      " byte(s) at " +
      offset.to_string() +
      ", image is " +
      size.to_string() +
      " byte(s)"
    InvalidSectorSize(size~) => "invalid sector size " + size.to_string()
    InvalidSize(size~) => "invalid image size " + size.to_string()
    ReadFailed(offset~, need~, reason~) =>
      "cannot read " +
      need.to_string() +
      " byte(s) at " +
      offset.to_string() +
      ": " +
      reason
  }
}
