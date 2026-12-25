///|
/// What this device keeps to act for an account. It has no Debug, because it
/// holds the secret.
#derive(Eq)
struct Credentials {
  server : ServerAddress
  account : @protocol.AccountId
  token_id : String
  secret : @cli_token.Secret
}

///|
fn Credentials::encode(self : Credentials) -> Json {
  {
    "server": Json(self.server.value()),
    "account": Json(self.account.value()),
    "token_id": Json(self.token_id),
    "secret": Json(self.secret.reveal()),
  }
}

///|
fn Credentials::decode(json : Json) -> Credentials? {
  guard json
    is {
      "server": String(server),
      "account": String(account),
      "token_id": String(token_id),
      "secret": String(secret),
      ..
    } &&
    ServerAddress::parse(server) is Some(server) &&
    @cli_token.Secret::parse(secret) is Some(secret) else {
    return None
  }
  let account = @protocol.AccountId::parse(account) catch { _ => return None }
  Some({ server, account, token_id, secret, })
}

///|
/// The file that holds the credentials of this device's user.
pub struct CredentialsFile {
  priv folder : String
}

///|
/// `None` when the environment does not say where settings belong. The XDG
/// specification says to ignore a relative XDG_CONFIG_HOME.
pub fn CredentialsFile::located(
  xdg_config_home~ : String?,
  home~ : String?,
) -> CredentialsFile? {
  match (xdg_config_home, home) {
    (Some(['/', ..] as config), _) => Some({ folder: "\{config}/loomark", })
    (_, Some(home)) if home != "" =>
      Some({ folder: "\{home}/.config/loomark", })
    _ => None
  }
}

///|
fn CredentialsFile::path(self : CredentialsFile) -> String {
  "\{self.folder}/credentials.json"
}

///|
async fn CredentialsFile::load(self : CredentialsFile) -> Credentials? {
  let path = self.path()
  let text = @fs.read_file(path).text() catch {
    @os_error.OSError(_) as error if error.is_ENOENT() => return None
    _ => raise Failed(CredentialsUnreadable(path~))
  }
  let json = @json.parse(text) catch {
    _ => raise Failed(CredentialsUnreadable(path~))
  }
  guard Credentials::decode(json) is Some(credentials) else {
    raise Failed(CredentialsUnreadable(path~))
  }
  Some(credentials)
}

///|
/// Commands that change the credentials take turns, so that logging out ends
/// exactly the token it forgets.
async fn CredentialsFile::take_turn(
  self : CredentialsFile,
  work : async () -> Unit,
) -> Unit {
  try {
    @fs.mkdir(self.folder, permission=0o700, recursive=true, allow_exist=true)
    let folder = @fs.open(self.folder, mode=ReadOnly)
    defer folder.close()
    folder.lock(Exclusive)
    work()
  } catch {
    Failed(problem) => raise Failed(problem)
    error =>
      raise Failed(
        CredentialsNotChanged(
          folder=self.folder,
          detail=@debug.to_string(error),
        ),
      )
  }
}

///|
async fn CredentialsFile::save(
  self : CredentialsFile,
  credentials : Credentials,
) -> Unit {
  self.take_turn(() => {
    self.remove_all(name => name != "credentials.json")
    @files.replace(
      self.path(),
      credentials.encode().stringify() + "\n",
      permission=0o600,
    )
  })
}

///|
async fn CredentialsFile::remove(self : CredentialsFile) -> Unit {
  self.remove_all(_ => true)
}

///|
/// An interrupted login may have left its token in an unfinished file, whose
/// name starts like that of the finished one.
async fn CredentialsFile::remove_all(
  self : CredentialsFile,
  unwanted : (String) -> Bool,
) -> Unit {
  for name in @fs.readdir(self.folder) {
    if name.has_prefix("credentials.json") && unwanted(name) {
      @fs.remove("\{self.folder}/\{name}")
    }
  }
}
