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
#derive(Eq, Debug)
pub(all) enum LogoutResult {
  SignedOut
  Unconfirmed
}

///|
#derive(FromJson)
priv struct AccountResponse {
  id : String
  name : String
}

///|
#derive(FromJson)
priv struct AuthorizationResponse {
  url : String
}

///|
extenum @cmd.Extension += {
  ResolveAccount((@workspace.AccountResult) -> @cmd.Cmd)
  RequestAuthorizationUrl((GoogleAuthorizationUrl?) -> @cmd.Cmd)
  SignOut((LogoutResult) -> @cmd.Cmd)
}

///|
fn account_result(status : Int32, body : String) -> @workspace.AccountResult {
  match status {
    200 =>
      try {
        let a : AccountResponse = @json.from_json(@json.parse(body))
        @workspace.AccountResult::Resolved(
          @workspace.AccountId::parse(a.id),
          a.name,
        )
      } catch {
        _ => @workspace.AccountResult::AccountUnavailable
      }
    401 => @workspace.AccountResult::SignedOut
    _ => @workspace.AccountResult::AccountUnavailable
  }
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
let op : @cmd.Op = @cmd.Op()..on_invoke((ext, ctx) => {
  let origin = @base_uri.origin_of_base_uri(ctx.get_base_uri())
  match ext {
    ResolveAccount(done) =>
      @cmd.Async(() => {
        done(
          try {
            let (r, b) = @async_http.get(origin + "/api/account")
            account_result(r.code, @utf8.decode(b.binary()[:]))
          } catch {
            _ => @workspace.AccountResult::AccountUnavailable
          } noraise {
            x => x
          },
        )
      })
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
    SignOut(done) =>
      @cmd.Async(() => {
        done(
          try {
            let (code, _) = post_json(origin + "/api/auth/sign-out", "{}")
            if code is (200..<300) {
              SignedOut
            } else {
              Unconfirmed
            }
          } catch {
            _ => Unconfirmed
          } noraise {
            x => x
          },
        )
      })
    _ => raise @cmd.Unhandled
  }
})

///|
pub fn resolve(emit : @cmd.Emit[@workspace.AccountResult]) -> @cmd.Cmd {
  op.request(ResolveAccount(r => emit(r)))
}

///|
pub fn request_authorization_url(
  emit : @cmd.Emit[GoogleAuthorizationUrl?],
) -> @cmd.Cmd {
  op.request(RequestAuthorizationUrl(r => emit(r)))
}

///|
pub fn sign_out(emit : @cmd.Emit[LogoutResult]) -> @cmd.Cmd {
  op.request(SignOut(r => emit(r)))
}
