///|
/// Where Loomark runs: a scheme and a host, without a path. Only a server on
/// this computer may be reached without encryption.
#derive(Eq, Debug)
pub struct ServerAddress(String)

///|
/// The server used unless a person names another one.
pub let public_server : ServerAddress = ServerAddress(
  "https://loomark.koji-ishimoto.workers.dev",
)

///|
pub fn ServerAddress::parse(text : String) -> ServerAddress? {
  let address = text.strip_suffix("/").unwrap_or(text).to_owned()
  guard address =~ re"^https://[A-Za-z0-9.\-]+(:[0-9]+)?$" ||
    address =~ re"^http://(localhost|127\.0\.0\.1)(:[0-9]+)?$" else {
    return None
  }
  if address.split(":").to_array() is [_, _, port] {
    let port = @string.parse_int(port) catch { _ => return None }
    guard port is (1..<=65535) else { return None }
  }
  Some(ServerAddress(address))
}

///|
pub fn ServerAddress::value(self : ServerAddress) -> String {
  self.0
}
