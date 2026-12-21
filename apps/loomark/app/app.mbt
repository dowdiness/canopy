///|
const EDITING_HINT_KEY : String = "editing-document"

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
  let storage = @sync_browser.IndexedDbStorage(
    db_name="loomark",
    db_version=3,
    reset_before_version=3,
  )
  let store = @sync_store.Store(
    storage~,
    transport=@sync_browser.FetchTransport(
      origin~,
      account_header="X-Loomark-Account",
    ),
    ids=@sync_browser.browser_ids(),
    autosave_delay_ms=AUTOSAVE_IDLE_MS,
  )
  let remember_hint : (DocumentId) -> Cmd = id => {
    @cmd.effect(async fn() noraise {
      let _ = storage.put_entry(EDITING_HINT_KEY, id.value())
    })
  }
  // Loomark opens on the Document index, or on the document its URL names; a
  // page that embeds it opens the Editor.
  let screen = if embedded {
    Embedded
  } else {
    startup_screen(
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
            emit, initial_compact, first_document, screen,
          )
          let open_cmd = @cmd.perform(
            (pair : (Result[Array[Doc], OpenFailure], DocumentId?)) => {
              emit(StorageOpened(pair.0, pair.1))
            },
            async fn() noraise {
              let docs = @sync_core.StorageDriver::open(storage)
              let hint = match docs {
                Ok(_) =>
                  match storage.get_entry(EDITING_HINT_KEY) {
                    Some(raw) =>
                      Some(@sync_core.DocumentId::parse(raw)) catch {
                        _ => None
                      }
                    None => None
                  }
                Err(_) => None
              }
              (docs, hint)
            },
          )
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
            _ => {
              let (next, cmd, io) = update_with_io(
                model,
                msg,
                emit,
                editor,
                remember_hint~,
              )
              (next, batch([cmd, store.run(io, emit.map(m => Sync(m)))]))
            }
          }
        },
        subscriptions=(current, emit) => {
          subscriptions(
            current, emit, window, font_faces, fonts, viewport_subscription,
          )
        },
      )
      (view(model, emit, editor), () => emit(NotificationFocusReturn))
    },
  )
}
