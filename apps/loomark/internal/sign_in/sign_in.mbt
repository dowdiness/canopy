///|
pub(all) enum Editor {
  Ready
  Importing
  ConfirmingDelete
}

///|
pub(all) enum Readiness {
  SignedOut(editor~ : Editor, durability~ : @documents.LocalDurability)
  EditorUnavailable
  CheckingAccount
  SignedIn
  AccountUnavailable
}

///|
#derive(Eq)
pub enum Action {
  Begin
  Cancel(Int32)
}

///|
#derive(Eq)
pub struct Request {
  priv serial : Int32
}

///|
pub(all) enum Event {
  Invoke(Action)
  AuthorizationReceived(Request, @account_http.GoogleAuthorizationUrl?)
  Interrupted
  Refresh
  PageRestored
  AuthenticationFailed
}

///|
pub enum Effect {
  SaveChanges
  RequestAuthorizationUrl(Request)
  Navigate(@account_http.GoogleAuthorizationUrl)
  FocusEditor
  CheckAccount
}

///|
#derive(Eq)
pub enum Failure {
  Save(@documents.LocalSaveFailure)
  Authentication
}

///|
#derive(Eq)
pub enum View {
  Available(Action)
  Unavailable
  InProgress(Action)
  Failed(Failure, retry~ : Action?)
  Leaving
}

///|
pub enum Outcome {
  Applied
  Unavailable
  Superseded
  RequestReleased
}

///|
#derive(Eq)
priv enum Phase {
  Idle
  SavingChanges
  Connecting(Request)
  RedirectPending(@account_http.GoogleAuthorizationUrl)
  Leaving
  SaveFailed(@documents.LocalSaveFailure)
  AuthFailed
}

///|
#derive(Eq)
pub struct SignIn {
  priv generation : Int32
  priv pending : Request?
  priv phase : Phase
}

///|
pub struct Transition {
  state : SignIn
  effects : Array[Effect]
  outcome : Outcome
}

///|
pub fn SignIn::SignIn() -> SignIn {
  { generation: 0, pending: None, phase: Idle, }
}

///|
fn SignIn::transition(
  self : Self,
  outcome~ : Outcome = Applied,
  effects~ : Array[Effect] = [],
) -> Transition {
  { state: self, effects, outcome, }
}

///|
fn SignIn::in_flight(self : Self) -> Bool {
  self.phase is (SavingChanges | Connecting(_) | RedirectPending(_))
}

///|
pub fn SignIn::is_saving_changes(self : Self) -> Bool {
  self.phase is SavingChanges
}

///|
pub fn SignIn::connecting_request(self : Self) -> Request? {
  match self.phase {
    Connecting(request) => Some(request)
    _ => None
  }
}

///|
pub fn SignIn::blocks_editing(self : Self) -> Bool {
  self.in_flight() || self.phase is Leaving
}

///|
pub fn SignIn::view(self : Self, readiness : Readiness) -> View {
  let action = match readiness {
    SignedOut(editor=Ready, durability~) if !(durability
      is @documents.AwaitingInput) => Some(Action::Begin)
    _ => None
  }
  match self.phase {
    SavingChanges | Connecting(_) | RedirectPending(_) =>
      InProgress(Action::Cancel(self.generation))
    Leaving => View::Leaving
    SaveFailed(f) => View::Failed(Failure::Save(f), retry=action)
    AuthFailed => View::Failed(Authentication, retry=action)
    Idle => action.map_or(View::Unavailable, a => Available(a))
  }
}

///|
fn SignIn::invoke(
  self : Self,
  action : Action,
  readiness : Readiness,
) -> Transition {
  match action {
    Begin =>
      if self.blocks_editing() {
        self.transition(outcome=Superseded)
      } else if readiness is SignedOut(..) {
        { ..self, generation: self.generation + 1, phase: SavingChanges, }.transition(effects=[
            SaveChanges,
          ],
        )
      } else {
        self.transition(outcome=Unavailable)
      }
    Cancel(obs) if obs == self.generation && self.in_flight() =>
      { ..self, phase: Idle, }.transition(effects=[FocusEditor])
    Cancel(_) => self.transition(outcome=Superseded)
  }
}

///|
fn SignIn::receive(
  self : Self,
  request : Request,
  url : @account_http.GoogleAuthorizationUrl?,
  readiness : Readiness,
) -> Transition {
  match self.phase {
    Connecting(cur) if cur == request =>
      if readiness is (SignedIn | AccountUnavailable) {
        { ..self, pending: None, phase: Idle, }.transition(
          outcome=RequestReleased,
        )
      } else {
        match url {
          Some(dest) =>
            { ..self, pending: None, phase: RedirectPending(dest), }.transition()
          None => { ..self, pending: None, phase: AuthFailed, }.transition()
        }
      }
    _ if self.pending == Some(request) =>
      { ..self, pending: None, }.transition(outcome=RequestReleased)
    _ => self.transition(outcome=Superseded)
  }
}

///|
fn SignIn::advance(self : Self, readiness : Readiness) -> Transition {
  if self.in_flight() && readiness is (SignedIn | AccountUnavailable) {
    return { ..self, phase: Idle, }.transition()
  }
  guard self.phase is (SavingChanges | RedirectPending(_)) &&
    readiness is SignedOut(editor=Ready | ConfirmingDelete, durability~) else {
    return self.transition()
  }
  match durability {
    @documents.LocalDurability::AwaitingInput
    | @documents.LocalDurability::Saving => self.transition()
    @documents.LocalDurability::Failed(f) =>
      { ..self, phase: SaveFailed(f), }.transition()
    @documents.LocalDurability::Durable =>
      match self.phase {
        SavingChanges =>
          match self.pending {
            Some(req) => { ..self, phase: Connecting(req), }.transition()
            None => {
              let req : Request = { serial: self.generation, }
              { ..self, pending: Some(req), phase: Connecting(req), }.transition(effects=[
                  RequestAuthorizationUrl(req),
                ],
              )
            }
          }
        RedirectPending(dest) =>
          { ..self, pending: None, phase: Leaving, }.transition(effects=[
            Navigate(dest),
          ])
        _ => self.transition()
      }
  }
}

///|
pub fn SignIn::update(
  self : Self,
  event : Event,
  readiness : Readiness,
) -> Transition {
  let result = match event {
    Invoke(action) => {
      let r = self.invoke(action, readiness)
      if r.effects is [SaveChanges] {
        return r
      }
      r
    }
    AuthorizationReceived(req, url) => self.receive(req, url, readiness)
    Interrupted =>
      if self.in_flight() {
        { ..self, phase: Idle, }.transition()
      } else {
        self.transition()
      }
    Refresh => self.transition()
    PageRestored =>
      return if self.phase is Leaving {
        { ..self, pending: None, phase: Idle, }.transition(effects=[
          CheckAccount,
        ])
      } else {
        self.transition()
      }
    AuthenticationFailed => { ..self, phase: AuthFailed, }.transition()
  }
  let next = result.state.advance(readiness)
  { ..next, outcome: result.outcome, effects: result.effects + next.effects, }
}
