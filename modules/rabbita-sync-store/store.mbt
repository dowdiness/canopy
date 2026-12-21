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
  priv ids : @core.IdGen
  priv autosave_delay_ms : Int32
}

///|
pub fn[S, T] Store::Store(
  storage~ : S,
  transport~ : T,
  ids~ : @core.IdGen,
  autosave_delay_ms~ : Int32 = 300,
) -> Store[S, T] {
  { storage, transport, ids, autosave_delay_ms, }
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
      SaveDoc(req_id, doc) =>
        cmds.push(
          @cmd.perform(
            ok => emit({ response: DocSaved(req_id, doc.id, ok), }),
            async fn() noraise { storage.save_doc(doc) },
          ),
        )
      CommitFork(req_id, recovery, adopted) =>
        cmds.push(
          @cmd.perform(
            ok => {
              emit({
                response: ForkCommitted(req_id, adopted.id, recovery.id, ok),
              })
            },
            async fn() noraise { storage.commit_fork(recovery, adopted) },
          ),
        )
      DeleteDoc(req_id, id, account) =>
        cmds.push(
          @cmd.perform(ok => emit({ response: DocDeleted(req_id, id, ok), }), async fn() noraise {
            storage.delete_doc(id, account)
          }),
        )
      ResolveAccount =>
        cmds.push(
          @cmd.perform(r => emit({ response: AccountResolved(r), }), async fn() noraise {
            transport.resolve_account()
          }),
        )
      SignOut =>
        cmds.push(
          @cmd.perform(ok => emit({ response: LogoutCompleted(ok), }), async fn() noraise {
            transport.sign_out()
          }),
        )
      Discover(account) =>
        cmds.push(
          @cmd.perform(
            r => emit({ response: DiscoveryCompleted(account, r), }),
            async fn() noraise { transport.discover(account) },
          ),
        )
      FetchRemote(account, id, open_gen) =>
        cmds.push(
          @cmd.perform(
            r => emit({ response: RemoteFetched(account, id, r, open_gen), }),
            async fn() noraise { transport.fetch(account, id) },
          ),
        )
      Deliver(account, id, op) =>
        cmds.push(
          @cmd.perform(
            r => emit({ response: DeliveryCompleted(account, id, op.id, r), }),
            async fn() noraise { transport.deliver(account, id, op) },
          ),
        )
      ScheduleAutosave(id, seq) =>
        cmds.push(
          @cmd.delay(
            emit({ response: AutosaveElapsed(id, seq), }),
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

///|
/// Schedule the effects of a pure `Transition` and return the updated
/// workspace, domain events, and combined Rabbita command.
pub fn[S : @core.StorageDriver, T : @core.TransportDriver] Store::commit(
  self : Store[S, T],
  transition : @core.Transition,
  emit : @cmd.Emit[Msg],
) -> (@core.Workspace, Array[@core.Event], @cmd.Cmd) {
  (transition.workspace, transition.events, self.run(transition.io, emit))
}

///|
/// Apply a completed `Msg` response to the workspace and schedule follow-up I/O.
pub fn[S : @core.StorageDriver, T : @core.TransportDriver] Store::apply(
  self : Store[S, T],
  workspace : @core.Workspace,
  msg : Msg,
  emit : @cmd.Emit[Msg],
) -> (@core.Workspace, Array[@core.Event], @cmd.Cmd) {
  self.commit(workspace.apply_response(msg.response, ids=self.ids), emit)
}
