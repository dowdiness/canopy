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
  /// Those known so far. There may be others unless the last listing worked.
  tokens : Array[CliToken]
  listing_failed : Bool
  new_token : NewToken
  activity : Activity
  problem : Problem?
}

///|
/// Making a token takes two steps, and no other token can be asked for before
/// the secret of the last one is dismissed.
#derive(Eq)
priv enum NewToken {
  Choosing(Choices)
  ShowingSecret(Issued)
}

///|
#derive(Eq)
priv struct Choices {
  name : String
  name_refused : Bool
  scope : Scope
  expires_in_days : Int32
}

///|
fn Choices::Choices() -> Choices {
  { name: "", name_refused: false, scope: Read, expires_in_days: 90, }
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
enum Event {
  Opened(@protocol.AccountId)
  Closed
  ListRequested
  NameTyped(String)
  ScopeChosen(Scope)
  LifetimeChosen(Int32)
  CreateRequested
  CopyRequested
  SecretDismissed
  RevokeRequested(String)
  RevokeCancelled
  RevokeConfirmed
  Answered(Int32, Answer)
}

///|
priv enum Answer {
  Listed(Result[Array[CliToken], TokenFailure])
  Created(Result[IssuedToken, TokenFailure])
  Revoked(String, Result[Unit, TokenFailure])
  /// Whether the secret of this token reached the clipboard.
  Copied(String, Bool)
}

///|
priv enum Effect {
  ShowDialog
  List(@protocol.AccountId, visit~ : Int32)
  Create(@protocol.AccountId, TokenRequest, visit~ : Int32)
  Revoke(@protocol.AccountId, String, visit~ : Int32)
  Copy(IssuedToken, visit~ : Int32)
  Focus(String)
  SelectSecret
  RecheckAccount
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
/// The request to open the panel for this account.
pub fn Event::open(account : @protocol.AccountId) -> Event {
  Opened(account)
}

///|
/// `recheck_account` runs when the server says that the browser's sign-in is
/// no longer this account's.
pub fn Panel::update(
  self : Panel,
  event : Event,
  emit : @cmd.Emit[Event],
  recheck_account~ : @cmd.Cmd,
) -> (Panel, @cmd.Cmd) {
  let (panel, effects) = self.step(event)
  let commands = effects.map(effect => effect.run(emit, recheck_account~))
  (panel, @cmd.batch(commands))
}

///|
/// `Panel::update` with its effects as values.
fn Panel::step(self : Panel, event : Event) -> (Panel, Array[Effect]) {
  match (event, self.visit) {
    (Opened(account), current) => {
      let number = self.visits + 1
      let visit = {
        number,
        account,
        tokens: [],
        listing_failed: false,
        new_token: Choosing(Choices()),
        activity: Ready,
        problem: None,
      }
      let (visit, effects) = visit.list()
      let effects = if current is None {
        [ShowDialog, ..effects]
      } else {
        effects
      }
      ({ visits: number, visit: Some(visit), }, effects)
    }
    (Closed, _) => (self.closed(), [])
    (Answered(number, answer), Some(visit)) if visit.number == number =>
      if answer
        is (Listed(Err(AccountChanged))
        | Created(Err(AccountChanged))
        | Revoked(_, Err(AccountChanged))) {
        (self.closed(), [RecheckAccount])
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
  !self.activity.awaits_answer() && !self.listing_failed
}

///|
fn Visit::choosing(self : Visit, choices : Choices) -> Visit {
  { ..self, new_token: Choosing(choices), }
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
    NameTyped(name) if self.new_token is Choosing(choices) =>
      (self.choosing({ ..choices, name, name_refused: false, }), [])
    ScopeChosen(scope) if self.new_token is Choosing(choices) =>
      (self.choosing({ ..choices, scope, }), [])
    LifetimeChosen(expires_in_days) if self.new_token is Choosing(choices) =>
      (self.choosing({ ..choices, expires_in_days, }), [])
    CreateRequested if self.new_token is Choosing(choices) && self.may_create() => {
      let { name, scope, expires_in_days, .. } = choices
      guard TokenRequest::choose(name~, scope~, expires_in_days~)
        is Some(request) else {
        return (
          self.choosing({ ..choices, name_refused: true, }),
          [Focus(NAME_ID)],
        )
      }
      (
        { ..self, activity: Creating, problem: None, },
        [Create(self.account, request, visit=self.number)],
      )
    }
    CopyRequested if self.new_token is ShowingSecret({ created, .. }) =>
      (self, [Copy(created, visit=self.number)])
    SecretDismissed if self.new_token is ShowingSecret(_) =>
      (self.choosing(Choices()), [Focus(NAME_ID)])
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
    Created(Ok(created)) =>
      (
        {
          ..ready,
          tokens: [created.token, ..self.tokens],
          new_token: ShowingSecret({ created, copy: None, }),
        },
        [Focus(SECRET_ID)],
      )
    Created(Err(LimitReached)) =>
      { ..ready, problem: Some(LimitReached), }.list()
    Created(Err(_)) => { ..ready, problem: Some(CreationUnconfirmed), }.list()
    Revoked(id, Ok(_)) => {
      let others = self.tokens.filter(token => token.id != id)
      (ready.with_tokens(others), [Focus(LIST_ID)])
    }
    Revoked(_, Err(_)) => {
      let (visit, effects) = { ..ready, problem: Some(RevocationUnconfirmed), }.list()
      (visit, [..effects, Focus(LIST_ID)])
    }
    Copied(id, copied) => {
      guard self.new_token is ShowingSecret(issued) &&
        issued.created.token.id == id else {
        return (self, [])
      }
      let (copy, effects) : (CopyOutcome, Array[Effect]) = if copied {
        (Copied, [])
      } else {
        (NotCopied, [SelectSecret])
      }
      let new_token = ShowingSecret({ ..issued, copy: Some(copy), })
      ({ ..self, new_token, }, effects)
    }
  }
}

///|
/// Show these tokens, and no secret of a token that is not among them.
fn Visit::with_tokens(self : Visit, tokens : Array[CliToken]) -> Visit {
  match self.new_token {
    ShowingSecret({ created, .. }) if !tokens
      .iter()
      .any(token => token.id == created.token.id) =>
      { ..self.choosing(Choices()), tokens, }
    _ => { ..self, tokens, }
  }
}

///|
fn Effect::run(
  self : Effect,
  emit : @cmd.Emit[Event],
  recheck_account~ : @cmd.Cmd,
) -> @cmd.Cmd {
  match self {
    ShowDialog => @dialog.show(DIALOG_ID)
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
    RecheckAccount => recheck_account
  }
}
