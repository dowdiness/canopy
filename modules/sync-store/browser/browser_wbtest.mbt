///|
extern "js" fn install_test_fetch(
  receipt : String,
  first : String,
  second : String,
  partial : String,
) -> Unit =
  #| (receipt, first, second, partial) => {
  #|   globalThis.__syncStoreTestFetch = globalThis.fetch;
  #|   globalThis.fetch = async url => {
  #|     const request = new URL(String(url));
  #|     if (request.hostname === "discovery.test") {
  #|       return new Response(request.search ? second : first, { status: 200 });
  #|     }
  #|     const body = request.hostname === "delivery.test" ? receipt : partial;
  #|     return new Response(
  #|       new ReadableStream({
  #|         start(controller) {
  #|           controller.enqueue(new TextEncoder().encode(body));
  #|           controller.error(new Error("interrupted response"));
  #|         },
  #|       }),
  #|       { status: 200 },
  #|     );
  #|   };
  #| }

///|
extern "js" fn restore_fetch() -> Unit =
  #| () => {
  #|   globalThis.fetch = globalThis.__syncStoreTestFetch;
  #|   delete globalThis.__syncStoreTestFetch;
  #| }

///|
test "account response decodes identity and distinguishes signed out from unavailable" {
  guard decode_account_result(200, "{\"id\":\"account\",\"name\":\"Writer\"}")
    is @core.AccountResult::Resolved(id, "Writer") else {
    fail("resolved account")
  }
  assert_eq(id.value(), "account")
  assert_true(decode_account_result(401, "") is @core.AccountResult::SignedOut)
  assert_true(
    decode_account_result(503, "") is @core.AccountResult::AccountUnavailable,
  )
  assert_true(
    decode_account_result(200, "{\"id\":\"\",\"name\":\"Writer\"}")
    is @core.AccountResult::AccountUnavailable,
  )
}

///|
async test "FetchTransport completes pagination and rejects interrupted bodies" {
  let first_id = "10000000-0000-4000-8000-000000000001"
  let second_id = "10000000-0000-4000-8000-000000000002"
  install_test_fetch(
    "{\"id\":\"\{first_id}\",\"operationId\":\"20000000-0000-4000-8000-000000000002\",\"revision\":1}",
    "{\"documents\":[{\"id\":\"\{first_id}\",\"revision\":1,\"deleted\":false,\"preview\":\"First\",\"changedAt\":1,\"path\":null}],\"next\":\"\{first_id}\"}",
    "{\"documents\":[{\"id\":\"\{second_id}\",\"revision\":2,\"deleted\":false,\"preview\":\"Second\",\"changedAt\":2,\"path\":null}],\"next\":null}",
    "{\"documents\":[{\"id\":\"\{first_id}\",\"revision\":1,\"deleted\":false,\"preview\":\"Partial\",\"changedAt\":1,\"path\":null}],\"next\":null}",
  )
  defer restore_fetch()
  let account = @protocol.AccountId::parse("account") catch {
    _ => abort("valid account")
  }
  let doc_id = @protocol.DocumentId::parse(first_id) catch {
    _ => abort("valid doc id")
  }
  let op_id = @protocol.OperationId::parse(
    "20000000-0000-4000-8000-000000000002",
  ) catch {
    _ => abort("valid op id")
  }
  let operation : @protocol.Operation = {
    id: op_id,
    change: Create(
      "exact text",
      @protocol.ChangeTime::parse(0.0) catch {
        _ => abort("valid time")
      },
      path=None,
    ),
  }
  let discovery_transport = FetchTransport(
    origin="https://discovery.test",
    account_header="X-Test-Account",
  )
  guard @core.TransportDriver::discover(discovery_transport, account)
    is @core.DiscoveryResult::Discovered(entries) else {
    fail("discovered documents")
  }
  assert_eq(entries.length(), 2)
  assert_eq(entries[0].document_id().value(), first_id)
  assert_eq(entries[1].document_id().value(), second_id)

  let delivery_transport = FetchTransport(
    origin="https://delivery.test",
    account_header="X-Test-Account",
  )
  assert_eq(
    @core.TransportDriver::deliver(
      delivery_transport, account, doc_id, operation,
    ),
    @core.DeliveryResult::Unavailable,
  )

  let interrupted_transport = FetchTransport(
    origin="https://interrupted.test",
    account_header="X-Test-Account",
  )
  assert_eq(
    @core.TransportDriver::discover(interrupted_transport, account),
    @core.DiscoveryResult::Unavailable,
  )
}
