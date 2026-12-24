///|
/// Every API request except sign-in itself, which Better Auth owns.
#export_name("respond_to_api_request")
pub fn respond_to_api_request(
  request : @http.Request,
  db : @d1.Database,
  sign_in : SignInLookup,
  site_origin : String,
) -> @js_async.Promise[@http.Response] {
  @js_async.Promise::from_async(() => {
    respond(request, db, sign_in, site_origin) catch {
      @access.Refused(refusal) => {
        let (status, code) = refusal.status_and_code()
        @http.Response::json(
          @protocol.encode_error_code(code),
          status~,
          headers=refusal.headers(),
        )
      }
      failure => raise failure
    }
  })
}

///|
async fn respond(
  request : @http.Request,
  db : @d1.Database,
  sign_in : SignInLookup,
  site_origin : String,
) -> @http.Response {
  let action = @access.Action::requested_by(
    verb=request.verb(),
    path=request.path(),
  )
  let authorized = identify_caller(request, db, sign_in).authorize(
    action,
    expected_account=request.header("X-Loomark-Account"),
    from_same_origin=request.header("Origin") == Some(site_origin),
  )
  if authorized.caller is TokenHolder(account, token) {
    @cli_tokens.AccountTokens(db, account.id).record_use(token, now=now())
  }
  perform(authorized, request, db)
}

///|
/// A bad token is refused even in a signed-in browser: only a request that
/// shows no credential at all is asked about its sign-in.
async fn identify_caller(
  request : @http.Request,
  db : @d1.Database,
  sign_in : SignInLookup,
) -> @access.Caller {
  match @access.Credential::shown_in(request.header("Authorization")) {
    NoCredential => {
      guard sign_in.account() is Some(account) else {
        raise @access.Refused(SignInRequired)
      }
      SignedIn(account)
    }
    CliTokenSecret(secret) => {
      guard @cli_tokens.find_usable(db, secret, now=now())
        is Some((account, token)) else {
        raise @access.Refused(InvalidToken)
      }
      TokenHolder(account, token)
    }
    Unrecognized => raise @access.Refused(InvalidToken)
  }
}

///|
async fn perform(
  authorized : @access.AuthorizedAction,
  request : @http.Request,
  db : @d1.Database,
) -> @http.Response {
  let account = authorized.caller.account()
  let documents = @document_store.AccountDocuments(db, account.id)
  let tokens = @cli_tokens.AccountTokens(db, account.id)
  match authorized.action {
    ShowAccount => @http.Response::json(account_json(authorized.caller))
    ReadDocuments(List) => list_documents(documents, request)
    ReadDocuments(Open(id)) => open_document(documents, id)
    ChangeDocument(id, change) =>
      change_document(documents, id, change, request)
    ListCliTokens => list_cli_tokens(tokens)
    ChangeCliTokens(Create) => create_cli_token(tokens, request)
    ChangeCliTokens(Revoke(id~)) => revoke_cli_token(tokens, id)
  }
}

///|
fn account_json(caller : @access.Caller) -> Json {
  match caller {
    SignedIn({ id, name, }) => { "id": Json(id.value()), "name": Json(name) }
    TokenHolder({ id, name, }, token) =>
      { "id": Json(id.value()), "name": Json(name), "token": token.encode() }
  }
}

///|
async fn read_json(
  request : @http.Request,
  max_bytes~ : Int32,
  if_larger~ : @access.Refusal,
) -> Json {
  let content_type = request.header("Content-Type").unwrap_or("")
  guard content_type.split(";").next().unwrap_or("").trim() ==
    "application/json" else {
    raise @access.Refused(JsonRequired)
  }
  let text = request.read_text(max_bytes~) catch {
    @http.BodyError::TooLarge => raise @access.Refused(if_larger)
    _ => raise @access.Refused(InvalidRequest)
  }
  @json.parse(text) catch {
    _ => raise @access.Refused(InvalidRequest)
  }
}

///|
fn now() -> @cli_token.Instant raise {
  guard @cli_token.Instant::parse(@env.now().to_double()) is Some(now) else {
    fail("this host has no usable clock")
  }
  now
}
