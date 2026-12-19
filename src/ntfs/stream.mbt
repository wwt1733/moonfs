///|
/// 读取一个属性的全部内容。
///
/// 常驻属性直接返回内嵌值；非常驻走 runlist；被压缩的交给压缩层；
/// 被 EFS 加密的明确报错而不是返回密文——返回密文会让调用方以为
/// "读到了内容"，而实际拿到的是不可解释的字节。
pub fn read_attribute_data(
  img : @block.Image,
  vol : Volume,
  attr : Attribute,
  path : String,
) -> Bytes raise NtfsError {
  read_attribute_prefix(img, vol, attr, path, attr.data_size)
}

///|
fn read_attribute_prefix(
  img : @block.Image,
  vol : Volume,
  attr : Attribute,
  path : String,
  limit : Int64,
) -> Bytes raise NtfsError {
  if attr.is_encrypted() {
    raise Encrypted(path~)
  }
  if limit < 0L || attr.data_size < 0L {
    raise Corrupt(reason="negative attribute size or read limit")
  }
  let count = if limit < attr.data_size { limit } else { attr.data_size }
  if !attr.non_resident {
    if count >= attr.value.length().to_int64() {
      return attr.value
    }
    return attr.value[:count.to_int()].to_owned()
  }
  read_nonresident(img, vol, attr, count, compressed=attr.is_compressed())
}

///|
/// FileSize 是文件长度，ValidDataLength 是最后一个已初始化字节之后的位置。
/// 统一在此处理默认流、命名流、压缩流的零尾部，不读取后续未初始化的簇。
fn read_nonresident(
  img : @block.Image,
  vol : Volume,
  attr : Attribute,
  count : Int64,
  compressed~ : Bool,
) -> Bytes raise NtfsError {
  if count < 0L || count > 0x7FFFFFFFL || attr.initialized_size < 0L {
    raise Corrupt(reason="invalid stream length or in-memory read too large")
  }
  let valid = if attr.initialized_size < count {
    attr.initialized_size
  } else {
    count
  }
  if valid == 0L {
    return Bytes::make(count.to_int(), Byte::default())
  }
  let data = if compressed {
    decompress_prefix(img, vol, attr, valid)
  } else {
    read_from_runs(img, vol.base_offset, vol.cluster_size, attr.runs, 0L, valid)
  }
  if valid == count {
    data
  } else {
    data + Bytes::make((count - valid).to_int(), Byte::default())
  }
}

///|
/// 一个文件/目录的概要信息。
///
/// 逻辑大小与占用大小分开给出：压缩文件的逻辑大小可能远大于实际占用，
/// 只显示其中一个都会误导用户。
pub(all) struct FileInfo {
  number : Int64
  logical_size : Int64
  allocated_size : Int64
  compressed : Bool
  encrypted : Bool
  sparse : Bool
  is_directory : Bool
}

///|
/// 读取某条记录的概要信息。
pub fn stat_record(
  img : @block.Image,
  vol : Volume,
  mft : Mft,
  number : Int64,
) -> FileInfo raise NtfsError {
  let (header, attrs) = load_record(img, vol, mft, number)
  match find_named_attribute(attrs, ATTR_DATA, "") {
    Some(attr) => {
      // 物理占用按 runlist 里非稀疏簇的合计算，而不是读属性头 0x28。
      //
      // 压缩属性的 0x28 存的是「按压缩单元向上取整后的虚拟分配」：一个
      // 204847 字节、压缩率 7:1 的文件，0x28 写 262144（64 簇），而它
      // 实际只占 7 簇 = 28672 字节——`compact` 报的正是后者。照 0x28 显示
      // 会让压缩文件看起来比原文还占地方，与事实相反。
      let allocated = if attr.non_resident {
        allocated_clusters(runlist_of(attr)) * vol.cluster_size.to_int64()
      } else {
        attr.allocated_size
      }
      {
        number,
        logical_size: attr.data_size,
        allocated_size: allocated,
        compressed: attr.is_compressed(),
        encrypted: attr.is_encrypted(),
        sparse: attr.is_sparse(),
        is_directory: header.is_directory(),
      }
    }
    None =>
      {
        number,
        logical_size: 0L,
        allocated_size: 0L,
        compressed: false,
        encrypted: false,
        sparse: false,
        is_directory: header.is_directory(),
      }
  }
}

///|
/// 按 MFT 记录号读取文件内容。
///
/// 目录返回空字节：目录没有默认 `$DATA`，这不是错误。
pub fn read_file(
  img : @block.Image,
  vol : Volume,
  mft : Mft,
  number : Int64,
) -> Bytes raise NtfsError {
  let attrs = load_attributes(img, vol, mft, number)
  read_default(img, vol, attrs, number, 0x7FFFFFFFFFFFFFFFL).0
}

///|
/// 按逻辑文件读取前缀并报告原始大小。目录只能通过目录接口访问。
pub fn read_file_prefix(
  img : @block.Image,
  vol : Volume,
  mft : Mft,
  number : Int64,
  limit : Int64,
) -> (Bytes, Int64) raise NtfsError {
  let (header, attrs) = load_record(img, vol, mft, number)
  if header.is_directory() {
    raise WrongType(
      reason="MFT record " + number.to_string() + " is a directory",
    )
  }
  read_default(img, vol, attrs, number, limit)
}

///|
fn read_default(
  img : @block.Image,
  vol : Volume,
  attrs : Array[Attribute],
  number : Int64,
  limit : Int64,
) -> (Bytes, Int64) raise NtfsError {
  let label = "MFT record " + number.to_string()
  match find_named_attribute(attrs, ATTR_DATA, "") {
    Some(attr) =>
      (read_attribute_prefix(img, vol, attr, label, limit), attr.data_size)
    None =>
      match find_attribute(attrs, ATTR_REPARSE_POINT) {
        Some(rp_attr) => {
          let value = read_attribute_data(img, vol, rp_attr, label)
          let rp = parse_reparse_point(value)
          raise Reparse(kind=rp.kind, target=rp.print_name)
        }
        None => (b"", 0L)
      }
  }
}

///|
/// 一个命名数据流（ADS）的概要。
///
/// Windows 上 `echo hi > a.txt:hidden` 就是在 `a.txt` 上建了一个叫
/// `hidden` 的流。它和默认流平级，都是 `$DATA` 属性，只是带名字——
/// 所以"读文件"如果只取默认流，就会漏掉这些字节，而且不报错。
pub(all) struct StreamInfo {
  name : String
  size : Int64
  allocated : Int64
  compressed : Bool
  encrypted : Bool
  sparse : Bool
}

///|
/// 列出一个文件的命名数据流。默认流（名字为空）不在其中。
pub fn list_streams(
  img : @block.Image,
  vol : Volume,
  mft : Mft,
  number : Int64,
) -> Array[StreamInfo] raise NtfsError {
  let attrs = load_attributes(img, vol, mft, number)
  let out : Array[StreamInfo] = []
  for attr in attrs {
    if attr.type_code == ATTR_DATA && attr.name != "" {
      let allocated = if attr.non_resident {
        allocated_clusters(runlist_of(attr)) * vol.cluster_size.to_int64()
      } else {
        attr.allocated_size
      }
      out.push({
        name: attr.name,
        size: attr.data_size,
        allocated,
        compressed: attr.is_compressed(),
        encrypted: attr.is_encrypted(),
        sparse: attr.is_sparse(),
      })
    }
  }
  out
}

///|
/// 读取一个命名数据流的内容。
pub fn read_named_stream(
  img : @block.Image,
  vol : Volume,
  mft : Mft,
  number : Int64,
  name : String,
) -> Bytes raise NtfsError {
  let label = "MFT record " + number.to_string() + " stream " + name
  let attrs = load_attributes(img, vol, mft, number)
  match find_named_attribute(attrs, ATTR_DATA, name) {
    Some(attr) => read_attribute_data(img, vol, attr, label)
    None => raise NotFound(name~)
  }
}
