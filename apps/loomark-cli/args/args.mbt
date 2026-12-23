///|
#derive(Eq, Debug)
pub(all) suberror CliError {
  CliError(String)
}

///|
#derive(Eq, Debug)
pub(all) enum RenderFormat {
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
pub enum ReadRequest {
  Outline(input~ : InputSource, format~ : RenderFormat)
  Scopes(
    input~ : InputSource,
    scopes~ : ReadOnlyArray[@ops.ScopeId],
    format~ : RenderFormat,
  )
  Raw(input~ : InputSource, scope~ : @ops.ScopeId)
}

///|
#derive(Eq, Debug)
pub enum Command {
  Help
  Version
  Read(ReadRequest)
  Edit(
    input~ : InputSource,
    spec~ : SpecSource,
    dry_run~ : Bool,
    format~ : RenderFormat,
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
    "  loomark read <path|-> [--scope <id>]... [--raw | --format json|text]",
    "  loomark edit <path|-> (--spec <file|-> | -j/--json <JSON>) [--dry-run] [--format json|text]",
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
fn parse_format(value : StringView) -> RenderFormat raise CliError {
  match value {
    "json" => Json
    "text" => Text
    _ =>
      raise CliError(
        "invalid --format value \"\{value}\" (expected \"json\" or \"text\")",
      )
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
fn parse_spec_file(val : StringView) -> SpecSource {
  if val == "-" {
    SpecSource::Stdin
  } else {
    SpecSource::File(val.to_owned())
  }
}

///|
priv enum ReadFormatChoice {
  Rendered(RenderFormat)
  RawMode
}

///|
fn set_read_format(
  current : ReadFormatChoice?,
  next : ReadFormatChoice,
) -> ReadFormatChoice? raise CliError {
  match current {
    None => Some(next)
    Some(_) => raise CliError("cannot combine --raw and --format")
  }
}

///|
fn set_spec(
  current : SpecSource?,
  next : SpecSource,
) -> SpecSource? raise CliError {
  match current {
    None => Some(next)
    Some(_) => raise CliError("cannot specify both --spec and -j/--json")
  }
}

///|
fn parse_read(args : ArrayView[String]) -> Command raise CliError {
  let mut input : InputSource? = None
  let scopes : Array[@ops.ScopeId] = []
  let mut format : ReadFormatChoice? = None
  for rest = args {
    match rest {
      [] => break
      ["-h" | "--help", ..] => return Help
      ["--raw", .. next] => {
        format = set_read_format(format, RawMode)
        continue next
      }
      ["--scope", val, .. next] => {
        scopes.push(@ops.ScopeId(val))
        continue next
      }
      ["--scope"] => raise CliError("missing value for --scope")
      ["--format", val, .. next] => {
        format = set_read_format(format, Rendered(parse_format(val[:])))
        continue next
      }
      ["--format"] => raise CliError("missing value for --format")
      [arg, .. next] => {
        match arg[:] {
          [.. "--scope=", .. val] => scopes.push(@ops.ScopeId(val.to_owned()))
          [.. "--format=", .. val] =>
            format = set_read_format(format, Rendered(parse_format(val)))
          [.. "-", ..] if arg != "-" =>
            raise CliError("unknown option for read: \{arg}")
          _ =>
            match input {
              None => input = Some(parse_input_source(arg))
              Some(_) =>
                raise CliError("unexpected extra positional argument: \{arg}")
            }
        }
        continue next
      }
    }
  }
  guard input is Some(source) else {
    raise CliError("read requires a document path or '-' for stdin")
  }
  match format.unwrap_or(Rendered(Json)) {
    RawMode =>
      match scopes {
        [] => Read(Raw(input=source, scope=@ops.ScopeId("doc")))
        [single] => Read(Raw(input=source, scope=single))
        _ =>
          raise CliError("--raw cannot be combined with multiple --scope flags")
      }
    Rendered(render_format) =>
      if scopes.is_empty() {
        Read(Outline(input=source, format=render_format))
      } else {
        Read(
          Scopes(
            input=source,
            scopes=ReadOnlyArray::from_array(scopes),
            format=render_format,
          ),
        )
      }
  }
}

///|
fn parse_edit(args : ArrayView[String]) -> Command raise CliError {
  let mut input : InputSource? = None
  let mut spec : SpecSource? = None
  let mut dry_run = false
  let mut format = RenderFormat::Json
  for rest = args {
    match rest {
      [] => break
      ["-h" | "--help", ..] => return Help
      ["--dry-run", .. next] => {
        dry_run = true
        continue next
      }
      ["--spec", val, .. next] => {
        spec = set_spec(spec, parse_spec_file(val[:]))
        continue next
      }
      ["--spec"] => raise CliError("missing value for --spec")
      ["-j" | "--json", val, .. next] => {
        spec = set_spec(spec, SpecSource::Inline(val))
        continue next
      }
      ["-j" | "--json"] => raise CliError("missing value for -j/--json")
      ["--format", val, .. next] => {
        format = parse_format(val[:])
        continue next
      }
      ["--format"] => raise CliError("missing value for --format")
      [arg, .. next] => {
        match arg[:] {
          [.. "--spec=", .. val] => spec = set_spec(spec, parse_spec_file(val))
          [.. "--json=", .. val] =>
            spec = set_spec(spec, SpecSource::Inline(val.to_owned()))
          [.. "--format=", .. val] => format = parse_format(val)
          [.. "-", ..] if arg != "-" =>
            raise CliError("unknown option for edit: \{arg}")
          _ =>
            match input {
              None => input = Some(parse_input_source(arg))
              Some(_) =>
                raise CliError("unexpected extra positional argument: \{arg}")
            }
        }
        continue next
      }
    }
  }
  guard input is Some(source) else {
    raise CliError("edit requires a document path or '-' for stdin")
  }
  guard spec is Some(edit_spec) else {
    raise CliError("edit requires --spec <file|-> or -j/--json <JSON>")
  }
  if source is Stdin && edit_spec is SpecSource::Stdin {
    raise CliError("cannot read both document and --spec from stdin ('-')")
  }
  Edit(input=source, spec=edit_spec, dry_run~, format~)
}

///|
pub fn parse_args(args : ArrayView[String]) -> Command raise CliError {
  match args {
    [] | ["-h" | "--help" | "help", ..] => Help
    ["-V" | "--version", ..] => Version
    ["read", .. rest] => parse_read(rest)
    ["edit", .. rest] => parse_edit(rest)
    [other, ..] =>
      raise CliError("unknown command \"\{other}\" (run 'loomark --help')")
  }
}
