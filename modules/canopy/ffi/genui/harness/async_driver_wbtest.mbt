///|
/// Package-level coverage for the deterministic async driver shell via its JS handle API.
fn async_driver_int(value : @js.Any, key : String) -> Int32 {
  value.get(key).cast()
}

///|
fn dummy_async_test_session() -> @genui_internal.SessionHandle {
  let raw = @js.object()
  raw.set(
    "inspect",
    @js.fn0(() => {
      let s = @js.object()
      s.set("closed", @js.any(true))
      s
    }),
  )
  raw.set(
    "commitTree",
    @js.fn2((_rev : Int32, _tree : @js.Any) => {
      @genui_internal.closed_session_error_js()
    }),
  )
  { raw, }
}

///|
fn chunk_opts(
  generation_id : Int32,
  base_revision : Int32,
  sequence : Int32,
  payload : String,
) -> @js.Any {
  let obj = @js.object()
  obj.set("generationId", @js.any(generation_id))
  obj.set("baseRevision", @js.any(base_revision))
  obj.set("sequence", @js.any(sequence))
  obj.set("payload", @js.any(payload))
  obj
}

///|
fn seq_opts(
  generation_id : Int32,
  base_revision : Int32,
  sequence : Int32,
) -> @js.Any {
  let obj = @js.object()
  obj.set("generationId", @js.any(generation_id))
  obj.set("baseRevision", @js.any(base_revision))
  obj.set("sequence", @js.any(sequence))
  obj
}

///|
async test "property: closing an async driver rejects late input without affecting another session" {
  let created_a = create_async_driver(dummy_async_test_session(), 1)
  let created_b = create_async_driver(dummy_async_test_session(), 1)
  let driver_a = created_a.get("driver")
  let driver_b = created_b.get("driver")
  let generation_a = async_driver_int(created_a, "generationId")
  let generation_b = async_driver_int(created_b, "generationId")
  assert_true(generation_a == generation_b)

  let _ = driver_a.call("queueChunk", [
    chunk_opts(generation_a, 1, 0, "<div>late</div>"),
  ])
  let _ = driver_a.call("close", [])
  let late : @js.Any = @js_async.run_promise(_ => {
    driver_a.call("resolveNext", []).as_promise()
  })
  assert_false(late.get("success").cast())
  assert_eq(late.get("error").get("code").to_str(), "DriverClosed")

  let _ = driver_b.call("queueChunk", [
    chunk_opts(generation_b, 1, 0, "<div>active</div>"),
  ])
  let active_chunk : @js.Any = @js_async.run_promise(_ => {
    driver_b.call("resolveNext", []).as_promise()
  })
  assert_true(active_chunk.get("success").cast())
  assert_eq(active_chunk.get("transition").get("kind").cast(), "chunk_accepted")
  assert_eq(active_chunk.get("transition").get("sequence").cast(), 0)
  let _ = driver_b.call("queueFinal", [seq_opts(generation_b, 1, 1)])
  let active_final : @js.Any = @js_async.run_promise(_ => {
    driver_b.call("resolveNext", []).as_promise()
  })
  assert_true(active_final.get("success").cast())
  assert_eq(active_final.get("transition").get("kind").cast(), "finalized")
  let stats = driver_b.call("stats", [])
  assert_true(stats.get("success").cast())
  assert_false(stats.get("abortObserved").cast())
  assert_eq(stats.get("commitCount").cast(), 0)

  let _ = driver_b.call("close", [])
}

///|
async test "closed settled continuation cannot dispatch late input" {
  let created = create_async_driver(dummy_async_test_session(), 1)
  let driver = created.get("driver")
  let generation_id = async_driver_int(created, "generationId")
  let _ = driver.call("queueChunk", [
    chunk_opts(generation_id, 1, 0, "<div>late</div>"),
  ])
  let waiter : @js_async.Promise[@js.Any] = driver
    .call("resolveNext", [])
    .as_promise()
  let _ = driver.call("close", [])
  let late : @js.Any = @js_async.run_promise(_ => waiter)
  assert_false(late.get("success").cast())
  assert_eq(late.get("error").get("code").to_str(), "DriverClosed")
  assert_eq(late.get("error").get("message").to_str(), "async driver is closed")
}

///|
async test "provider promise rejection is classified through Promise::wait" {
  let created = create_async_driver(dummy_async_test_session(), 1)
  let driver = created.get("driver")
  let generation_id = async_driver_int(created, "generationId")
  let provider_res = driver.call("createProvider", [
    seq_opts(generation_id, 1, 0),
  ])
  assert_true(provider_res.get("success").cast())
  let provider = provider_res.get("provider")
  let waiter : @js_async.Promise[@js.Any] = provider
    .call("wait", [])
    .as_promise()
  let _ = provider.call("reject", [@js.any("quota"), @js.any("provider quota")])
  let result = @js_async.run_promise(_ => waiter)
  assert_false(result.get("success").cast())
  assert_eq(result.get("error").get("code").cast(), "quota")
  assert_eq(result.get("error").get("message").cast(), "provider quota")
  let _ = driver.call("close", [])
}
