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
  Login(server~ : @account.ServerAddress)
  Logout
  Whoami
}

///|
fn extract_mod_version(mod_source : String) -> String? {
  for line in mod_source.split("\n") {
    match line.trim(chars=" \t\r"[:]) {
      [.. "version", .. rest] =>
        match rest.trim_start(chars=" \t"[:]) {
          ['=', .. after_eq] =>
            match after_eq.trim(chars=" \t"[:]) {
              ['"', .. inner, '"'] =>
                if !inner.is_empty() {
                  return Some(inner.to_owned())
                }
              _ => ()
            }
          _ => ()
        }
      _ => ()
    }
  }
  None
}

///|
let cli_version : String = match extract_mod_version(embedded_moon_mod) {
  Some(v) => v
  None => abort("apps/loomark-cli/moon.mod is missing a valid version field")
}

///|
pub fn version_text() -> String {
  "loomark \{cli_version}"
}

///|
pub fn help_text() -> String {
  embedded_help_md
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
fn parse_scope_id(value : StringView) -> @ops.ScopeId raise CliError {
  match @ops.ScopeId::parse(value.to_owned()) {
    Some(id) => id
    None => raise CliError("--scope value must be non-empty")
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
  match (current, next) {
    (None, _) => Some(next)
    (Some(RawMode), RawMode) => raise CliError("duplicate --raw flag")
    (Some(Rendered(_)), Rendered(_)) =>
      raise CliError("duplicate --format flag")
    (Some(RawMode), Rendered(_)) | (Some(Rendered(_)), RawMode) =>
      raise CliError("cannot combine --raw and --format")
  }
}

///|
fn set_edit_format(
  current : RenderFormat?,
  next : RenderFormat,
) -> RenderFormat? raise CliError {
  match current {
    None => Some(next)
    Some(_) => raise CliError("duplicate --format flag")
  }
}

///|
fn set_spec(
  current : SpecSource?,
  next : SpecSource,
) -> SpecSource? raise CliError {
  match (current, next) {
    (None, _) => Some(next)
    (Some(Inline(_)), Inline(_)) => raise CliError("duplicate -j/--json flag")
    (Some(File(_) | Stdin), File(_) | Stdin) =>
      raise CliError("duplicate --spec flag")
    _ => raise CliError("cannot specify both --spec and -j/--json")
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
        scopes.push(parse_scope_id(val[:]))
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
          [.. "--scope=", .. val] => scopes.push(parse_scope_id(val))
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
        [] => Read(Raw(input=source, scope=@ops.ScopeId::doc()))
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
  let mut format : RenderFormat? = None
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
        format = set_edit_format(format, parse_format(val[:]))
        continue next
      }
      ["--format"] => raise CliError("missing value for --format")
      [arg, .. next] => {
        match arg[:] {
          [.. "--spec=", .. val] => spec = set_spec(spec, parse_spec_file(val))
          [.. "--json=", .. val] =>
            spec = set_spec(spec, SpecSource::Inline(val.to_owned()))
          [.. "--format=", .. val] =>
            format = set_edit_format(format, parse_format(val))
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
  Edit(input=source, spec=edit_spec, dry_run~, format=format.unwrap_or(Json))
}

///|
/// A mistyped `login` may carry a token, so no message repeats an argument.
fn parse_login(args : ArrayView[String]) -> Command raise CliError {
  let address = match args {
    [] => return Login(server=@account.public_server)
    ["-h" | "--help", ..] => return Help
    ["--server", address] => address
    [[.. "--server=", .. address]] => address.to_owned()
    ["--server"] => raise CliError("missing value for --server")
    _ =>
      raise CliError(
        "login accepts only --server <origin>. It asks for the token, or reads it from standard input. If you typed a token here, revoke it: your shell may have saved it",
      )
  }
  guard @account.ServerAddress::parse(address) is Some(server) else {
    raise CliError(
      "invalid --server value (expected https://<host>, or http://localhost for a server on this computer)",
    )
  }
  Login(server~)
}

///|
fn parse_alone(
  name : String,
  args : ArrayView[String],
  command : Command,
) -> Command raise CliError {
  match args {
    [] => command
    ["-h" | "--help", ..] => Help
    _ => raise CliError("\{name} accepts no arguments")
  }
}

///|
pub fn parse_args(args : ArrayView[String]) -> Command raise CliError {
  match args {
    [] | ["-h" | "--help" | "help", ..] => Help
    ["-V" | "--version", ..] => Version
    ["read", .. rest] => parse_read(rest)
    ["edit", .. rest] => parse_edit(rest)
    ["login", .. rest] => parse_login(rest)
    ["logout", .. rest] => parse_alone("logout", rest, Logout)
    ["whoami", .. rest] => parse_alone("whoami", rest, Whoami)
    _ => raise CliError("unknown command (run 'loomark --help')")
  }
}
