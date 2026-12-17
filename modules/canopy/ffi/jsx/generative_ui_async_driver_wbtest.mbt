///|
/// Package-level coverage for the deterministic async driver shell.
fn async_driver_int(value : @js.Any, key : String) -> Int32 {
  value.get(key).cast()
}

///|
fn dummy_async_test_session() -> JsxSession {
  { state: Disposed, }
}

///|
async test "property: async driver disposal rejects late input without affecting another session" {
  let created_a = create_async_driver(dummy_async_test_session(), 1)
  let created_b = create_async_driver(dummy_async_test_session(), 1)
  let driver_a : AsyncDriver = created_a.get("driver").cast()
  let driver_b : AsyncDriver = created_b.get("driver").cast()
  let generation_a = async_driver_int(created_a, "generation_id")
  let generation_b = async_driver_int(created_b, "generation_id")
  assert_true(generation_a == generation_b)

  async_driver_queue_chunk(driver_a, generation_a, 1, 0, "<div>late</div>")
  dispose_async_driver(driver_a)
  let late = @js_async.run_promise(_ => async_driver_resolve_next(driver_a))
  assert_eq(late.get("kind").cast(), "driver_error")

  async_driver_queue_chunk(driver_b, generation_b, 1, 0, "<div>active</div>")
  let active_chunk = @js_async.run_promise(_ => {
    async_driver_resolve_next(driver_b)
  })
  assert_eq(active_chunk.get("kind").cast(), "chunk_accepted")
  assert_eq(active_chunk.get("sequence").cast(), 0)
  async_driver_queue_final(driver_b, generation_b, 1, 1)
  let active_final = @js_async.run_promise(_ => {
    async_driver_resolve_next(driver_b)
  })
  assert_eq(active_final.get("kind").cast(), "finalized")
  let stats = async_driver_stats(driver_b)
  assert_false(stats.get("abort_observed").cast())
  assert_eq(stats.get("commit_count").cast(), 0)

  dispose_async_driver(driver_b)
}

///|
async test "disposed settled continuation cannot dispatch late input" {
  let created = create_async_driver(dummy_async_test_session(), 1)
  let driver : AsyncDriver = created.get("driver").cast()
  let generation_id = async_driver_int(created, "generation_id")
  async_driver_queue_chunk(driver, generation_id, 1, 0, "<div>late</div>")
  let waiter = async_driver_resolve_next(driver)
  dispose_async_driver(driver)
  let late = @js_async.run_promise(_ => waiter)
  assert_eq(late.get("kind").cast(), "driver_error")
  assert_eq(late.get("reason").cast(), "async driver is disposed")
}

///|
async test "provider promise rejection is classified through Promise::wait" {
  let created = create_async_driver(dummy_async_test_session(), 1)
  let driver : AsyncDriver = created.get("driver").cast()
  let generation_id = async_driver_int(created, "generation_id")
  let provider_res = create_async_provider(driver, generation_id, 1, 0)
  let provider : AsyncProvider = provider_res.get("provider").cast()
  let waiter = async_provider_wait(provider)
  async_provider_reject(provider, "quota", "provider quota")
  let result = @js_async.run_promise(_ => waiter)
  assert_eq(result.get("kind").cast(), "provider_failed")
  assert_eq(result.get("code").cast(), "quota")
  assert_eq(result.get("reason").cast(), "provider quota")
  dispose_async_driver(driver)
}
