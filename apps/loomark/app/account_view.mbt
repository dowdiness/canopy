///|
#derive(Eq)
priv struct AccountControlsInput {
  session : @sync_core.Session
  sign_in : @sign_in.View
}

///|
fn account_controls_input(model : Model) -> AccountControlsInput {
  {
    session: model.workspace.session(),
    sign_in: model.sign_in.view(sign_in_readiness(model)),
  }
}

///|
const ACCOUNT_BUTTON_CLASS : String = "min-h-8 shrink-0 cursor-pointer rounded-md border border-lm-rule bg-transparent px-2 py-1 text-xs text-lm-ink hover:bg-lm-foundation focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-lm-accent disabled:cursor-default disabled:opacity-60 max-[641px]:min-h-11"

///|
fn account_controls(input : AccountControlsInput, emit : Emit[Msg]) -> Html {
  if input.session is SessionUnavailable {
    return @html.div(class="flex flex-col gap-2", [
      @html.p(
        class="m-0 text-xs leading-relaxed text-lm-muted",
        "Couldn’t check sign-in status.",
      ),
      @html.button(
        type_="button",
        class="min-h-8 self-start cursor-pointer rounded-md border border-lm-rule bg-transparent px-2 py-1 text-xs text-lm-ink hover:bg-lm-foundation focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-lm-accent max-[641px]:min-h-11",
        on_click=emit(RetryAccount),
        "Check account connection",
      ),
    ])
  }
  let (label, disabled, command) = match input.sign_in {
    @sign_in.InProgress(cancel) =>
      ("Cancel sign-in", false, emit(SignIn(@sign_in.Invoke(cancel))))
    Leaving => ("Signing in…", true, none)
    Available(start) =>
      ("Login with Google", false, emit(SignIn(@sign_in.Invoke(start))))
    Failed(_, retry=Some(retry)) =>
      ("Retry sign-in", false, emit(SignIn(@sign_in.Invoke(retry))))
    Unavailable | Failed(_, retry=None) =>
      match input.session {
        SignedOut =>
          (
            if input.sign_in is @sign_in.Failed(_, ..) {
              "Retry sign-in"
            } else {
              "Login with Google"
            },
            true,
            none,
          )
        SignedIn(_, _) => ("Sign out", false, emit(LogoutRequested))
        SigningOut(_, _) => ("Signing out…", true, none)
        SignOutFailed(_, _) => ("Retry sign-out", false, emit(LogoutRequested))
        Checking => ("Checking account…", true, none)
        SessionUnavailable => return @html.nothing
      }
  }
  let progress = if input.sign_in is @sign_in.InProgress(_) {
    "Signing in…"
  } else {
    ""
  }
  let google_sign_in = input.session is SignedOut &&
    !(input.sign_in is @sign_in.InProgress(_))
  @html.div(class="flex min-w-0 flex-wrap items-center gap-1", [
    @html.span(
      hidden=progress == "",
      class="text-xs text-lm-muted",
      attrs=Attrs::build().role("status"),
      @html.text(progress),
    ),
    match input.session {
      SignedIn(_, name) | SigningOut(_, name) | SignOutFailed(_, name) =>
        @html.span(class="min-w-0 flex-1 break-words text-sm text-lm-ink", name)
      _ => @html.nothing
    },
    @html.button(
      type_="button",
      class=if google_sign_in {
        "flex min-h-11 w-full min-w-0 cursor-pointer items-center justify-center gap-2.5 rounded-full border border-lm-rule bg-lm-surface px-4 py-2 text-sm font-medium text-lm-ink hover:bg-lm-foundation active:bg-lm-foundation focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-lm-accent disabled:cursor-default disabled:opacity-60"
      } else {
        ACCOUNT_BUTTON_CLASS
      },
      disabled~,
      on_click=command,
      [
        if google_sign_in {
          @html.img(
            src="./google-g.svg",
            alt="",
            width=18,
            height=18,
            class="shrink-0",
          )
        } else {
          @html.nothing
        },
        @html.text(label),
      ],
    ),
    match input.session {
      SignedIn(account, _) =>
        @html.div(
          class="basis-full",
          @html.button(
            type_="button",
            class=ACCOUNT_BUTTON_CLASS,
            attrs=Attrs::build().aria_haspopup("dialog"),
            on_click=emit(CliTokens(Opened(account))),
            "CLI tokens",
          ),
        )
      _ => @html.nothing
    },
  ])
}

///|
/// Opening the panel leaves the More actions menu.
fn update_cli_tokens(
  model : Model,
  event : @cli_token_panel.Event,
  emit : Emit[Msg],
) -> (Model, Cmd) {
  let (cli_tokens, effects) = model.cli_tokens.update(event)
  let page = match model.page {
    Editing(editing) if event is Opened(_) =>
      Editing({ ..editing, menu_open: false, })
    page => page
  }
  let recheck_account = batch([
    emit(RecheckAccount),
    emit(Notify("CLI tokens closed because your sign-in changed.")),
  ])
  (
    { ..model, cli_tokens, page, },
    batch(
      effects.map(effect => {
        effect.run(emit.map(event => CliTokens(event)), recheck_account~)
      }),
    ),
  )
}

///|
/// The CLI tokens panel belongs to one account and to the Editor in front.
/// It closes when either is left, and on a return to a page the browser kept.
/// An account that merely could not be checked is no reason to close it.
fn settle_cli_tokens(model : Model, msg : Msg) -> Model {
  let cli_tokens = if msg is PageRestored || model.screen is Browsing(_) {
    model.cli_tokens.closed()
  } else {
    match model.workspace.session() {
      SignedIn(account, _) => model.cli_tokens.keep_for(account)
      Checking | SessionUnavailable => model.cli_tokens
      SignedOut | SigningOut(_, _) | SignOutFailed(_, _) =>
        model.cli_tokens.closed()
    }
  }
  { ..model, cli_tokens, }
}
