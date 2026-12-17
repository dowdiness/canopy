///|
test "integration: two hubs sync via InMemoryTransport" {
  let room = InMemoryRoom::new()
  let hub_a = EphemeralHub::new("alice")
  let hub_b = EphemeralHub::new("bob")
  let t_a = InMemoryTransport::new("alice", room)
  let t_b = InMemoryTransport::new("bob", room)
  // Wire: when alice sends ephemeral, bob applies
  SyncTransport::on_receive(t_b, fn(data) {
    match @wire.decode_message(data) {
      Some(EphemeralUpdate(ns, payload)) => hub_b.apply(ns, payload)
      _ => ()
    }
  })
  // Alice sets presence and sends
  hub_a.set_presence("Alice", "#ff0000", Active)
  let presence_bytes = hub_a.encode(Presence)
  SyncTransport::send(
    t_a,
    @wire.encode_message(EphemeralUpdate(Presence, presence_bytes)),
  )
  // Bob should see alice's presence
  let peers = hub_b.get_online_peers()
  inspect(peers.length(), content="1")
  inspect(peers[0].display_name, content="Alice")
}
