///|
fn segments(path : String) -> Array[String] {
  let out : Array[String] = []
  for seg in path.split("/") {
    let s = seg.to_owned()
    if s != "" && s != "." {
      out.push(s)
    }
  }
  out
}

///|
fn last_segment(path : String) -> String {
  let segs = segments(path)
  if segs.is_empty() {
    "/"
  } else {
    segs[segs.length() - 1]
  }
}
