///|
/// The host's lookup of the browser's sign-in. Asking may renew the session,
/// so ask only when the browser is really the caller.
#external
pub type SignInLookup

///|
extern "js" fn SignInLookup::look_up(
  self : SignInLookup,
) -> @js_async.Promise[@js.Any] = "lookUp => lookUp()"

///|
async fn SignInLookup::account(self : SignInLookup) -> @access.Account? {
  let signed_in = self.look_up().wait()
  guard !signed_in.is_nullish() else { return None }
  let id = signed_in.get("id")
  let name = signed_in.get("name")
  // Reading a null as a String would throw outside MoonBit's error handling,
  // and the response would never arrive.
  guard !id.is_nullish() && !name.is_nullish() else {
    fail("the sign-in lookup returned an incomplete account")
  }
  Some({ id: @protocol.AccountId::parse(id.cast()), name: name.cast(), })
}
