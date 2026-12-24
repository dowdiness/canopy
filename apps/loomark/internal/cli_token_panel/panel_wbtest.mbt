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
  {
    id,
    name: "laptop",
    scope: Read,
    created_at: 0.0,
    expires_at: 1.0,
    last_used_at: None,
  }
}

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
  Created(Ok({ token: token("new"), secret: "SECRET", })),
)

///|
test "a new secret is shown until it is dismissed" {
  let creating = after(listed([]), [NameTyped(" laptop "), CreateRequested])
  let shown = after(creating, [issued])
  assert_true(rendered(shown).contains("SECRET"))
  let dismissed = after(shown, [IssuedDismissed])
  assert_false(rendered(dismissed).contains("SECRET"))
  assert_true(
    dismissed.visit is Some({ tokens: Listed([{ id: "new", .. }]), .. }),
  )
}

///|
test "a late answer never shows a secret outside the visit that asked" {
  let creating = after(listed([]), [NameTyped("laptop"), CreateRequested])
  assert_true(after(creating, [Closed, issued]).visit is None)
  let reopened = after(creating, [Closed, Opened(alice)])
  assert_false(rendered(after(reopened, [issued])).contains("SECRET"))
  let switched = after(creating.keep_for(bob), [Opened(bob)])
  assert_false(rendered(after(switched, [issued])).contains("SECRET"))
  assert_true(creating.keep_for(alice) == creating)
}

///|
test "a change asked for in an earlier visit refreshes the list" {
  let reopened = after(listed([]), [
    NameTyped("laptop"),
    CreateRequested,
    Closed,
    Opened(alice),
    Answered(2, Listed(Ok([]))),
  ])
  let (panel, effects) = reopened.update(issued)
  assert_true(effects is [List(_, visit=2)])
  assert_true(panel.visit is Some({ issued: None, tokens: Listed([]), .. }))
}

///|
test "a change answered while the list is loading is listed afterwards" {
  let reopened = after(listed([]), [
    NameTyped("laptop"),
    CreateRequested,
    Closed,
    Opened(alice),
  ])
  let (waiting, effects) = reopened.update(issued)
  assert_true(effects is [])
  let (again, effects) = waiting.update(Answered(2, Listed(Ok([]))))
  assert_true(effects is [List(_, visit=2)])
  // Once is enough.
  assert_true(again.update(Answered(2, Listed(Ok([token("new")])))).1 is [])
}

///|
test "a warning stays until the person acts on the tokens" {
  let shown = after(listed([token("a")]), [
    NameTyped("laptop"),
    CreateRequested,
    issued,
    RevokeRequested("a"),
    RevokeConfirmed,
    Answered(1, Revoked("a", Err(Unconfirmed))),
    Answered(1, Listed(Err(Unconfirmed))),
  ])
  let warning = "Couldn’t confirm that the token was revoked"
  for
    event in (
      [
        Answered(1, Copied("new", true)),
        Answered(1, Copied("new", false)),
        IssuedDismissed,
        RevokeRequested("new"),
      ] : Array[Event]) {
    assert_true(rendered(after(shown, [event])).contains(warning))
  }
  // The rows survive the failed listing, and so does focus inside them.
  assert_true(rendered(shown).contains(revoke_id("a")))
  let retried = after(shown, [RevokeRequested("a"), RevokeConfirmed])
  assert_false(rendered(retried).contains(warning))
}

///|
test "a failed listing keeps the warning and offers another try" {
  let panel = after(listed([]), [
    NameTyped("laptop"),
    CreateRequested,
    Answered(1, Created(Err(Unconfirmed))),
    Answered(1, Listed(Err(Unconfirmed))),
  ])
  let shown = rendered(panel)
  assert_true(shown.contains("Couldn’t confirm that the token was created"))
  assert_true(shown.contains("Couldn’t load your tokens"))
  // Without the list, nobody could tell whether the first one exists.
  assert_true(panel.update(CreateRequested).1 is [])
  assert_true(panel.update(ListRequested).1 is [List(_, visit=1), Focus(_)])
}

///|
test "revoking the token just created removes its secret" {
  let panel = after(listed([]), [
    NameTyped("laptop"),
    CreateRequested,
    issued,
    RevokeRequested("new"),
    RevokeConfirmed,
    Answered(1, Revoked("new", Ok(()))),
  ])
  assert_false(rendered(panel).contains("SECRET"))
}

///|
test "a copy is reported only for the secret on screen" {
  let shown = after(listed([]), [NameTyped("laptop"), CreateRequested, issued])
  assert_true(after(shown, [Answered(1, Copied("old", true))]) == shown)
  assert_true(
    rendered(after(shown, [Answered(1, Copied("new", true))])).contains(
      "Copied",
    ),
  )
  let (failed, effects) = shown.update(Answered(1, Copied("new", false)))
  assert_true(effects is [SelectSecret])
  assert_true(rendered(failed).contains("Couldn’t copy"))
}

///|
test "a shown secret does not outlive its account" {
  let shown = after(listed([]), [NameTyped("laptop"), CreateRequested, issued])
  assert_true(shown.keep_for(bob).visit is None)
  assert_true(shown.closed().visit is None)
}

///|
test "one request at a time" {
  let ready = after(listed([token("a")]), [NameTyped("laptop")])
  let (creating, effects) = ready.update(CreateRequested)
  assert_true(
    effects is [Create(account, { name: "laptop", .. }, visit=1)] &&
    account == alice,
  )
  for
    event in (
      [CreateRequested, ListRequested, RevokeRequested("a")] : Array[Event]) {
    let (next, effects) = creating.update(event)
    assert_true(next == creating && effects is [])
  }
}

///|
test "a blank name is refused before asking the server" {
  let (panel, effects) = listed([]).update(CreateRequested)
  assert_true(effects is [Focus(_)])
  assert_true(panel.visit is Some({ problem: Some(InvalidName), .. }))
}

///|
test "an unconfirmed creation shows what the server has instead of retrying" {
  let creating = after(listed([]), [NameTyped("laptop"), CreateRequested])
  let (panel, effects) = creating.update(Answered(1, Created(Err(Unconfirmed))))
  assert_true(effects is [List(_, visit=1)])
  let panel = after(panel, [Answered(1, Listed(Ok([token("new")])))])
  assert_true(
    panel.visit
    is Some(
      {
        tokens: Listed([_]),
        problem: Some(CreationUnconfirmed),
        activity: Idle,
        issued: None,
        ..
      },
    ),
  )
}

///|
test "revoking asks first, and a token already gone counts as revoked" {
  let asked = after(listed([token("a"), token("b")]), [RevokeRequested("a")])
  assert_true(asked.update(RevokeCancelled).1 is [Focus(_)])
  let (revoking, effects) = asked.update(RevokeConfirmed)
  assert_true(effects is [Revoke(_, "a", visit=1)])
  for answer in ([Ok(()), Err(NotFound)] : Array[Result[Unit, TokenFailure]]) {
    let panel = after(revoking, [Answered(1, Revoked("a", answer))])
    assert_true(panel.visit is Some({ tokens: Listed([{ id: "b", .. }]), .. }))
  }
  let (_, effects) = revoking.update(
    Answered(1, Revoked("a", Err(Unconfirmed))),
  )
  assert_true(effects is [List(_, visit=1), Focus(_)])
}

///|
test "an answer for another account closes the panel and checks the sign-in" {
  let creating = after(listed([]), [NameTyped("laptop"), CreateRequested])
  let (panel, effects) = creating.update(
    Answered(1, Created(Err(AccountChanged))),
  )
  assert_true(panel.visit is None && effects is [CheckAccount])
}
