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
  let text = try {
    guard @fs.exists(path) else { return None }
    @fs.read_file(path).text()
  } catch {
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
/// The file changes from the old credentials to the new ones in one step, and
/// only its owner can ever read it.
async fn CredentialsFile::save(
  self : CredentialsFile,
  credentials : Credentials,
) -> Unit {
  let path = self.path()
  let unfinished = "\{path}.tmp"
  try {
    @fs.mkdir(self.folder, permission=0o700, recursive=true, allow_exist=true)
    @fs.remove(unfinished, allow_missing=true)
    @fs.write_file(
      unfinished,
      credentials.encode().stringify() + "\n",
      create_mode=CreateNew,
      permission=0o600,
      sync=Full,
    )
    @fs.rename(unfinished, path)
    self.sync_folder()
  } catch {
    error =>
      raise Failed(CredentialsNotSaved(path~, detail=@debug.to_string(error)))
  }
}

///|
async fn CredentialsFile::remove(self : CredentialsFile) -> Unit {
  let path = self.path()
  try {
    @fs.remove(path, allow_missing=true)
    self.sync_folder()
  } catch {
    error =>
      raise Failed(CredentialsNotSaved(path~, detail=@debug.to_string(error)))
  }
}

///|
async fn CredentialsFile::sync_folder(self : CredentialsFile) -> Unit {
  let folder = @fs.open(self.folder, mode=ReadOnly)
  defer folder.close()
  folder.sync()
}
