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
/// One request at a time in a visit, so its answers cannot overtake each other.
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
  Revoked(Result[Unit, TokenFailure])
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
        | Revoked(Err(AccountChanged))) {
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
/// What the person asked for. Nothing new is asked of the server until it has
/// answered.
fn Visit::update(self : Visit, event : Event) -> (Visit, Array[Effect]) {
  let ready = !self.activity.awaits_answer()
  match event {
    ListRequested if ready => {
      let (visit, effects) = self.list()
      (visit, [..effects, Focus(LIST_ID)])
    }
    NameTyped(name) => {
      let problem = self.problem.filter(problem => problem != InvalidName)
      ({ ..self, choices: { ..self.choices, name, }, problem, }, [])
    }
    ScopeChosen(scope) => ({ ..self, choices: { ..self.choices, scope, }, }, [])
    LifetimeChosen(expires_in_days) =>
      ({ ..self, choices: { ..self.choices, expires_in_days, }, }, [])
    CreateRequested if ready => {
      let { name, scope, expires_in_days, } = self.choices
      guard TokenRequest::choose(name~, scope~, expires_in_days~)
        is Some(request) else {
        return ({ ..self, problem: Some(InvalidName), }, [Focus(NAME_ID)])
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
/// Whatever became of a change, the server's list says what is true now, so
/// the panel never works that out for itself or repeats the request.
fn Visit::answered(self : Visit, answer : Answer) -> (Visit, Array[Effect]) {
  match answer {
    Listed(Ok(tokens)) => {
      let issued = self.issued.filter(issued => {
        tokens.iter().any(token => token.id == issued.created.token.id)
      })
      ({ ..self, activity: Ready, tokens: Some(tokens), issued, }, [])
    }
    Listed(Err(_)) => ({ ..self, activity: Ready, listing_failed: true, }, [])
    Created(Ok(created)) => {
      let (visit, effects) = {
        ..self,
        choices: { ..self.choices, name: "", },
        issued: Some({ created, copy: None, }),
      }.list()
      (visit, [..effects, Focus(SECRET_ID)])
    }
    Created(Err(failure)) => {
      let problem = if failure is LimitReached {
        LimitReached
      } else {
        CreationUnconfirmed
      }
      { ..self, problem: Some(problem), }.list()
    }
    Revoked(result) => {
      let problem = if result is (Ok(_) | Err(NotFound)) {
        None
      } else {
        Some(RevocationUnconfirmed)
      }
      let (visit, effects) = { ..self, problem, }.list()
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
        emit.map(answer => Answered(visit, Revoked(answer))),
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
