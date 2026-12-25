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
  Inline(String)
  From(InputSource)
}

///|
#derive(Eq, Debug)
pub enum Command {
  Help
  Version
  Read(
    input~ : InputSource,
    scopes~ : ReadOnlyArray[@ops.ScopeId],
    format~ : RenderFormat,
  )
  Edit(
    input~ : InputSource,
    spec~ : SpecSource,
    dry_run~ : Bool,
    format~ : RenderFormat,
  )
  Sync(place~ : String, start~ : Bool)
  Login(server~ : @account.ServerAddress)
  Logout
  Whoami
}

///|
pub fn version_text() -> String {
  "loomark \{embedded_version}"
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
/// `--name=value` means the same as `--name value`.
fn separate_values(args : ArrayView[String]) -> Array[String] {
  let separated = []
  for arg in args {
    if arg.has_prefix("--") && arg.find("=") is Some(at) {
      separated.push(arg[:at].to_owned())
      separated.push(arg[at + 1:].to_owned())
    } else {
      separated.push(arg)
    }
  }
  separated
}

///|
fn set_input(
  current : InputSource?,
  arg : String,
  command~ : String,
) -> InputSource? raise CliError {
  if arg.has_prefix("-") && arg != "-" {
    raise CliError("unknown option for \{command}: \{arg}")
  }
  guard current is None else {
    raise CliError("unexpected extra positional argument: \{arg}")
  }
  Some(parse_input_source(arg))
}

///|
fn set_format(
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
    (Some(From(_)), From(_)) => raise CliError("duplicate --spec flag")
    _ => raise CliError("cannot specify both --spec and -j/--json")
  }
}

///|
fn parse_read(args : ArrayView[String]) -> Command raise CliError {
  let mut input : InputSource? = None
  let scopes : Array[@ops.ScopeId] = []
  let mut format : RenderFormat? = None
  for rest = args {
    match rest {
      [] => break
      ["-h" | "--help", ..] => return Help
      ["--scope", val, .. next] => {
        scopes.push(parse_scope_id(val[:]))
        continue next
      }
      ["--scope"] => raise CliError("missing value for --scope")
      ["--format", val, .. next] => {
        format = set_format(format, parse_format(val[:]))
        continue next
      }
      ["--format"] => raise CliError("missing value for --format")
      [arg, .. next] => {
        input = set_input(input, arg, command="read")
        continue next
      }
    }
  }
  let source = match input {
    Some(source) => source
    None if scopes.is_empty() => File(".")
    None => raise CliError("--scope requires a document path or '-' for stdin")
  }
  if format is Some(Text) && scopes.length() > 1 {
    raise CliError("--format text prints one scope: name one --scope only")
  }
  Read(
    input=source,
    scopes=ReadOnlyArray::from_array(scopes),
    format=format.unwrap_or(Json),
  )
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
        spec = set_spec(spec, From(parse_input_source(val)))
        continue next
      }
      ["--spec"] => raise CliError("missing value for --spec")
      ["-j" | "--json", val, .. next] => {
        spec = set_spec(spec, SpecSource::Inline(val))
        continue next
      }
      ["-j" | "--json"] => raise CliError("missing value for -j/--json")
      ["--format", val, .. next] => {
        format = set_format(format, parse_format(val[:]))
        continue next
      }
      ["--format"] => raise CliError("missing value for --format")
      [arg, .. next] => {
        input = set_input(input, arg, command="edit")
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
  if source is Stdin && edit_spec is From(Stdin) {
    raise CliError("cannot read both document and --spec from stdin ('-')")
  }
  Edit(input=source, spec=edit_spec, dry_run~, format=format.unwrap_or(Json))
}

///|
fn parse_sync(args : ArrayView[String]) -> Command raise CliError {
  match args {
    [] => Sync(place=".", start=false)
    ["-h" | "--help", ..] => Help
    ["--start"] => raise CliError("--start requires the folder to sync")
    ["--start", place] if !place.has_prefix("-") => Sync(place~, start=true)
    [place] if !place.has_prefix("-") => Sync(place~, start=false)
    _ => raise CliError("sync accepts one folder, or --start and a folder")
  }
}

///|
/// A mistyped `login` may carry a token, so no message repeats an argument.
fn parse_login(args : ArrayView[String]) -> Command raise CliError {
  let address = match args {
    [] => return Login(server=@account.public_server)
    ["-h" | "--help", ..] => return Help
    ["--server", address] => address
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
  match separate_values(args) {
    [] | ["-h" | "--help" | "help", ..] => Help
    ["-V" | "--version", ..] => Version
    ["read", .. rest] => parse_read(rest)
    ["edit", .. rest] => parse_edit(rest)
    ["sync", .. rest] => parse_sync(rest)
    ["login", .. rest] => parse_login(rest)
    ["logout", .. rest] => parse_alone("logout", rest, Logout)
    ["whoami", .. rest] => parse_alone("whoami", rest, Whoami)
    _ => raise CliError("unknown command (run 'loomark --help')")
  }
}
