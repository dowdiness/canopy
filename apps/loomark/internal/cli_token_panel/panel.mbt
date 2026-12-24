///|
using @account_http {
  type CliToken,
  type IssuedToken,
  type Scope,
  type TokenChoices,
  type TokenFailure,
}

///|
/// Where a signed-in person creates, lists and revokes CLI tokens.
///
/// Each opening is a new visit for one account, and an answer counts only for
/// the visit that asked. A secret therefore cannot reappear after the panel is
/// closed or the account changes.
#derive(Eq)
pub struct Panel {
  priv visits : Int32
  priv visit : Visit?
}

///|
#derive(Eq)
priv struct Visit {
  number : Int32
  account : @protocol.AccountId
  tokens : Tokens
  choices : TokenChoices
  /// The token just created, while its secret is on screen.
  issued : Issued?
  confirming_revocation : String?
  activity : Activity
  /// An earlier visit changed the tokens while this one awaited an answer.
  list_is_outdated : Bool
  problem : Problem?
}

///|
#derive(Eq)
priv enum Tokens {
  NotListed
  Listed(Array[CliToken])
  /// With the tokens known before, which may no longer be all there are.
  ListingFailed(Array[CliToken])
}

///|
#derive(Eq)
priv struct Issued {
  token : CliToken
  secret : String
  copy : CopyOutcome?
}

///|
#derive(Eq)
priv enum CopyOutcome {
  Copied
  NotCopied
}

///|
/// One request at a time in a visit, so its answers cannot overtake each other.
#derive(Eq)
priv enum Activity {
  Idle
  Listing
  Creating
  Revoking(String)
}

///|
#derive(Eq)
priv enum Problem {
  InvalidName
  LimitReached
  CreationUnconfirmed
  RevocationUnconfirmed
}

///|
pub(all) enum Event {
  Opened(@protocol.AccountId)
  Closed
  ListRequested
  NameTyped(String)
  ScopeChosen(Scope)
  LifetimeChosen(Int32)
  CreateRequested
  CopyRequested
  IssuedDismissed
  RevokeRequested(String)
  RevokeCancelled
  RevokeConfirmed
  Answered(Int32, Answer)
}

///|
pub enum Answer {
  Listed(Result[Array[CliToken], TokenFailure])
  Created(Result[IssuedToken, TokenFailure])
  Revoked(String, Result[Unit, TokenFailure])
  /// Whether the secret of this token reached the clipboard.
  Copied(String, Bool)
}

///|
pub enum Effect {
  List(@protocol.AccountId, visit~ : Int32)
  Create(@protocol.AccountId, TokenChoices, visit~ : Int32)
  Revoke(@protocol.AccountId, String, visit~ : Int32)
  Copy(IssuedToken, visit~ : Int32)
  Focus(String)
  SelectSecret
  CheckAccount
}

///|
pub fn Panel::Panel() -> Panel {
  { visits: 0, visit: None, }
}

///|
pub fn Panel::is_open(self : Panel) -> Bool {
  self.visit is Some(_)
}

///|
pub fn Panel::closed(self : Panel) -> Panel {
  { ..self, visit: None, }
}

///|
/// Close the panel unless it belongs to the account now signed in.
pub fn Panel::keep_for(self : Panel, signed_in : @protocol.AccountId) -> Panel {
  match self.visit {
    Some({ account, .. }) if account != signed_in => self.closed()
    _ => self
  }
}

///|
pub fn Panel::update(self : Panel, event : Event) -> (Panel, Array[Effect]) {
  match event {
    Opened(account) => {
      let number = self.visits + 1
      let visit = {
        number,
        account,
        tokens: NotListed,
        choices: { name: "", scope: Read, expires_in_days: 90, },
        issued: None,
        confirming_revocation: None,
        activity: Idle,
        list_is_outdated: false,
        problem: None,
      }
      let (visit, effects) = visit.list()
      ({ visits: number, visit: Some(visit), }, effects)
    }
    Closed => (self.closed(), [])
    Answered(number, answer) =>
      match self.visit {
        Some(visit) if visit.number == number => self.answered(visit, answer)
        // An earlier visit's request has only now changed the server's list.
        Some(visit) if answer is (Created(_) | Revoked(_, _)) => {
          let (visit, effects) = { ..visit, list_is_outdated: true, }.list_if_outdated()
          ({ ..self, visit: Some(visit), }, effects)
        }
        _ => (self, [])
      }
    _ => {
      guard self.visit is Some(visit) else { return (self, []) }
      let (visit, effects) = visit.update(event)
      ({ ..self, visit: Some(visit), }, effects)
    }
  }
}

///|
fn Panel::answered(
  self : Panel,
  visit : Visit,
  answer : Answer,
) -> (Panel, Array[Effect]) {
  if answer
    is (Listed(Err(AccountChanged))
    | Created(Err(AccountChanged))
    | Revoked(_, Err(AccountChanged))) {
    return (self.closed(), [CheckAccount])
  }
  let (visit, effects) = visit.answered(answer)
  let (visit, listing) = visit.list_if_outdated()
  ({ ..self, visit: Some(visit), }, [..effects, ..listing])
}

///|
/// Ask the server for the tokens. Those already shown stay until it answers.
fn Visit::list(self : Visit) -> (Visit, Array[Effect]) {
  let tokens = match self.tokens {
    ListingFailed([]) => NotListed
    ListingFailed(known) => Listed(known)
    other => other
  }
  (
    { ..self, tokens, activity: Listing, list_is_outdated: false, },
    [List(self.account, visit=self.number)],
  )
}

///|
fn Visit::list_if_outdated(self : Visit) -> (Visit, Array[Effect]) {
  if self.list_is_outdated && self.activity is Idle {
    self.list()
  } else {
    (self, [])
  }
}

///|
/// What the person asked for. Requests wait until the previous one is answered,
/// and a token is created only beside a list that shows the ones there are.
fn Visit::update(self : Visit, event : Event) -> (Visit, Array[Effect]) {
  let idle = self.activity is Idle
  match event {
    ListRequested if idle => {
      let (visit, effects) = self.list()
      (visit, [..effects, Focus(LIST_ID)])
    }
    NameTyped(name) =>
      (
        {
          ..self,
          choices: { ..self.choices, name, },
          problem: if self.problem is Some(InvalidName) {
            None
          } else {
            self.problem
          },
        },
        [],
      )
    ScopeChosen(scope) => ({ ..self, choices: { ..self.choices, scope, }, }, [])
    LifetimeChosen(expires_in_days) =>
      ({ ..self, choices: { ..self.choices, expires_in_days, }, }, [])
    CreateRequested if idle && self.tokens is Listed(_) => {
      let choices = {
        ..self.choices,
        name: self.choices.name.trim().to_owned(),
      }
      if choices.name.is_empty() {
        return ({ ..self, problem: Some(InvalidName), }, [Focus(NAME_ID)])
      }
      (
        { ..self, activity: Creating, problem: None, },
        [Create(self.account, choices, visit=self.number)],
      )
    }
    CopyRequested if self.issued is Some({ token, secret, .. }) =>
      (self, [Copy({ token, secret, }, visit=self.number)])
    IssuedDismissed => ({ ..self, issued: None, }, [Focus(NAME_ID)])
    RevokeRequested(id) if idle =>
      (
        { ..self, confirming_revocation: Some(id), },
        [Focus(CANCEL_REVOCATION_ID)],
      )
    RevokeCancelled if idle && self.confirming_revocation is Some(id) =>
      ({ ..self, confirming_revocation: None, }, [Focus(revoke_id(id))])
    RevokeConfirmed if idle && self.confirming_revocation is Some(id) =>
      (
        { ..self, activity: Revoking(id), problem: None, },
        [Revoke(self.account, id, visit=self.number)],
      )
    _ => (self, [])
  }
}

///|
fn Visit::answered(self : Visit, answer : Answer) -> (Visit, Array[Effect]) {
  let idle = { ..self, activity: Idle, }
  match answer {
    Listed(Ok(tokens)) => idle.listed(tokens)
    Listed(Err(_)) => {
      let known = match self.tokens {
        Listed(tokens) | ListingFailed(tokens) => tokens
        NotListed => []
      }
      ({ ..idle, tokens: ListingFailed(known), }, [])
    }
    Created(Ok({ token, secret, })) => {
      let tokens = match self.tokens {
        Listed(tokens) => Tokens::Listed([token, ..tokens])
        other => other
      }
      (
        {
          ..idle,
          tokens,
          choices: { ..self.choices, name: "", },
          issued: Some({ token, secret, copy: None, }),
        },
        [Focus(SECRET_ID)],
      )
    }
    Created(Err(InvalidChoices)) =>
      ({ ..idle, problem: Some(InvalidName), }, [Focus(NAME_ID)])
    // Tokens created elsewhere count too, so show them all.
    Created(Err(LimitReached)) =>
      { ..idle, problem: Some(LimitReached), }.list()
    // The token may exist, so show what the server has instead of retrying.
    Created(Err(_)) => { ..idle, problem: Some(CreationUnconfirmed), }.list()
    Revoked(id, Ok(_) | Err(NotFound)) => {
      let others = (tokens : Array[CliToken]) => {
        tokens.filter(token => token.id != id)
      }
      let tokens = match self.tokens {
        NotListed => NotListed
        Listed(tokens) => Listed(others(tokens))
        ListingFailed(tokens) => ListingFailed(others(tokens))
      }
      let issued = self.issued.filter(issued => issued.token.id != id)
      (
        { ..idle, tokens, issued, confirming_revocation: None, },
        [Focus(LIST_ID)],
      )
    }
    Revoked(_, Err(_)) => {
      let (visit, effects) = {
        ..idle,
        confirming_revocation: None,
        problem: Some(RevocationUnconfirmed),
      }.list()
      (visit, [..effects, Focus(LIST_ID)])
    }
    Copied(id, copied) => {
      guard self.issued is Some(issued) && issued.token.id == id else {
        return (self, [])
      }
      let copy = Some(if copied { CopyOutcome::Copied } else { NotCopied })
      (
        { ..self, issued: Some({ ..issued, copy, }), },
        if copied {
          []
        } else {
          [SelectSecret]
        },
      )
    }
  }
}

///|
/// Show these tokens, and nothing about a token that is not among them.
fn Visit::listed(
  self : Visit,
  tokens : Array[CliToken],
) -> (Visit, Array[Effect]) {
  let exists = (id : String) => tokens.iter().any(token => token.id == id)
  let confirmed_is_gone = self.confirming_revocation is Some(id) && !exists(id)
  (
    {
      ..self,
      tokens: Listed(tokens),
      issued: self.issued.filter(issued => exists(issued.token.id)),
      confirming_revocation: if confirmed_is_gone {
        None
      } else {
        self.confirming_revocation
      },
    },
    if confirmed_is_gone {
      [Focus(LIST_ID)]
    } else {
      []
    },
  )
}

///|
/// Carry out what `Panel::update` decided.
pub fn Effect::run(
  self : Effect,
  emit : @cmd.Emit[Event],
  check_account~ : @cmd.Cmd,
) -> @cmd.Cmd {
  match self {
    List(account, visit~) =>
      @account_http.list_tokens(
        account,
        emit.map(answer => Answered(visit, Listed(answer))),
      )
    Create(account, choices, visit~) =>
      @account_http.create_token(
        account,
        choices,
        emit.map(answer => Answered(visit, Created(answer))),
      )
    Revoke(account, id, visit~) =>
      @account_http.revoke_token(
        account,
        id,
        emit.map(answer => Answered(visit, Revoked(id, answer))),
      )
    Copy({ token, secret, }, visit~) =>
      @clipboard.copy(
        Text(secret),
        copied=emit(Answered(visit, Copied(token.id, true))),
        failed=_ => emit(Answered(visit, Copied(token.id, false))),
      )
    Focus(id) => @browser.focus_if_rendered(id)
    SelectSecret => @browser.focus_if_rendered(SECRET_ID, select=true)
    CheckAccount => check_account
  }
}
