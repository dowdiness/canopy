///|
fn sign_in_readiness(model : Model) -> @sign_in.Readiness {
  match model.workspace.session() {
    Checking(_) => CheckingAccount
    SignedIn(_, _, ..) | SigningOut(_, _) | SignOutFailed(_, _) => SignedIn
    SessionUnavailable => AccountUnavailable
    SignedOut => {
      guard model.page is Editing(_) else { return @sign_in.EditorUnavailable }
      let editor : @sign_in.Editor = if !model.imports.is_empty() {
        Importing
      } else if model.confirming is Some(_) {
        ConfirmingDelete
      } else {
        Ready
      }
      @sign_in.SignedOut(
        editor~,
        save_state=model.workspace.overall_save_state(),
      )
    }
  }
}

///|
/// The person does something else than signing in.
fn interrupt_sign_in(model : Model) -> Model {
  if model.sign_in.blocks_editing() {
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
fn update_sign_in(
  model : Model,
  event : @sign_in.Event,
  host : Host,
) -> (Model, Cmd) {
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
          (host.emit)(
            Notify(
              "Couldn’t save changes. You have not left this page. Retry sign-in to save again.",
            ),
          ),
        )
      Failed(Authentication, ..) =>
        commands.push(
          (host.emit)(
            Notify(
              "Couldn’t sign in with Google. Your documents remain on this device.",
            ),
          ),
        )
      _ => ()
    }
  }
  for effect in transition.effects {
    match effect {
      SaveChanges => {
        let (next, save_cmd) = apply_ws(
          model,
          model.workspace.flush_all(ids=host.ids),
          host,
        )
        model = next
        commands.push(save_cmd)
      }
      RequestAuthorizationUrl(request) =>
        commands.push(
          @account_http.request_authorization_url(
            host.emit.map(url => {
              SignIn(@sign_in.AuthorizationReceived(request, url))
            }),
          ),
        )
      Navigate(url) =>
        commands.push(@cmd.custom_cmd(_ => load_url(url.value())))
      FocusEditor =>
        if model.page is Editing(editing) {
          commands.push(
            @browser.focus_after_render(
              editor_focus_id(editing.mode),
              prevent_scroll=true,
            ),
          )
        }
      RetryAccount => {
        let (next, ws_cmd) = apply_ws(
          model,
          model.workspace.retry_account(),
          host,
        )
        model = next
        commands.push(ws_cmd)
      }
    }
  }
  (model, batch(commands))
}
