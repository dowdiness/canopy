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
  events.iter().fold(init=panel, (panel, event) => panel.update(event).0)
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
let relisted_with_new : Event = Answered(1, Listed(Ok([token("new")])))

///|
/// Alice has just asked for a token.
fn creating() -> Panel {
  after(listed([]), [NameTyped(" laptop "), CreateRequested])
}

///|
test "a new secret stays until it is dismissed" {
  let (shown, effects) = creating().update(issued)
  assert_true(effects is [List(_, visit=1), Focus(SECRET_ID)])
  for
    listing in (
      [Ok([token("new")]), Err(Unconfirmed)] :
      Array[Result[Array[CliToken], TokenFailure]]) {
    let shown = after(shown, [Answered(1, Listed(listing))])
    assert_true(rendered(shown).contains(secret))
    let dismissed = after(shown, [IssuedDismissed])
    assert_false(rendered(dismissed).contains(secret))
  }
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
  let (creating, effects) = ready.update(CreateRequested)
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
      let (next, effects) = busy.update(event)
      assert_true(next == busy && effects is [])
    }
  }
}

///|
test "a name the server would refuse is refused before asking it" {
  for name in ["", "  ", "a".repeat(65), "a\u001bb"] {
    let (panel, effects) = after(listed([]), [NameTyped(name)]).update(
      CreateRequested,
    )
    assert_true(effects is [Focus(NAME_ID)])
    assert_true(rendered(panel).contains("Enter a name of up to 64 characters"))
    let renamed = after(panel, [NameTyped("laptop")])
    assert_false(rendered(renamed).contains("Enter a name"))
  }
}

///|
/// The server's list settles what happened, so no request is repeated.
test "every change is followed by a new listing" {
  let revoking = after(listed([token("a")]), [
    RevokeRequested("a"),
    RevokeConfirmed,
  ])
  let rows : Array[(Panel, Answer, String?)] = [
    (creating(), Created(Err(LimitReached)), Some("as many tokens as allowed")),
    (
      creating(),
      Created(Err(Unconfirmed)),
      Some("confirm that the token was created"),
    ),
    (revoking, Revoked(Ok(())), None),
    (revoking, Revoked(Err(NotFound)), None),
    (
      revoking,
      Revoked(Err(Unconfirmed)),
      Some("confirm that the token was revoked"),
    ),
  ]
  for row in rows {
    let (panel, answer, warning) = row
    let (panel, effects) = panel.update(Answered(1, answer))
    assert_true(effects is [List(_, visit=1), ..])
    // The warning outlives the listing, whether that works or not.
    for
      listing in (
        [Ok([]), Err(Unconfirmed)] :
        Array[Result[Array[CliToken], TokenFailure]]) {
      let shown = rendered(after(panel, [Answered(1, Listed(listing))]))
      match warning {
        Some(warning) => assert_true(shown.contains(warning))
        None => assert_false(shown.contains("confirm that"))
      }
    }
  }
}

///|
test "a failed listing keeps the rows and offers another try" {
  let failed = after(listed([token("a")]), [
    ListRequested,
    Answered(1, Listed(Err(Unconfirmed))),
  ])
  assert_true(rendered(failed).contains("Couldn’t load your tokens"))
  assert_true(rendered(failed).contains(revoke_id("a")))
  let (retried, effects) = failed.update(ListRequested)
  assert_true(effects is [List(_, visit=1), Focus(LIST_ID)])
  assert_false(rendered(retried).contains("Couldn’t load your tokens"))
}

///|
test "revoking asks first, and a revoked token takes its secret along" {
  let shown = after(creating(), [issued, relisted_with_new])
  let (asked, effects) = shown.update(RevokeRequested("new"))
  assert_true(effects is [Focus(CANCEL_REVOCATION_ID)])
  let (kept, effects) = asked.update(RevokeCancelled)
  assert_true(effects is [Focus(_)] && kept == shown)
  let (revoking, effects) = asked.update(RevokeConfirmed)
  assert_true(effects is [Revoke(_, "new", visit=1)])
  assert_true(rendered(revoking).contains("Revoking…"))
  let revoked = after(revoking, [
    Answered(1, Revoked(Ok(()))),
    Answered(1, Listed(Ok([]))),
  ])
  assert_false(rendered(revoked).contains(secret))
  assert_true(rendered(revoked).contains("No tokens yet"))
}

///|
test "a copy is reported only for the secret on screen" {
  let shown = after(creating(), [issued])
  assert_true(after(shown, [Answered(1, Copied("old", true))]) == shown)
  let copied = after(shown, [Answered(1, Copied("new", true))])
  assert_true(rendered(copied).contains("Copied"))
  let (failed, effects) = shown.update(Answered(1, Copied("new", false)))
  assert_true(effects is [SelectSecret])
  assert_true(rendered(failed).contains("Couldn’t copy"))
}

///|
test "an answer for another account closes the panel and checks the sign-in" {
  let (panel, effects) = creating().update(
    Answered(1, Created(Err(AccountChanged))),
  )
  assert_true(panel.visit is None && effects is [CheckAccount])
}
