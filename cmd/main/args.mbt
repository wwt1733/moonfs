///|
priv struct Command {
  action : String
  json : Bool
  image : String
  path : String
  volume : Int32
  output : String?
}

///|
#cfg(target="js")
fn cli_args() -> Array[String] {
  @env.args()[2:].to_owned()
}

///|
#cfg(not(target="js"))
fn cli_args() -> Array[String] {
  @env.args()[1:].to_owned()
}

///|
/// 在乘加前判断范围，防止 4294967296 回绕成卷 0。
fn parse_index(text : String) -> Int32? {
  if text.is_empty() {
    return None
  }
  let mut value = 0
  for c in text {
    if c < '0' || c > '9' {
      return None
    }
    let digit = c.to_int() - 48
    if value > (0x7FFFFFFF - digit) / 10 {
      return None
    }
    value = value * 10 + digit
  }
  Some(value)
}

///|
fn parse_command(args : Array[String]) -> Result[Command, String] {
  let rest : Array[String] = []
  let mut volume : Int32? = None
  let mut output : String? = None
  let mut json = false
  let mut i = 0
  while i < args.length() {
    let arg = args[i]
    i += 1
    if arg == "--" {
      for v in args[i:] {
        rest.push(v)
      }
      break
    }
    if arg == "--json" {
      if json {
        return Err("duplicate --json")
      }
      json = true
    } else if arg == "--volume" || arg == "--out" {
      guard args.get(i) is Some(value) else {
        return Err(arg + " expects a value")
      }
      if value.is_empty() || value.has_prefix("--") {
        return Err(arg + " expects a value")
      }
      if arg == "--volume" {
        if volume is Some(_) {
          return Err("duplicate --volume")
        }
        volume = parse_index(value)
        if volume is None {
          return Err("invalid volume number: " + value)
        }
      } else {
        if output is Some(_) {
          return Err("duplicate --out")
        }
        output = Some(value)
      }
      i += 1
    } else if arg.has_prefix("--") {
      return Err("unknown option: " + arg)
    } else {
      rest.push(arg)
    }
  }
  guard rest.get(0) is Some(action) else { return Err("missing command") }
  let count = rest.length()
  let valid = match action {
    "info" | "partitions" => {
      if volume is Some(_) {
        return Err(
          action + " describes the whole image and does not accept --volume",
        )
      }
      count == 2
    }
    "ls" | "streams" => count == 2 || count == 3
    "stat" | "cat" => count == 3
    "export" => count == 4
    _ => return Err("unknown command: " + action)
  }
  if !valid {
    return Err("wrong number of arguments for " + action)
  }
  if output is Some(_) && action != "cat" {
    return Err("--out is only valid for cat")
  }
  if json && (action == "cat" || action == "export") {
    return Err("--json is not supported for " + action)
  }
  Ok({
    action,
    json,
    image: rest[1],
    path: rest.get(2).unwrap_or("/"),
    volume: volume.unwrap_or(0),
    output: if action == "export" {
      Some(rest[3])
    } else {
      output
    },
  })
}
