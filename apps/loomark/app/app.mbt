///|
const EDITING_HINT_KEY : String = "loomark:editing-document"

///|
extern "js" fn ffi_local_storage_get(key : String) -> String =
  #| (key) => { try { const v = globalThis.localStorage?.getItem(key); return typeof v === "string" ? v : ""; } catch { return ""; } }

///|
extern "js" fn ffi_local_storage_set(key : String, value : String) -> Unit =
  #| (key, value) => { try { globalThis.localStorage?.setItem(key, value); } catch {} }

///|
fn read_editing_hint() -> DocumentId? {
  let raw = ffi_local_storage_get(EDITING_HINT_KEY)
  if raw.is_empty() {
    None
  } else {
    Some(@sync_core.DocumentId::parse(raw)) catch {
      _ => None
    }
  }
}

///|
pub fn app() -> Val[Html] {
  let editor = MarkdownEditor::MarkdownEditor(EDITOR_TEXT_ID)
  // Resolve stable browser handles once at the composition boundary.
  let window = @dom.window()
  let initial_compact = compact_viewport(window.inner_width())
  // A page that embeds Loomark introduces it with its own invitation, so the
  // editor opens empty there and leaves Text's Japanese face until it is needed.
  let embedded = @browser.window_is_framed(window)
  let first_document = if embedded {
    NewDocument
  } else {
    Example(@examples.welcome_source())
  }
  let font_faces = @browser.document_font_faces(@dom.document())
  let fonts = @browser.document_fonts(@dom.document())
  let origin = @base_uri.origin_of_base_uri(window.current_url())
  let store = @sync_store.Store(
    storage=@sync_browser.IndexedDbStorage(db_name="loomark"),
    transport=@sync_browser.FetchTransport(
      origin~,
      account_header="X-Loomark-Account",
    ),
    autosave_delay_ms=AUTOSAVE_IDLE_MS,
  )
  // Loomark opens on the Document index, or on the document its URL names; a
  // page that embeds it opens the Editor.
  let place = if embedded {
    Embedded(None)
  } else {
    startup_place(
      try @url.parse(window.current_url()) catch {
        _ => None
      } noraise {
        url => Some(url)
      },
    )
  }
  if !embedded {
    load_writing_face(window, font_faces)
  }
  let viewport_subscription = if window.get_visual_viewport() is Some(viewport) &&
    @dom.document().get_document_element() is Some(root) &&
    root.to_html_element() is Some(root) {
    @viewport.visual_viewport_subscription(window, viewport, root)
  } else {
    @sub.none
  }
  @rui.sonner_host(
    max_toasts=1,
    position="bottom-left",
    class="loomark-notifications",
    build=toasts => {
      let (model, emit) = @rabbita.create_state_with_init(
        init=emit => {
          let (model, cmd) = initial_state(
            emit,
            initial_compact,
            first_document,
            place,
            initial_hint=read_editing_hint(),
          )
          let open_cmd = store.open(emit.map(m => Sync(m)))
          (model, batch([cmd, open_cmd]))
        },
        update=(model, msg, emit) => {
          match msg {
            Notify(message) =>
              (model, toasts.show(title=message, variant=ToastDestructive))
            NotificationFocusReturn =>
              (
                model,
                match model.page {
                  Editing(editing) => focus_editor_after_render(editing.mode)
                  _ => none
                },
              )
            _ =>
              model.update(msg, {
                emit,
                editor,
                now: @sync_browser.now_change_time,
                ids: @sync_browser.browser_ids(),
                run: io => store.run(io, emit.map(m => Sync(m))),
                remember: id => {
                  @cmd.effect(() => {
                    ffi_local_storage_set(EDITING_HINT_KEY, id.value())
                  })
                },
              })
          }
        },
        subscriptions=(current, emit) => {
          @sub.batch([
            store.changes(emit.map(m => Sync(m))),
            subscriptions(
              current, emit, window, font_faces, fonts, viewport_subscription,
            ),
          ])
        },
      )
      (view(model, emit, editor), () => emit(NotificationFocusReturn))
    },
  )
}
