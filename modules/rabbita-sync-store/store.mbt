///|
/// Opaque message carrying a completed I/O or timer response back to the store.
#derive(Eq, Debug)
pub struct Msg {
  priv response : @core.Response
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
pub struct Store[S, T] {
  priv storage : S
  priv transport : T
  priv autosave_delay_ms : Int32
}

///|
pub fn[S, T] Store::Store(
  storage~ : S,
  transport~ : T,
  autosave_delay_ms~ : Int32 = 300,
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
  if effects.is_empty() {
    return @cmd.none
  }
  let cmds : Array[@cmd.Cmd] = []
  let storage = self.storage
  let transport = self.transport
  for eff in effects {
    match eff {
      Write(id, record) =>
        cmds.push(
          @cmd.perform(ok => emit({ response: Written(id, ok), }), async fn() noraise {
            storage.write(id, record)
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
  if cmds.length() == 1 {
    cmds[0]
  } else {
    @cmd.batch(cmds)
  }
}
