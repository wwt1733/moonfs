///|
/// 读取被 NTFS 压缩层包装的数据。
///
/// NTFS 按"压缩单元"处理：一个单元通常是 `2^compression_unit` 个簇
/// （常见 16 簇 = 64 KiB）。单元内只有三种可能，必须分别处理：
///
/// 1. **整单元未分配**（runlist 里是稀疏段）——内容全是零。
///    压缩随机数据或全零数据时，NTFS 干脆不分配。
/// 2. **原样存储**——单元占用的字节数正好等于未压缩大小。
///    压缩后反而变大时 NTFS 直接存原文，这一段没有 LZNT1 头。
/// 3. **需要解压**——其余情况，对收集到的字节做 LZNT1 解压。
///
/// 第 2 种最容易被漏掉，漏掉就会把原始数据当 LZNT1 解，输出一片垃圾
/// 却不会报错——这是压缩实现里最隐蔽的 bug。
pub fn read_compressed(
  img : @block.Image,
  vol : Volume,
  attr : Attribute,
  runs : Array[Run],
) -> Bytes raise NtfsError {
  check_run_order(runs)
  read_nonresident(
    img,
    vol,
    { ..attr, runs, },
    0L,
    attr.data_size,
    compressed=true,
  )
}

///|
/// 直接定位首个压缩单元。首尾按逻辑字节范围裁剪，稀疏部分保持为零。
fn decompress_range(
  img : @block.Image,
  vol : Volume,
  attr : Attribute,
  offset : Int64,
  total : Int64,
) -> Bytes raise NtfsError {
  if attr.compression_unit < 0 || attr.compression_unit > 30 {
    raise Corrupt(reason="invalid compression unit")
  }
  let unit_clusters = if attr.compression_unit <= 0 {
    1L
  } else {
    1L << attr.compression_unit
  }
  let cluster = vol.cluster_size.to_int64()
  let unit_bytes = unit_clusters * cluster
  if unit_bytes > 0x7FFFFFFFL || unit_bytes <= 0L {
    raise Corrupt(reason="invalid compression unit size")
  }
  let out = FixedArray::make(total.to_int(), Byte::default())
  let mut copied = 0L
  while copied < total {
    let position = offset + copied
    let start_vcn = position / unit_bytes * unit_clusters
    let skip = position % unit_bytes
    let count = Int64::min(total - copied, unit_bytes - skip)
    let collected = collect_unit(
      img,
      vol.base_offset,
      cluster,
      attr.runs,
      start_vcn,
      start_vcn + unit_clusters,
    )
    if !collected.is_empty() {
      let packed = Bytes::from_array(collected)
      let raw = if packed.length().to_int64() == unit_bytes {
        packed
      } else {
        decompress_to(packed, unit_bytes.to_int()) catch {
          err =>
            raise Corrupt(
              reason="cannot decompress the unit at VCN " +
                start_vcn.to_string() +
                ": " +
                describe_error(err),
            )
        }
      }
      // LZNT1 末尾可省略全零块。保留请求窗口与解压数据相交的部分。
      let available = Int64::min(count, raw.length().to_int64() - skip)
      if available > 0L {
        out.blit_from_bytes(
          copied.to_int(),
          raw,
          skip.to_int(),
          available.to_int(),
        )
      }
    }
    copied = copied + count
  }
  Bytes::from_array(out)
}

///|
/// 收集一个压缩单元内所有**实际分配**的字节，按 VCN 顺序拼接。
///
/// 稀疏段被跳过：它的语义是"这部分没有数据"，不是"这部分是零"，两者
/// 的区别在于拼接后是否参与 LZNT1 解压。
fn collect_unit(
  img : @block.Image,
  base_offset : Int64,
  cluster_size : Int64,
  runs : Array[Run],
  start_vcn : Int64,
  end_vcn : Int64,
) -> Array[Byte] raise NtfsError {
  let out : Array[Byte] = []
  for index in first_run(runs, start_vcn)..<runs.length() {
    let run = runs[index]
    if run.vcn >= end_vcn {
      break
    }
    let run_end = run.vcn + run.clusters
    if run.sparse {
      continue
    }
    let from = if run.vcn > start_vcn { run.vcn } else { start_vcn }
    let to = if run_end < end_vcn { run_end } else { end_vcn }
    let count = to - from
    let at = physical_offset(base_offset, run, from, cluster_size, 0L)
    let bytes = img.read(at, (count * cluster_size).to_int()) catch {
      err =>
        raise Io(reason="cannot read compressed unit: " + @block.reason_of(err))
    }
    for i in 0..<bytes.length() {
      out.push(bytes.at(i))
    }
  }
  out
}
