///|
const DIALOG_ID : String = "loomark-cli-tokens"

///|
const NAME_ID : String = "loomark-cli-token-name"

///|
const NAME_PROBLEM_ID : String = "loomark-cli-token-name-problem"

///|
const SECRET_ID : String = "loomark-cli-token-secret"

///|
const LIST_ID : String = "loomark-cli-token-list"

///|
/// Focus goes here first, so a repeated Enter cannot confirm by accident.
const CANCEL_REVOCATION_ID : String = "loomark-cli-token-keep"

///|
const REVOCATION_QUESTION_ID : String = "loomark-cli-token-question"

///|
fn revoke_id(token_id : String) -> String {
  "loomark-cli-token-revoke-\{token_id}"
}

///|
extern "js" fn format_day(ms : Double) -> String =
  #| ms => new Date(ms).toLocaleDateString("en", { dateStyle: "medium" })

///|
extern "js" fn format_minute(ms : Double) -> String =
  #| ms => new Date(ms).toLocaleString("en", { dateStyle: "medium", timeStyle: "short" })

///|
/// The panel as a modal dialog. Clicking outside does not close it, because
/// closing discards a secret that cannot be shown again.
pub fn view(
  panel : @rabbita.Val[Panel],
  emit : @cmd.Emit[Event],
) -> @rabbita.Val[@html.Html] {
  panel.switch_by(
    opened => {
      if opened.visit is None {
        return @rabbita.Val::constant(@html.nothing)
      }
      let (shown, on_close) = @rabbita.create_state_with_init(
        init=_ => ((), @dialog.show(DIALOG_ID)),
        update=(_, _ : String, _) => ((), emit(Closed)),
      )
      panel.view2(shown, (panel, _) => {
        match panel.visit {
          Some(visit) => dialog(visit, on_close, emit)
          None => @html.nothing
        }
      })
    },
    by=panel => {
      match panel.visit {
        Some({ number, .. }) => "visit-\{number}"
        None => "closed"
      }
    },
  )
}

///|
fn dialog(
  visit : Visit,
  on_close : @cmd.Emit[String],
  emit : @cmd.Emit[Event],
) -> @html.Html {
  @rui.dialog(
    id=DIALOG_ID,
    closedby="closerequest",
    on_close~,
    style=["width:min(calc(100% - 2rem),32rem)"],
    attrs=@html.Attrs::build()
      .aria_labelledby("loomark-cli-tokens-title")
      .aria_describedby("loomark-cli-tokens-description"),
    [
      @rui.dialog_header([
        @rui.dialog_title(id="loomark-cli-tokens-title", "CLI tokens"),
        @rui.dialog_description(
          id="loomark-cli-tokens-description",
          "A token lets a command-line tool use your synced documents without signing in here. Documents kept only on this device are never included.",
        ),
      ]),
      match visit.issued {
        Some(issued) => issued_view(issued, emit)
        None => creation_form(visit, emit)
      },
      problem_view(visit.problem),
      tokens_view(visit, emit),
    ],
  )
}

///|
fn creation_form(visit : Visit, emit : @cmd.Emit[Event]) -> @html.Html {
  let { name, scope, expires_in_days, } = visit.choices
  let lifetime = (days : Int32, label : String) => {
    @rui.native_select_option(
      value=days.to_string(),
      selected=days == expires_in_days,
      label,
    )
  }
  @html.form(class="loomark-cli-token-form", on_submit=emit(CreateRequested), [
    field(
      NAME_ID,
      "Name",
      @rui.input(
        id=NAME_ID,
        value=name,
        maxlength=@cli_token.MAX_NAME_CHARS,
        placeholder="Laptop",
        auto_complete="off",
        invalid=visit.name_refused,
        attrs=@html.Attrs::build().aria_describedby(NAME_PROBLEM_ID),
        on_input=emit.map(name => NameTyped(name)),
      ),
    ),
    @html.p(
      id=NAME_PROBLEM_ID,
      class="loomark-cli-token-problem",
      attrs=@html.Attrs::build().role("alert"),
      if visit.name_refused {
        "Enter a name of up to \{@cli_token.MAX_NAME_CHARS} characters, without control characters."
      } else {
        ""
      },
    ),
    field(
      "loomark-cli-token-scope",
      "Access",
      @rui.native_select(
        id="loomark-cli-token-scope",
        on_change=emit.map(value => ScopeChosen(Scope::parse(value).unwrap())),
        [
          @rui.native_select_option(
            value=Scope::Read.name(),
            selected=scope is Read,
            scope_label(Read),
          ),
          @rui.native_select_option(
            value=Scope::ReadWrite.name(),
            selected=scope is ReadWrite,
            scope_label(ReadWrite),
          ),
        ],
      ),
    ),
    field(
      "loomark-cli-token-lifetime",
      "Expires in",
      @rui.native_select(
        id="loomark-cli-token-lifetime",
        on_change=emit.map(value => {
          LifetimeChosen(
            @string.parse_int(value) catch {
              _ => abort("not one of the lifetimes offered")
            },
          )
        }),
        [
          lifetime(7, "7 days"),
          lifetime(30, "30 days"),
          lifetime(90, "90 days"),
          lifetime(365, "1 year"),
        ],
      ),
    ),
    @rui.button(
      type_="submit",
      attrs=waiting(!visit.may_create()),
      if visit.activity is Creating {
        "Creating…"
      } else {
        "Create token"
      },
    ),
  ])
}

///|
fn field(id : String, label : String, control : @html.Html) -> @html.Html {
  @html.div(class="loomark-cli-token-field", [
    @rui.label(for_=id, label),
    control,
  ])
}

///|
fn issued_view(issued : Issued, emit : @cmd.Emit[Event]) -> @html.Html {
  @html.div(class="loomark-cli-token-issued", [
    @html.label(for_=SECRET_ID, [
      @html.text("Copy the token for "),
      @html.bdi(issued.created.token.name),
      @html.text(" now. It cannot be shown again."),
    ]),
    @rui.input(
      id=SECRET_ID,
      value=issued.created.secret.reveal(),
      read_only=true,
      style=["font-family:ui-monospace,monospace"],
      auto_complete="off",
    ),
    @html.div(class="loomark-cli-token-actions", [
      @html.span(
        class="mr-auto text-xs text-lm-muted",
        attrs=@html.Attrs::build().role("status"),
        match issued.copy {
          None => ""
          Some(Copied) => "Copied"
          Some(NotCopied) =>
            "Couldn’t copy. Select the token and copy it yourself."
        },
      ),
      @rui.button(type_="button", on_click=emit(CopyRequested), "Copy token"),
      @rui.button(
        type_="button",
        variant=Outline,
        on_click=emit(IssuedDismissed),
        "Done",
      ),
    ]),
  ])
}

///|
fn problem_view(problem : Problem?) -> @html.Html {
  @html.p(
    class="loomark-cli-token-problem",
    attrs=@html.Attrs::build().role("alert"),
    match problem {
      None => ""
      Some(LimitReached) =>
        "You already have as many tokens as allowed. Revoke one to create another."
      Some(CreationUnconfirmed) =>
        "Couldn’t confirm that the token was created. If it is listed below, revoke it and create another, because its secret was not received."
      Some(RevocationUnconfirmed) =>
        "Couldn’t confirm that the token was revoked. Check the list below."
    },
  )
}

///|
fn tokens_view(visit : Visit, emit : @cmd.Emit[Event]) -> @html.Html {
  @html.section(
    id=LIST_ID,
    class="loomark-cli-token-list",
    attrs=@html.Attrs::build()
      .tabindex(-1)
      .aria_labelledby("loomark-cli-token-list-title"),
    [
      @html.h3(id="loomark-cli-token-list-title", "Your tokens"),
      match visit.tokens {
        Some([]) if !visit.listing_failed => @html.p("No tokens yet")
        None if !visit.listing_failed => @html.p("Loading tokens…")
        known =>
          @html.ul(
            Map::from_array(
              known
              .unwrap_or([])
              .map(token => (token.id, token_row(visit, token, emit))),
            ),
          )
      },
      if visit.listing_failed {
        @html.div(class="loomark-cli-token-actions", [
          @html.p(
            class="mr-auto",
            attrs=@html.Attrs::build().role("alert"),
            "Couldn’t load your tokens.",
          ),
          @rui.button(
            type_="button",
            size=Sm,
            variant=Outline,
            attrs=waiting(visit.activity.awaits_answer()),
            on_click=emit(ListRequested),
            "Try again",
          ),
        ])
      } else {
        @html.nothing
      },
    ],
  )
}

///|
/// Mark a control that waits for an answer. It is not disabled, because a
/// disabled control loses keyboard focus; the panel ignores it meanwhile.
fn waiting(waits : Bool) -> @html.Attrs {
  @html.Attrs::build().aria_disabled(if waits { "true" } else { "false" })
}

///|
fn scope_label(scope : Scope) -> String {
  match scope {
    Read => "Read only"
    ReadWrite => "Read, change and delete"
  }
}

///|
fn token_row(
  visit : Visit,
  token : CliToken,
  emit : @cmd.Emit[Event],
) -> @html.Html {
  let last_use = match token.last_used_at {
    None => "Never used"
    Some(at) => "Last used \{format_day(at.value())}"
  }
  let busy = visit.activity.awaits_answer()
  let details = "loomark-cli-token-details-\{token.id}"
  @html.li([
    @html.div(id=details, class="loomark-cli-token-details", [
      @html.bdi(token.name),
      @html.span(
        "\{scope_label(token.scope)} · Expires \{format_day(token.expires_at.value())} · \{last_use}",
      ),
      @html.span([
        @html.text(
          "Created \{format_minute(token.created_at.value())} · ID\u{a0}",
        ),
        @html.code(String::from_iter(token.id.iter().take(8))),
      ]),
    ]),
    if visit.activity is (ConfirmingRevocation(id) | Revoking(id)) &&
      id == token.id {
      @html.div(class="loomark-cli-token-actions", [
        @html.span(id=REVOCATION_QUESTION_ID, [
          @html.text("Revoke "),
          @html.bdi(token.name),
          @html.text("? Tools using it lose access."),
        ]),
        @rui.button(
          type_="button",
          size=Sm,
          variant=Destructive,
          attrs=waiting(busy).aria_describedby(REVOCATION_QUESTION_ID),
          on_click=emit(RevokeConfirmed),
          if busy {
            "Revoking…"
          } else {
            "Revoke token"
          },
        ),
        @rui.button(
          id=CANCEL_REVOCATION_ID,
          type_="button",
          size=Sm,
          variant=Outline,
          attrs=waiting(busy).aria_describedby(REVOCATION_QUESTION_ID),
          on_click=emit(RevokeCancelled),
          "Cancel",
        ),
      ])
    } else {
      @rui.button(
        id=revoke_id(token.id),
        type_="button",
        size=Sm,
        variant=Outline,
        attrs=waiting(busy)
          .aria_label("Revoke \{token.name}")
          .aria_describedby(details),
        on_click=emit(RevokeRequested(token.id)),
        "Revoke",
      )
    },
  ])
}
