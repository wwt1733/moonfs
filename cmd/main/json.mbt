// 元数据命令成功时只写一个文档。错误仍沿用非零退出码和 stderr。

///|
fn partitions_json(scan : @vfs.Scan) -> Json {
  Json::array(
    scan.partitions.map(fn(part) {
      {
        "index": @json.to_json(part.index),
        "scheme": @json.to_json(scheme_name(part)),
        "start_lba": @presentation.number(part.start_lba),
        "sector_count": @presentation.number(part.sector_count),
        "mbr_type": if part.scheme is Mbr {
          @presentation.number(part.mbr_type)
        } else {
          Json::null()
        },
        "bootable": if part.scheme is Mbr {
          @json.to_json(part.bootable)
        } else {
          Json::null()
        },
        "type_guid": if part.scheme is Gpt {
          @json.to_json(part.type_guid)
        } else {
          Json::null()
        },
        "name": @json.to_json(part.name),
      }
    }),
  )
}

///|
fn info_json(path : String, img : @block.Image, scan : @vfs.Scan) -> Json {
  let volumes : Array[Json] = []
  for i, vol in scan.volumes {
    volumes.push({
      "index": @json.to_json(i),
      "fs": @json.to_json(vol.kind()),
      "size": @presentation.number(vol.size_bytes()),
      "partition": match scan.partition_index(vol) {
        Some(index) => @json.to_json(index)
        None => Json::null()
      },
      "start_lba": @presentation.number(vol.start_lba),
      "label": @json.to_json(vol.describe()),
      "note": @json.to_json(vol.notes()),
    })
  }
  {
    "image": @json.to_json(path),
    "size": @presentation.number(img.size()),
    "sector_size": @json.to_json(img.sector_size()),
    "sector_count": @presentation.number(img.sector_count()),
    "partitions": partitions_json(scan),
    "volumes": Json::array(volumes),
    "warnings": @json.to_json(scan.issues.map(@vfs.describe_error)),
  }
}

///|
fn stream_json(stream : @vfs.Stream) -> Json {
  {
    "name": @json.to_json(stream.name),
    "size": @presentation.number(stream.size),
    "allocated": @presentation.number(stream.allocated),
    "compressed": @json.to_json(stream.compressed),
    "sparse": @json.to_json(stream.sparse),
    "encrypted": @json.to_json(stream.encrypted),
  }
}

///|
fn volume_json(cmd : Command, vol : @vfs.Volume) -> Json raise @vfs.VfsError {
  let volume = @json.to_json(cmd.volume)
  let path = @json.to_json(cmd.path)
  match cmd.action {
    "ls" => {
      let entries = vol
        .list_with_status(cmd.path)
        .map(fn(item) { @presentation.entry_json(item.entry, issue=item.issue) })
      { "volume": volume, "path": path, "entries": Json::array(entries) }
    }
    "stat" => {
      let entry = @presentation.entry_json(vol.stat(cmd.path))
      { "volume": volume, "path": path, "entry": entry }
    }
    "streams" => {
      let streams = vol.streams(cmd.path).map(stream_json)
      { "volume": volume, "path": path, "streams": Json::array(streams) }
    }
    _ => exit_error("unsupported JSON command: " + cmd.action)
  }
}
