///|
#derive(Eq, Debug)
pub(all) struct Account {
  id : @protocol.AccountId
  name : String
}

///|
/// Who is asking. A browser attaches its cookie to every request, wanted or
/// not; a CLI sends its token on purpose. Only the browser therefore needs
/// protection from requests that another site started.
#derive(Eq, Debug)
pub enum Caller {
  SignedIn(Account)
  TokenHolder(Account, CliToken)
}

///|
pub fn Caller::account(self : Caller) -> Account {
  match self {
    SignedIn(account) | TokenHolder(account, _) => account
  }
}

///|
/// The Authorization header alone decides what kind of caller this is. A bad
/// token is refused even in a signed-in browser.
pub fn Caller::identify(
  credential : Credential,
  signed_in~ : Account?,
  matching_token~ : (Account, CliToken)?,
  now~ : Instant,
) -> Caller raise Refused {
  match credential {
    NoCredential => {
      guard signed_in is Some(account) else { raise Refused(SignInRequired) }
      SignedIn(account)
    }
    CliTokenSecret(_) => {
      guard matching_token is Some((account, token)) && token.is_usable(at=now) else {
        raise Refused(InvalidToken)
      }
      TokenHolder(account, token)
    }
    Unrecognized => raise Refused(InvalidToken)
  }
}

///|
/// An action this account may take now. Only `Caller::authorize` creates one.
pub struct AuthorizedAction {
  caller : Caller
  action : Action
}

///|
/// The whole access policy.
pub fn Caller::authorize(
  self : Caller,
  action : Action,
  expected_account~ : String?,
  from_same_origin~ : Bool,
) -> AuthorizedAction raise Refused {
  guard action is ShowAccount ||
    expected_account == Some(self.account().id.value()) else {
    raise Refused(AccountChanged)
  }
  match (self, action) {
    (SignedIn(_) | TokenHolder(_, _), ShowAccount | ReadDocuments(_)) => ()
    (SignedIn(_), ListCliTokens) => ()
    (SignedIn(_), ChangeDocument(_, _) | ChangeCliTokens(_)) if from_same_origin =>
      ()
    (SignedIn(_), ChangeDocument(_, _) | ChangeCliTokens(_)) =>
      raise Refused(OriginNotAllowed)
    (TokenHolder(_, { scope: ReadWrite, .. }), ChangeDocument(_, _)) => ()
    (TokenHolder(_, { scope: Read, .. }), ChangeDocument(_, _)) =>
      raise Refused(ReadOnlyToken)
    (TokenHolder(_, _), ListCliTokens | ChangeCliTokens(_)) =>
      raise Refused(TokenCannotManageTokens)
  }
  { caller: self, action, }
}
