///|
test "upgrade_storage_record upgrades v1 source and replica records with changed_at 0" {
  let id = "11111111-1111-4111-8111-111111111111"
  let src_key = "source/v1/" + id
  let v1_source = Json::object({
    "document_id": Json::string(id),
    "text": Json::string("# Old source\n"),
  }).stringify()
  let upgraded_source = match upgrade_storage_record(1, src_key, v1_source) {
    Some(s) => s
    None => fail("expected v1 source to upgrade")
  }
  let parsed_source = match decode_storage_entry(src_key, upgraded_source) {
    Some(doc) => doc
    None => fail("expected upgraded source to decode")
  }
  assert_eq(parsed_source.text, "# Old source\n")
  assert_eq(parsed_source.changed_at.value(), 0.0)
  // Already v2 returns None
  assert_true(upgrade_storage_record(2, src_key, upgraded_source) is None)

  // v1 replica without changed_at
  let rep_key = "replica/9/account-a/" + id
  let rep_text = "Old replica"
  let header = Json::object({
    "account_id": Json::string("account-a"),
    "document_id": Json::string(id),
    "generation": Json::number(0.0),
    "state": Json::object({
      "kind": Json::string("live"),
      "current": Json::number(0.0),
      "baseline": Json::object({ "kind": Json::string("missing") }),
      "phase": Json::object({ "kind": Json::string("ready") }),
    }),
    "recovery_document_id": Json::null(),
    "text_lengths": Json::array([Json::number(rep_text.length().to_double())]),
  }).stringify()
  let v1_replica = "loomark-replica\n" +
    header.length().to_string() +
    "\n" +
    header +
    rep_text
  let upgraded_replica = match upgrade_storage_record(1, rep_key, v1_replica) {
    Some(s) => s
    None => fail("expected v1 replica to upgrade")
  }
  assert_true(upgraded_replica.contains("\"changed_at\":0"))
  let parsed_replica = match decode_storage_entry(rep_key, upgraded_replica) {
    Some(doc) => doc
    None => fail("expected upgraded replica to decode")
  }
  assert_eq(parsed_replica.text, rep_text)
  assert_eq(parsed_replica.changed_at.value(), 0.0)
}
