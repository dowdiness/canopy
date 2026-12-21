///|
#derive(Eq, Debug)
pub struct GoogleAuthorizationUrl {
  priv value : String
}

///|
pub fn GoogleAuthorizationUrl::value(self : Self) -> String {
  self.value
}

///|
pub fn GoogleAuthorizationUrl::parse(value : String) -> GoogleAuthorizationUrl? {
  let parsed = @url.parse(value) catch { _ => return None }
  guard value.to_lower().has_prefix("https://accounts.google.com/") &&
    parsed is { protocol: @url.Protocol::Https, host, port: None, .. } &&
    host.to_lower() == "accounts.google.com" else {
    return None
  }
  Some({ value, })
}

///|
#derive(FromJson)
priv struct AuthorizationResponse {
  url : String
}

///|
fn parse_authorization_url(body : String) -> GoogleAuthorizationUrl? {
  try {
    let r : AuthorizationResponse = @json.from_json(@json.parse(body))
    GoogleAuthorizationUrl::parse(r.url)
  } catch {
    _ => None
  }
}

///|
async fn post_json(url : String, body : String) -> (Int32, String) {
  let (res, res_body) = @async_http.post(url, @utf8.encode(body), headers={
    "content-type": "application/json",
  })
  (res.code, @utf8.decode(res_body.binary()[:]))
}

///|
extenum @cmd.Extension += {
  RequestAuthorizationUrl((GoogleAuthorizationUrl?) -> @cmd.Cmd)
}

///|
let op : @cmd.Op = @cmd.Op()..on_invoke((ext, ctx) => {
  let origin = @base_uri.origin_of_base_uri(ctx.get_base_uri())
  match ext {
    RequestAuthorizationUrl(done) =>
      @cmd.Async(() => {
        done(
          try {
            let (code, body) = post_json(
              origin + "/api/auth/sign-in/social",
              "{\"provider\":\"google\",\"callbackURL\":\"/\",\"errorCallbackURL\":\"/\",\"disableRedirect\":true}",
            )
            if code is (200..<300) {
              parse_authorization_url(body)
            } else {
              None
            }
          } catch {
            _ => None
          } noraise {
            x => x
          },
        )
      })
    _ => raise @cmd.Unhandled
  }
})

///|
pub fn request_authorization_url(
  emit : @cmd.Emit[GoogleAuthorizationUrl?],
) -> @cmd.Cmd {
  op.request(RequestAuthorizationUrl(r => emit(r)))
}
