///|
let alice : @protocol.AccountId = @protocol.AccountId::parse("alice") catch {
  _ => abort("fixture")
}

///|
let bob : @protocol.AccountId = @protocol.AccountId::parse("bob") catch {
  _ => abort("fixture")
}

///|
fn token(id : String) -> CliToken {
  let now = @cli_token.Instant::parse(0.0).unwrap()
  {
    id,
    name: "laptop",
    scope: Read,
    created_at: now,
    expires_at: now,
    last_used_at: None,
  }
}

///|
let secret : String = "loomark_" + "5".repeat(64)

///|
fn after(panel : Panel, events : Array[Event]) -> Panel {
  events.iter().fold(init=panel, (panel, event) => panel.step(event).0)
}

///|
/// Alice's panel after the first listing, visit 1.
fn listed(tokens : Array[CliToken]) -> Panel {
  after(Panel(), [Opened(alice), Answered(1, Listed(Ok(tokens)))])
}

///|
fn rendered(panel : Panel) -> String {
  @rabbita_testing.server_side_render(() => {
    match panel.visit {
      Some(visit) =>
        dialog(visit, @cmd.Emit(_ => @cmd.none), @cmd.Emit(_ => @cmd.none))
      None => @html.nothing
    }
  })
}

///|
let issued : Event = Answered(
  1,
  Created(
    Ok({
      token: token("new"),
      secret: @cli_token.Secret::parse(secret).unwrap(),
    }),
  ),
)

///|
/// Alice has just asked for a token.
fn creating() -> Panel {
  after(listed([]), [NameTyped(" laptop "), CreateRequested])
}

///|
test "a new secret stays until it is dismissed" {
  let (shown, effects) = creating().step(issued)
  assert_true(effects is [Focus(SECRET_ID)])
  assert_true(rendered(shown).contains(secret))
  let (dismissed, effects) = shown.step(SecretDismissed)
  // The form is empty and ready for the next name.
  assert_true(effects is [Focus(NAME_ID)])
  let (_, effects) = dismissed.step(CreateRequested)
  assert_true(effects is [Focus(NAME_ID)])
  assert_false(rendered(dismissed).contains(secret))
  assert_true(rendered(dismissed).contains(revoke_id("new")))
}

///|
test "a token is asked for with the choices made, and first with the safest" {
  let requested = (panel : Panel) => {
    guard panel.step(CreateRequested).1 is [Create(_, request, ..)] else {
      fail("nothing was asked for")
    }
    (request.scope, request.expires_in_days)
  }
  let named = after(listed([]), [NameTyped("laptop")])
  assert_eq(requested(named), (Read, 90))
  let chosen = after(named, [ScopeChosen(ReadWrite), LifetimeChosen(7)])
  assert_eq(requested(chosen), (ReadWrite, 7))
  let next = after(chosen, [
    CreateRequested,
    issued,
    SecretDismissed,
    NameTyped("desktop"),
  ])
  assert_eq(requested(next), (Read, 90))
}

///|
test "no other token can be asked for while a secret is on screen" {
  let shown = after(creating(), [issued])
  let (unchanged, effects) = after(shown, [
    NameTyped("desktop"),
    ScopeChosen(ReadWrite),
    LifetimeChosen(365),
  ]).step(CreateRequested)
  assert_true(unchanged == shown && effects is [])
}

///|
test "a late answer changes nothing outside the visit that asked" {
  assert_true(after(creating(), [Closed, issued]).visit is None)
  let reopened = after(creating(), [Closed, Opened(alice)])
  assert_true(after(reopened, [issued]) == reopened)
  let switched = after(creating().keep_for(bob), [Opened(bob)])
  assert_true(after(switched, [issued]) == switched)
  assert_true(creating().keep_for(alice) == creating())
}

///|
test "a shown secret does not outlive its account" {
  let shown = after(creating(), [issued])
  assert_true(shown.keep_for(bob).visit is None)
  assert_true(shown.closed().visit is None)
}

///|
test "one request at a time" {
  let ready = after(listed([token("a")]), [NameTyped("laptop")])
  let (creating, effects) = ready.step(CreateRequested)
  assert_true(
    effects is [Create(account, request, visit=1)] &&
    account == alice &&
    request.name == "laptop",
  )
  let revoking = after(ready, [RevokeRequested("a"), RevokeConfirmed])
  let listing = after(ready, [ListRequested])
  for busy in [creating, revoking, listing] {
    for
      event in (
        [
          CreateRequested,
          ListRequested,
          RevokeRequested("a"),
          RevokeCancelled,
          RevokeConfirmed,
        ] : Array[Event]) {
      let (next, effects) = busy.step(event)
      assert_true(next == busy && effects is [])
    }
    // Create and the row's own controls say so.
    assert_true(rendered(busy).split("aria-disabled=\"true\"").count() >= 3)
  }
}

///|
test "a name the server would refuse is refused before asking it" {
  for name in ["", "  ", "a".repeat(65), "a\u001bb"] {
    let (panel, effects) = after(listed([]), [NameTyped(name)]).step(
      CreateRequested,
    )
    assert_true(effects is [Focus(NAME_ID)])
    assert_true(rendered(panel).contains("Enter a name of up to 64 characters"))
    let renamed = after(panel, [NameTyped("laptop")])
    assert_false(rendered(renamed).contains("Enter a name"))
  }
}

///|
test "a change whose outcome is unknown is looked up, never repeated" {
  let revoking = after(listed([token("a")]), [
    RevokeRequested("a"),
    RevokeConfirmed,
  ])
  let rows : Array[(Panel, Answer, String)] = [
    (creating(), Created(Err(LimitReached)), "as many tokens as allowed"),
    (
      creating(),
      Created(Err(Unconfirmed)),
      "confirm that the token was created",
    ),
    (
      revoking,
      Revoked("a", Err(Unconfirmed)),
      "confirm that the token was revoked",
    ),
  ]
  for row in rows {
    let (panel, answer, warning) = row
    let (panel, effects) = panel.step(Answered(1, answer))
    guard effects is [List(_, visit=1), .. focused] else { fail("no listing") }
    assert_eq(focused is [Focus(LIST_ID)], answer is Revoked(_, _))
    assert_true(rendered(panel).contains("Loading tokens…"))
    assert_false(rendered(panel).contains("No tokens yet"))
    // The warning stays through everything but the next change.
    for
      listing in (
        [Ok([token("a")]), Err(Unconfirmed)] :
        Array[Result[Array[CliToken], TokenFailure]]) {
      let panel = after(panel, [
        Answered(1, Listed(listing)),
        NameTyped(""),
        CreateRequested,
        NameTyped("desktop"),
        RevokeRequested("a"),
      ])
      assert_true(rendered(panel).contains(warning))
      let changed = after(panel, [RevokeConfirmed])
      assert_false(rendered(changed).contains(warning))
    }
  }
}

///|
test "a failed listing keeps the rows, offers another try and blocks creation" {
  let failed = after(listed([token("a")]), [
    NameTyped("laptop"),
    ListRequested,
    Answered(1, Listed(Err(Unconfirmed))),
  ])
  assert_true(rendered(failed).contains("Couldn’t load your tokens"))
  assert_true(rendered(failed).contains(revoke_id("a")))
  let (unchanged, effects) = failed.step(CreateRequested)
  assert_true(unchanged == failed && effects is [])
  // Revoking still works, but does not make the list complete.
  let emptied = after(failed, [
    RevokeRequested("a"),
    RevokeConfirmed,
    Answered(1, Revoked("a", Ok(()))),
  ])
  assert_true(rendered(emptied).contains("Couldn’t load your tokens"))
  assert_false(rendered(emptied).contains("No tokens yet"))
  assert_true(emptied.step(CreateRequested).1 is [])
  let (retried, effects) = failed.step(ListRequested)
  assert_true(effects is [List(_, visit=1), Focus(LIST_ID)])
  assert_false(rendered(retried).contains("Couldn’t load your tokens"))
}

///|
test "revoking asks first, then removes the token and its secret at once" {
  let shown = after(listed([token("a")]), [
    NameTyped("laptop"),
    CreateRequested,
    issued,
  ])
  let (asked, effects) = shown.step(RevokeRequested("new"))
  assert_true(effects is [Focus(CANCEL_REVOCATION_ID)])
  let (kept, effects) = asked.step(RevokeCancelled)
  assert_true(effects is [Focus(id)] && id == revoke_id("new") && kept == shown)
  let (revoking, effects) = asked.step(RevokeConfirmed)
  assert_true(effects is [Revoke(_, "new", visit=1)])
  assert_true(rendered(revoking).contains("Revoking…"))
  let (revoked, effects) = revoking.step(Answered(1, Revoked("new", Ok(()))))
  assert_true(effects is [Focus(LIST_ID)])
  assert_false(rendered(revoked).contains(secret))
  assert_false(rendered(revoked).contains(revoke_id("new")))
  assert_true(rendered(revoked).contains(revoke_id("a")))
}

///|
test "a secret goes when the server no longer lists its token" {
  let unconfirmed = after(creating(), [
    issued,
    RevokeRequested("new"),
    RevokeConfirmed,
    Answered(1, Revoked("new", Err(Unconfirmed))),
  ])
  assert_true(rendered(unconfirmed).contains(secret))
  let relisted = after(unconfirmed, [Answered(1, Listed(Ok([])))])
  assert_false(rendered(relisted).contains(secret))
}

///|
test "asking for a token clears what the last change left open" {
  let warned = after(creating(), [
    Answered(1, Created(Err(Unconfirmed))),
    Answered(1, Listed(Ok([]))),
  ])
  assert_true(rendered(warned).contains("confirm that"))
  assert_false(
    rendered(after(warned, [CreateRequested, issued])).contains("confirm that"),
  )
}

///|
test "a copy is reported only for the secret on screen" {
  let shown = after(creating(), [issued])
  assert_true(after(shown, [Answered(1, Copied("old", true))]) == shown)
  let copied = after(shown, [Answered(1, Copied("new", true))])
  assert_true(rendered(copied).contains("Copied"))
  let (failed, effects) = shown.step(Answered(1, Copied("new", false)))
  assert_true(effects is [SelectSecret])
  assert_true(rendered(failed).contains("Couldn’t copy"))
}

///|
test "an answer for another account closes the panel and checks the sign-in" {
  let (panel, effects) = creating().step(
    Answered(1, Created(Err(AccountChanged))),
  )
  assert_true(panel.visit is None && effects is [RecheckAccount])
}

///|
test "opening from closed emits ShowDialog once; reopening in place does not" {
  let (opened, effects) = Panel().step(Opened(alice))
  assert_true(
    effects is [ShowDialog, List(account, visit=1)] && account == alice,
  )
  let (_, reopen_effects) = opened.step(Opened(bob))
  assert_true(reopen_effects is [List(account, visit=2)] && account == bob)
}
