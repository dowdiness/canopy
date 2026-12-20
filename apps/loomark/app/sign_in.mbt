///|
fn sign_in_readiness(model : Model) -> @sign_in.Readiness {
  match model.workspace.session {
    Checking => CheckingAccount
    SignedIn(_, _) | SigningOut(_, _) | SignOutFailed(_, _) => SignedIn
    SessionUnavailable => AccountUnavailable
    SignedOut => {
      guard model.page is Editing(editing) else {
        return @sign_in.EditorUnavailable
      }
      let editor : @sign_in.Editor = if model.imports_pending > 0 {
        Importing
      } else if editing.deletion != NoDeletion {
        ConfirmingDelete
      } else {
        Ready
      }
      @sign_in.SignedOut(editor~, durability=model.workspace.local_durability())
    }
  }
}

///|
fn interrupt_sign_in(model : Model, msg : Msg) -> Model {
  if is_user_mutating(msg) && model.sign_in.blocks_editing() {
    let transition = model.sign_in.update(
      @sign_in.Interrupted,
      sign_in_readiness(model),
    )
    { ..model, sign_in: transition.state, }
  } else {
    model
  }
}

///|
fn update_sign_in(model : Model, msg : Msg, emit : Emit[Msg]) -> (Model, Cmd) {
  let event : @sign_in.Event = match msg {
    SignIn(event) => event
    AuthenticationReturned(true) => AuthenticationFailed
    PageRestored => PageRestored
    _ => return (model, none)
  }
  if event is @sign_in.Refresh && !model.sign_in.blocks_editing() {
    return (model, none)
  }
  let was_active = model.sign_in.blocks_editing()
  let transition = model.sign_in.update(event, sign_in_readiness(model))
  let mut model = { ..model, sign_in: transition.state, }
  let commands : Array[Cmd] = []
  if was_active || event is @sign_in.AuthenticationFailed {
    match model.sign_in.view(sign_in_readiness(model)) {
      @sign_in.Failed(@sign_in.Save(_), ..) =>
        commands.push(
          notify(
            emit, "Couldn’t save changes. You have not left this page. Retry sign-in to save again.",
          ),
        )
      Failed(Authentication, ..) =>
        commands.push(
          notify(
            emit, "Couldn’t sign in with Google. Your documents remain on this device.",
          ),
        )
      _ => ()
    }
  }
  for effect in transition.effects {
    match effect {
      @sign_in.SaveChanges => {
        let (workspace, ws_effects) = model.workspace.flush_all()
        let saved = model.with_workspace(workspace)
        commands.push(run_workspace_effects(ws_effects, emit))
        let (advanced, next) = update_sign_in(
          saved,
          SignIn(@sign_in.Refresh),
          emit,
        )
        model = advanced
        commands.push(next)
      }
      RequestAuthorizationUrl(request) =>
        commands.push(
          @account_http.request_authorization_url(
            emit.map(url => SignIn(@sign_in.AuthorizationReceived(request, url))),
          ),
        )
      Navigate(url) =>
        commands.push(@cmd.custom_cmd(_ => load_url(url.value())))
      FocusEditor =>
        if model.page is Editing(editing) {
          commands.push(focus_after_render(editor_focus_id(editing.mode)))
        }
      CheckAccount => {
        let (workspace, ws_effects) = model.workspace.retry_account()
        model = model.with_workspace(workspace)
        commands.push(run_workspace_effects(ws_effects, emit))
      }
    }
  }
  (model, batch(commands))
}
