///|
#derive(Eq, Debug)
pub(all) struct Account {
  id : @protocol.AccountId
  name : String
}

///|
/// Who is asking. A browser attaches its cookie to every request, wanted or
/// not; a CLI sends its token on purpose. Only the browser therefore needs
/// protection from requests that another site started. Build a `TokenHolder`
/// only from a token that was looked up for this request.
#derive(Eq, Debug)
pub(all) enum Caller {
  SignedIn(Account)
  TokenHolder(Account, @cli_token.CliToken)
}

///|
pub fn Caller::account(self : Caller) -> Account {
  match self {
    SignedIn(account) | TokenHolder(account, _) => account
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
    // A token may end its own life, and touch no other token.
    (TokenHolder(_, token), ChangeCliTokens(Revoke(id~))) if id == token.id =>
      ()
    (TokenHolder(_, _), ListCliTokens | ChangeCliTokens(_)) =>
      raise Refused(TokenCannotManageTokens)
  }
  { caller: self, action, }
}
