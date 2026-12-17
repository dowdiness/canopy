///|
test "InMemoryTransport: two peers exchange messages" {
  let room = InMemoryRoom::new()
  let t_a = InMemoryTransport::new("alice", room)
  let t_b = InMemoryTransport::new("bob", room)
  let received : Array[Int32] = []
  SyncTransport::on_receive(t_b, fn(data) { received.push(data.length()) })
  let buf = Buffer()
  buf.write_string_utf16le("hello"[:])
  SyncTransport::send(t_a, buf.to_bytes())
  inspect(received.length(), content="1")
}

///|
test "InMemoryTransport: sender does not receive own message" {
  let room = InMemoryRoom::new()
  let t_a = InMemoryTransport::new("alice", room)
  let received : Array[Int32] = []
  SyncTransport::on_receive(t_a, fn(data) { received.push(data.length()) })
  let buf = Buffer()
  buf.write_string_utf16le("hello"[:])
  SyncTransport::send(t_a, buf.to_bytes())
  inspect(received.length(), content="0")
}

///|
test "InMemoryTransport: three peers broadcast" {
  let room = InMemoryRoom::new()
  let t_a = InMemoryTransport::new("alice", room)
  let t_b = InMemoryTransport::new("bob", room)
  let t_c = InMemoryTransport::new("carol", room)
  let b_msgs : Array[Int32] = []
  let c_msgs : Array[Int32] = []
  SyncTransport::on_receive(t_b, fn(data) { b_msgs.push(data.length()) })
  SyncTransport::on_receive(t_c, fn(data) { c_msgs.push(data.length()) })
  let buf = Buffer()
  buf.write_string_utf16le("from-alice"[:])
  SyncTransport::send(t_a, buf.to_bytes())
  inspect(b_msgs.length(), content="1")
  inspect(c_msgs.length(), content="1")
}

///|
test "InMemoryTransport: close unregisters peer" {
  let room = InMemoryRoom::new()
  let t_a = InMemoryTransport::new("alice", room)
  let t_b = InMemoryTransport::new("bob", room)
  let a_received : Array[Int32] = []
  SyncTransport::on_receive(t_a, fn(data) { a_received.push(data.length()) })
  SyncTransport::close(t_a)
  // Bob sends after alice closed — alice should not receive
  let buf = Buffer()
  buf.write_string_utf16le("after-close"[:])
  SyncTransport::send(t_b, buf.to_bytes())
  inspect(a_received.length(), content="0")
}

///|
test "InMemoryTransport: protocol message roundtrip" {
  let room = InMemoryRoom::new()
  let t_a = InMemoryTransport::new("alice", room)
  let t_b = InMemoryTransport::new("bob", room)
  let received_msgs : Array[@wire.SyncMessage] = []
  SyncTransport::on_receive(t_b, fn(data) {
    match @wire.decode_message(data) {
      Some(msg) => received_msgs.push(msg)
      None => ()
    }
  })
  SyncTransport::send(t_a, @wire.encode_message(PeerJoined("alice")))
  inspect(received_msgs.length(), content="1")
  inspect(received_msgs[0], content="PeerJoined(\"alice\")")
}
