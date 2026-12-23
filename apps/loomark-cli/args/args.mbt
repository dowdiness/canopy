///|
#derive(Eq, Debug)
pub enum OutputFormat {
  Json
  Text
}

///|
#derive(Eq, Debug)
pub enum InputSource {
  File(String)
  Stdin
}

///|
#derive(Eq, Debug)
pub enum SpecSource {
  File(String)
  Stdin
  Inline(String)
}

///|
#derive(Eq, Debug)
pub enum Command {
  Help
  Version
  Read(
    input~ : InputSource,
    scopes~ : ReadOnlyArray[@ops.ScopeId],
    raw~ : Bool,
    format~ : OutputFormat,
  )
  Edit(
    input~ : InputSource,
    spec~ : SpecSource,
    dry_run~ : Bool,
    intent~ : String?,
    format~ : OutputFormat,
  )
}

///|
pub fn version_text() -> String {
  "loomark 0.1.0"
}

///|
pub fn help_text() -> String {
  let lines = [
    "loomark - headless Markdown scope reader and verified editor",
    "",
    "USAGE:",
    "  loomark read <path|-> [--scope <id>]... [--raw] [--format json|text]",
    "  loomark edit <path|-> (--spec <file|-> | -j/--json <JSON>) [--dry-run] [--intent <text>] [--format json|text]",
    "  loomark --help | --version",
    "",
    "EXIT CODES:",
    "  0  Success (JSONL or text on stdout)",
    "  1  Usage, JSON spec, or I/O error (message on stderr)",
    "  2  Semantic refusal (structured JSON on stdout)",
    "",
    "EDIT SPEC EXAMPLES:",
    "  {\"expected_hash\":\"<sha256>\",\"scope\":\"<id>\",\"content\":\"## Title\\n\\nBody\"}",
    "  {\"expected_hash\":\"<sha256>\",\"scope\":\"<id>\",\"old\":\"before\",\"new\":\"after\"}",
  ]
  lines.join("\n") + "\n"
}

///|
fn parse_format(value : String) -> Result[OutputFormat, String] {
  match value {
    "json" => Ok(Json)
    "text" => Ok(Text)
    _ => Err("invalid --format value \"\{value}\" (expected \"json\" or \"text\")")
  }
}

///|
fn parse_input_source(arg : String) -> InputSource {
  if arg == "-" {
    Stdin
  } else {
    File(arg)
  }
}

///|
fn split_flag_value(arg : String, flag : String) -> String? {
  let prefix = flag + "="
  if arg.has_prefix(prefix[:]) {
    Some(arg[prefix.length():].to_owned())
  } else {
    None
  }
}

///|
fn parse_read(args : ArrayView[String]) -> Result[Command, String] {
  let mut input : InputSource? = None
  let scopes : Array[@ops.ScopeId] = []
  let mut raw = false
  let mut format = OutputFormat::Json
  let mut i = 0
  while i < args.length() {
    let arg = args[i]
    if arg == "-h" || arg == "--help" {
      return Ok(Help)
    } else if arg == "--raw" {
      raw = true
      i += 1
    } else if arg == "--scope" {
      if i + 1 >= args.length() {
        return Err("missing value for --scope")
      }
      scopes.push(@ops.ScopeId(args[i + 1]))
      i += 2
    } else if split_flag_value(arg, "--scope") is Some(val) {
      scopes.push(@ops.ScopeId(val))
      i += 1
    } else if arg == "--format" {
      if i + 1 >= args.length() {
        return Err("missing value for --format")
      }
      match parse_format(args[i + 1]) {
        Ok(f) => format = f
        Err(msg) => return Err(msg)
      }
      i += 2
    } else if split_flag_value(arg, "--format") is Some(val) {
      match parse_format(val) {
        Ok(f) => format = f
        Err(msg) => return Err(msg)
      }
      i += 1
    } else if arg != "-" && arg.has_prefix("-"[:]) {
      return Err("unknown option for read: \{arg}")
    } else {
      match input {
        None => input = Some(parse_input_source(arg))
        Some(_) => return Err("unexpected extra positional argument: \{arg}")
      }
      i += 1
    }
  }
  guard input is Some(source) else {
    return Err("read requires a document path or '-' for stdin")
  }
  if raw && scopes.length() > 1 {
    return Err("--raw cannot be combined with multiple --scope flags")
  }
  Ok(Read(input=source, scopes=ReadOnlyArray::from_array(scopes), raw~, format~))
}

///|
fn parse_edit(args : ArrayView[String]) -> Result[Command, String] {
  let mut input : InputSource? = None
  let mut spec : SpecSource? = None
  let mut dry_run = false
  let mut intent : String? = None
  let mut format = OutputFormat::Json
  let mut i = 0
  while i < args.length() {
    let arg = args[i]
    if arg == "-h" || arg == "--help" {
      return Ok(Help)
    } else if arg == "--dry-run" {
      dry_run = true
      i += 1
    } else if arg == "--spec" {
      if i + 1 >= args.length() {
        return Err("missing value for --spec")
      }
      if spec is Some(_) {
        return Err("cannot specify both --spec and -j/--json")
      }
      let val = args[i + 1]
      spec = Some(if val == "-" { SpecSource::Stdin } else { SpecSource::File(val) })
      i += 2
    } else if split_flag_value(arg, "--spec") is Some(val) {
      if spec is Some(_) {
        return Err("cannot specify both --spec and -j/--json")
      }
      spec = Some(if val == "-" { SpecSource::Stdin } else { SpecSource::File(val) })
      i += 1
    } else if arg == "-j" || arg == "--json" {
      if i + 1 >= args.length() {
        return Err("missing value for \{arg}")
      }
      if spec is Some(_) {
        return Err("cannot specify both --spec and -j/--json")
      }
      spec = Some(SpecSource::Inline(args[i + 1]))
      i += 2
    } else if split_flag_value(arg, "--json") is Some(val) {
      if spec is Some(_) {
        return Err("cannot specify both --spec and -j/--json")
      }
      spec = Some(SpecSource::Inline(val))
      i += 1
    } else if arg == "--intent" {
      if i + 1 >= args.length() {
        return Err("missing value for --intent")
      }
      intent = Some(args[i + 1])
      i += 2
    } else if split_flag_value(arg, "--intent") is Some(val) {
      intent = Some(val)
      i += 1
    } else if arg == "--format" {
      if i + 1 >= args.length() {
        return Err("missing value for --format")
      }
      match parse_format(args[i + 1]) {
        Ok(f) => format = f
        Err(msg) => return Err(msg)
      }
      i += 2
    } else if split_flag_value(arg, "--format") is Some(val) {
      match parse_format(val) {
        Ok(f) => format = f
        Err(msg) => return Err(msg)
      }
      i += 1
    } else if arg != "-" && arg.has_prefix("-"[:]) {
      return Err("unknown option for edit: \{arg}")
    } else {
      match input {
        None => input = Some(parse_input_source(arg))
        Some(_) => return Err("unexpected extra positional argument: \{arg}")
      }
      i += 1
    }
  }
  guard input is Some(source) else {
    return Err("edit requires a document path or '-' for stdin")
  }
  guard spec is Some(edit_spec) else {
    return Err("edit requires --spec <file|-> or -j/--json <JSON>")
  }
  if source is Stdin && edit_spec is SpecSource::Stdin {
    return Err("cannot read both document and --spec from stdin ('-')")
  }
  Ok(Edit(input=source, spec=edit_spec, dry_run~, intent~, format~))
}

///|
pub fn parse_args(args : ArrayView[String]) -> Result[Command, String] {
  if args.is_empty() {
    return Ok(Help)
  }
  match args[0] {
    "-h" | "--help" | "help" => Ok(Help)
    "-V" | "--version" => Ok(Version)
    "read" => parse_read(args[1:])
    "edit" => parse_edit(args[1:])
    other => Err("unknown command \"\{other}\" (run 'loomark --help')")
  }
}
