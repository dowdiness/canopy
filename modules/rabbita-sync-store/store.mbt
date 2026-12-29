///|
/// Opaque message carrying a completed I/O or timer response back to the store.
#derive(Eq, Debug)
struct Msg {
  response : @core.Response
}

///|
pub fn Msg::from_response(response : @core.Response) -> Msg {
  { response, }
}

///|
pub fn Msg::response(self : Msg) -> @core.Response {
  self.response
}

///|
/// Rabbita adapter that executes `IoEffect` values via injected drivers and
/// routes completed `Response` values back into `Workspace::apply_response`.
struct Store[S, T] {
  storage : S
  transport : T
  autosave_delay_ms : Int32
}

///|
pub fn[S, T] Store::Store(
  storage~ : S,
  transport~ : T,
  autosave_delay_ms~ : Int32,
) -> Store[S, T] {
  { storage, transport, autosave_delay_ms, }
}

///|
/// Start opening persistent storage.
pub fn[S : @core.StorageDriver, T] Store::open(
  self : Store[S, T],
  emit : @cmd.Emit[Msg],
) -> @cmd.Cmd {
  let storage = self.storage
  @cmd.perform(r => emit({ response: Opened(r), }), async fn() noraise {
    storage.open()
  })
}

///|
/// Convert a batch of pure `IoEffect` instructions into Rabbita commands.
pub fn[S : @core.StorageDriver, T : @core.TransportDriver] Store::run(
  self : Store[S, T],
  effects : Array[@core.IoEffect],
  emit : @cmd.Emit[Msg],
) -> @cmd.Cmd {
  let cmds : Array[@cmd.Cmd] = []
  let storage = self.storage
  let transport = self.transport
  for eff in effects {
    match eff {
      Write(id, expected~, record~) =>
        cmds.push(
          @cmd.perform(result => emit({ response: Written(id, result), }), async fn() noraise {
            storage.write(id, expected~, record~)
          }),
        )
      Reread =>
        cmds.push(
          @cmd.perform(stored => emit({ response: Reread(stored), }), async fn() noraise {
            storage.open()
          }),
        )
      ResolveAccount(check) =>
        cmds.push(
          @cmd.perform(r => emit({ response: AccountResolved(check, r), }), async fn() noraise {
            transport.resolve_account()
          }),
        )
      SignOut =>
        cmds.push(
          @cmd.perform(ok => emit({ response: LogoutCompleted(ok), }), async fn() noraise {
            transport.sign_out()
          }),
        )
      Discover(account, request) =>
        cmds.push(
          @cmd.perform(
            r => emit({ response: DiscoveryCompleted(request, r), }),
            async fn() noraise { transport.discover(account) },
          ),
        )
      Read(account, id, request) =>
        cmds.push(
          @cmd.perform(
            r => emit({ response: ReadCompleted(id, request, r), }),
            async fn() noraise { transport.fetch(account, id) },
          ),
        )
      Send(account, id, operation, request) =>
        cmds.push(
          @cmd.perform(
            r => emit({ response: SendCompleted(id, request, r), }),
            async fn() noraise { transport.deliver(account, id, operation) },
          ),
        )
      ScheduleAutosave(id, timer) =>
        cmds.push(
          @cmd.delay(
            emit({ response: AutosaveElapsed(id, timer), }),
            self.autosave_delay_ms,
          ),
        )
    }
  }
  @cmd.batch(cmds)
}

///|
priv suberror Watching {
  Watching(@cmd.Emit[Msg])
}

///|
/// Hear what other tabs store, for as long as the subscription is there.
pub fn[S : @core.StorageDriver, T] Store::changes(
  self : Store[S, T],
  emit : @cmd.Emit[Msg],
) -> @sub.Sub {
  let storage = self.storage
  @sub.custom_sub("sync-store.changes", Local, Watching(emit), (
    payload,
    scheduler,
  ) => {
    guard payload is Watching(emit) else { return None }
    let mut emit = emit
    let stop = storage.watch(id => {
      scheduler.queue_command(emit({ response: ChangedElsewhere(id), }))
    })
    Some({
      unload: _ => stop(),
      update_tagger: next => if next is Watching(next) { emit = next },
    })
  })
}
