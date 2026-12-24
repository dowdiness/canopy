///|
using @cli_token {
  type CliToken,
  type IssuedToken,
  type Scope,
  type TokenRequest,
}

///|
using @account_http {type TokenFailure}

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
  /// As the server last listed them.
  tokens : Array[CliToken]?
  listing_failed : Bool
  choices : Choices
  name_refused : Bool
  /// The token just created, while its secret is on screen.
  issued : Issued?
  activity : Activity
  problem : Problem?
}

///|
#derive(Eq)
priv struct Choices {
  name : String
  scope : Scope
  expires_in_days : Int32
}

///|
#derive(Eq)
priv struct Issued {
  created : IssuedToken
  copy : CopyOutcome?
}

///|
#derive(Eq)
priv enum CopyOutcome {
  Copied
  NotCopied
}

///|
/// What the panel is doing. It awaits at most one answer at a time, so answers
/// cannot overtake each other.
#derive(Eq)
priv enum Activity {
  Ready
  ConfirmingRevocation(String)
  Listing
  Creating
  Revoking(String)
}

///|
fn Activity::awaits_answer(self : Activity) -> Bool {
  match self {
    Ready | ConfirmingRevocation(_) => false
    Listing | Creating | Revoking(_) => true
  }
}

///|
/// What the last change left open. It stays until the next change is asked for.
#derive(Eq)
priv enum Problem {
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
  Create(@protocol.AccountId, TokenRequest, visit~ : Int32)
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
  match (event, self.visit) {
    (Opened(account), _) => {
      let number = self.visits + 1
      let visit = {
        number,
        account,
        tokens: None,
        listing_failed: false,
        choices: { name: "", scope: Read, expires_in_days: 90, },
        name_refused: false,
        issued: None,
        activity: Ready,
        problem: None,
      }
      { ..self, visits: number, }.showing(visit.list())
    }
    (Closed, _) => (self.closed(), [])
    (Answered(number, answer), Some(visit)) if visit.number == number =>
      if answer
        is (Listed(Err(AccountChanged))
        | Created(Err(AccountChanged))
        | Revoked(_, Err(AccountChanged))) {
        (self.closed(), [CheckAccount])
      } else {
        self.showing(visit.answered(answer))
      }
    (Answered(_, _), _) | (_, None) => (self, [])
    (event, Some(visit)) => self.showing(visit.update(event))
  }
}

///|
fn Panel::showing(
  self : Panel,
  next : (Visit, Array[Effect]),
) -> (Panel, Array[Effect]) {
  ({ ..self, visit: Some(next.0), }, next.1)
}

///|
/// Ask the server for the tokens. Those already shown stay until it answers.
fn Visit::list(self : Visit) -> (Visit, Array[Effect]) {
  (
    { ..self, activity: Listing, listing_failed: false, },
    [List(self.account, visit=self.number)],
  )
}

///|
/// A token is created only beside a complete list, so that one whose creation
/// was never confirmed cannot be missed and created twice.
fn Visit::may_create(self : Visit) -> Bool {
  !self.activity.awaits_answer() &&
  self.tokens is Some(_) &&
  !self.listing_failed
}

///|
/// What the person asked for. Nothing new is asked of the server until it has
/// answered.
fn Visit::update(self : Visit, event : Event) -> (Visit, Array[Effect]) {
  let ready = !self.activity.awaits_answer()
  match event {
    ListRequested if ready => {
      let (visit, effects) = self.list()
      (visit, [..effects, Focus(LIST_ID)])
    }
    NameTyped(name) =>
      ({ ..self, choices: { ..self.choices, name, }, name_refused: false, }, [])
    ScopeChosen(scope) => ({ ..self, choices: { ..self.choices, scope, }, }, [])
    LifetimeChosen(expires_in_days) =>
      ({ ..self, choices: { ..self.choices, expires_in_days, }, }, [])
    CreateRequested if self.may_create() => {
      let { name, scope, expires_in_days, } = self.choices
      guard TokenRequest::choose(name~, scope~, expires_in_days~)
        is Some(request) else {
        return ({ ..self, name_refused: true, }, [Focus(NAME_ID)])
      }
      (
        { ..self, activity: Creating, problem: None, },
        [Create(self.account, request, visit=self.number)],
      )
    }
    CopyRequested if self.issued is Some({ created, .. }) =>
      (self, [Copy(created, visit=self.number)])
    IssuedDismissed => ({ ..self, issued: None, }, [Focus(NAME_ID)])
    RevokeRequested(id) if ready =>
      (
        { ..self, activity: ConfirmingRevocation(id), },
        [Focus(CANCEL_REVOCATION_ID)],
      )
    RevokeCancelled if self.activity is ConfirmingRevocation(id) =>
      ({ ..self, activity: Ready, }, [Focus(revoke_id(id))])
    RevokeConfirmed if self.activity is ConfirmingRevocation(id) =>
      (
        { ..self, activity: Revoking(id), problem: None, },
        [Revoke(self.account, id, visit=self.number)],
      )
    _ => (self, [])
  }
}

///|
/// A change the server confirmed is applied to the list. After any other
/// outcome only the server knows what is true, so it is asked instead of
/// repeating the change.
fn Visit::answered(self : Visit, answer : Answer) -> (Visit, Array[Effect]) {
  let ready = { ..self, activity: Ready, }
  match answer {
    Listed(Ok(tokens)) => (ready.with_tokens(tokens), [])
    Listed(Err(_)) => ({ ..ready, listing_failed: true, }, [])
    Created(Ok(created)) => {
      let visit = ready.with_tokens(
        [created.token, ..self.tokens.unwrap_or([])],
      )
      (
        {
          ..visit,
          choices: { ..self.choices, name: "", },
          issued: Some({ created, copy: None, }),
        },
        [Focus(SECRET_ID)],
      )
    }
    Created(Err(LimitReached)) =>
      { ..ready, problem: Some(LimitReached), }.list()
    Created(Err(_)) => { ..ready, problem: Some(CreationUnconfirmed), }.list()
    Revoked(id, Ok(_) | Err(NotFound)) => {
      let others = self.tokens.unwrap_or([]).filter(token => token.id != id)
      (ready.with_tokens(others), [Focus(LIST_ID)])
    }
    Revoked(_, Err(_)) => {
      let (visit, effects) = { ..ready, problem: Some(RevocationUnconfirmed), }.list()
      (visit, [..effects, Focus(LIST_ID)])
    }
    Copied(id, copied) => {
      guard self.issued is Some(issued) && issued.created.token.id == id else {
        return (self, [])
      }
      let (copy, effects) : (CopyOutcome, Array[Effect]) = if copied {
        (Copied, [])
      } else {
        (NotCopied, [SelectSecret])
      }
      ({ ..self, issued: Some({ ..issued, copy: Some(copy), }), }, effects)
    }
  }
}

///|
/// Show these tokens, and no secret of a token that is not among them.
fn Visit::with_tokens(self : Visit, tokens : Array[CliToken]) -> Visit {
  let issued = self.issued.filter(issued => {
    tokens.iter().any(token => token.id == issued.created.token.id)
  })
  { ..self, tokens: Some(tokens), issued, }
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
    Create(account, request, visit~) =>
      @account_http.create_token(
        account,
        request,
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
        Text(secret.reveal()),
        copied=emit(Answered(visit, Copied(token.id, true))),
        failed=_ => emit(Answered(visit, Copied(token.id, false))),
      )
    Focus(id) => @browser.focus_after_render(id)
    SelectSecret => @browser.focus_after_render(SECRET_ID, select=true)
    CheckAccount => check_account
  }
}
