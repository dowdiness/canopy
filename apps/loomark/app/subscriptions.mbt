///|
const READING_FACE_IDLE_TIMEOUT_MS : Int32 = 2000

///|
priv enum Attachment[C] {
  AwaitingRender
  Attached(C)
  Detached
}

///|
priv struct AfterRender[C] {
  mut state : Attachment[C]
  release : (C) -> Unit
}

///|
fn[C] AfterRender::AfterRender(
  scheduler : &@cmd.Scheduler,
  attach : (AfterRender[C]) -> C?,
  release~ : (C) -> Unit,
) -> AfterRender[C] {
  let conn = { state: AwaitingRender, release, }
  scheduler.add(
    @cmd.custom_cmd(kind=@cmd.after_render, _ => {
      if conn.state is AwaitingRender {
        conn.state = match attach(conn) {
          Some(c) => Attached(c)
          None => Detached
        }
      }
    }),
  )
  conn
}

///|
fn[C] AfterRender::after_render(
  self : AfterRender[C],
  scheduler : &@cmd.Scheduler,
  action : (C) -> Unit,
) -> Unit {
  scheduler.add(
    @cmd.custom_cmd(kind=@cmd.after_render, _ => {
      if self.state is Attached(c) {
        action(c)
      }
    }),
  )
}

///|
fn[C] AfterRender::with_attached(
  self : AfterRender[C],
  action : (C) -> Unit,
) -> Unit {
  if self.state is Attached(c) {
    action(c)
  }
}

///|
fn[C] AfterRender::detach(self : AfterRender[C]) -> Unit {
  let prev = self.state
  self.state = Detached
  if prev is Attached(c) {
    (self.release)(c)
  }
}

///|
priv suberror AppSub {
  ReadingFace(String)
  WritingFocus(@editor.EditorState, Bool)
  TextPlacement(@viewport.TextPlacement)
  PreviewAnchor
  SplitFollow(@editor.EditorState)
  PageRestore(Cmd)
}

///|
fn[C] after_render_sub(
  key : String,
  payload : AppSub,
  attach : (AfterRender[C], &@cmd.Scheduler) -> C?,
  release~ : (C) -> Unit,
  on_update~ : (AfterRender[C], &@cmd.Scheduler, Error) -> Unit = (_, _, _) => {
    ()
  },
) -> @sub.Sub {
  @sub.custom_sub(key, @sub.Scope::Local, payload, (_, scheduler) => {
    let conn = AfterRender(scheduler, conn => attach(conn, scheduler), release~)
    Some({
      unload: _ => conn.detach(),
      update_tagger: next => on_update(conn, scheduler, next),
    })
  })
}

///|
fn subscriptions(
  model : Model,
  emit : Emit[Msg],
  window : @dom.Window,
  font_faces : @browser.FontFaceSet,
  fonts : @dom.EventTarget,
  viewport : @sub.Sub,
) -> @sub.Sub {
  @sub.batch([
    viewport,
    match (model.screen, model.page) {
      (Embedded, _) => @sub.none
      (screen, Editing(_)) =>
        @sub.batch([
          model.index.subscriptions(fonts, emit.map(msg => IndexMsg(msg))),
          if screen is Browsing(_) {
            @sub.on_url_request(request => emit(UrlRequested(request)))
          } else {
            @sub.none
          },
          @sub.on_url_changed(url => emit(UrlChanged(url))),
        ])
      _ => @sub.on_url_changed(url => emit(UrlChanged(url)))
    },
    match model.page {
      Editing(editing) if editing.mode != Preview =>
        writing_focus_subscription(
          editing.activation.generation,
          model.focus_mode,
          editing.preview,
        )
      _ => @sub.none
    },
    match model.active_doc() {
      Some(doc) => reading_face_subscription(window, font_faces, doc.text)
      None => @sub.none
    },
    match model.page {
      Editing(editing) =>
        text_placement_subscription(
          editing.text_placement(),
          emit(PaneEngaged(TextPane)),
          editing.activation.generation,
          model.compact,
        )
      _ => @sub.none
    },
    @sub.on_resize(vp => emit(ViewportChanged(vp.width))),
    @sub.on_visibility_change(hidden => emit(VisibilityChanged(hidden))),
    @sub.on_key_down(key => {
      if key.key() == "Escape" && !key.is_composing() {
        emit(EscapePressed)
      } else {
        none
      }
    }),
    page_restore_subscription(emit(PageRestored)),
    match model.page {
      Editing(editing) if editing.mode.reading_pane() is PreviewPane &&
        editing.reading_anchor is Some(anchor) &&
        editing.preview.preview_shows_blocks() =>
        preview_anchor_subscription(
          anchor,
          emit(PaneEngaged(PreviewPane)),
          editing.activation.generation,
          model.compact,
        )
      _ => @sub.none
    },
    match model.page {
      Editing({ mode: Split(reading~), .. } as editing) =>
        split_follow_subscription(
          reading,
          editing.activation.generation,
          model.compact,
          editing.preview,
        )
      _ => @sub.none
    },
  ])
}

///|
fn EditingDocument::text_placement(self : Self) -> @viewport.TextPlacement {
  match (self.mode.reading_pane(), self.reading_anchor) {
    (TextPane, Some(anchor)) => HoldAnchor(anchor)
    (TextPane, None) => RevealCaret
    (PreviewPane, _) => FollowPreview
  }
}

///|
fn page_restore_subscription(command : Cmd) -> @sub.Sub {
  @sub.custom_sub(
    "loomark.page-restored",
    @sub.Scope::Local,
    AppSub::PageRestore(command),
    (payload, scheduler) => {
      guard payload is AppSub::PageRestore(command) else { return None }
      let mut cmd = command
      let stop = listen_for_page_restore(() => scheduler.queue_command(cmd))
      Some({
        unload: _ => stop(),
        update_tagger: next => {
          if next is AppSub::PageRestore(next) {
            cmd = next
          }
        },
      })
    },
  )
}

///|
fn reading_face_subscription(
  window : @dom.Window,
  faces : @browser.FontFaceSet,
  text : String,
) -> @sub.Sub {
  @sub.custom_sub(
    "loomark.reading-face",
    @sub.Scope::Local,
    AppSub::ReadingFace(text),
    (payload, _) => {
      guard payload is AppSub::ReadingFace(text) else { return None }
      let mut active = true
      let mut loaded = text
      fn load_when_idle(text : String) -> Unit {
        @browser.when_font_faces_ready(faces, () => {
          @browser.request_idle(window, READING_FACE_IDLE_TIMEOUT_MS, () => {
            guard active else { return }
            let chars = @fonts.distinct_characters(text)
            for font in @fonts.reading_faces() {
              @browser.load_font_faces(faces, font, chars)
            }
          })
        })
      }

      load_when_idle(text)
      Some({
        unload: _ => active = false,
        update_tagger: payload => {
          guard payload is AppSub::ReadingFace(next) &&
            !physical_equal(next, loaded) else {
            return
          }
          loaded = next
          load_when_idle(next)
        },
      })
    },
  )
}

///|
fn writing_focus_subscription(
  activation : Int32,
  focus_mode : Bool,
  preview : @editor.EditorState,
) -> @sub.Sub {
  let mut prev_preview = preview
  let mut dims = focus_mode
  after_render_sub(
    "loomark.writing-focus(\{activation})",
    AppSub::WritingFocus(preview, focus_mode),
    (conn, _) => {
      guard editor_text_area() is Some(area) &&
        @dom.document()
        .get_element_by_id(WRITING_FOCUS_LAYER_ID)
        .to_option()
        .bind(@dom.Element::to_html_element)
        is Some(layer) else {
        report_browser_error(
          "Loomark rendered no text area and writing-focus layer:",
          @js.any(activation),
        )
        return None
      }
      Some(
        @writing_focus_browser.connect(area, layer, dims~, on_failure=err => {
          report_browser_error("Loomark could not update writing focus:", err)
          conn.detach()
        }) catch {
          @js.JsError(err) => {
            report_browser_error(
              "Loomark could not connect writing focus:", err,
            )
            return None
          }
        },
      )
    },
    release=focus => focus.disconnect(),
    on_update=(conn, scheduler, payload) => {
      guard payload is AppSub::WritingFocus(next, focus_mode) else { return }
      dims = focus_mode
      conn.with_attached(focus => focus.set_dims(focus_mode))
      if prev_preview != next {
        prev_preview = next
        conn.after_render(scheduler, focus => focus.refresh())
      }
    },
  )
}

///|
fn text_placement_subscription(
  placement : @viewport.TextPlacement,
  scrolled_away : Cmd,
  activation : Int32,
  compact : Bool,
) -> @sub.Sub {
  let mut placement = placement
  after_render_sub(
    "loomark.text-placement(\{activation},\{compact})",
    AppSub::TextPlacement(placement),
    (conn, scheduler) => {
      guard editor_text_area() is Some(area) else { return None }
      let stop = @viewport.expose_scroll_top_to_styles(area)
      let placing = @viewport.place_text_area(area, placement, () => {
        conn.with_attached(_ => scheduler.add(scrolled_away))
      })
      Some((placing, stop))
    },
    release=pair => {
      pair.0.disconnect()
      (pair.1)()
    },
    on_update=(conn, scheduler, payload) => {
      guard payload is AppSub::TextPlacement(next) && next != placement else {
        return
      }
      placement = next
      match next {
        HoldAnchor(_) =>
          conn.after_render(scheduler, pair => pair.0.place(placement))
        RevealCaret | FollowPreview =>
          conn.with_attached(pair => pair.0.place(next))
      }
    },
  )
}

///|
fn preview_anchor_subscription(
  anchor : @viewport.ReadingAnchor,
  scrolled_away : Cmd,
  activation : Int32,
  compact : Bool,
) -> @sub.Sub {
  after_render_sub(
    "loomark.preview-anchor(\{activation},\{compact},\{anchor.offset},\{anchor.top})",
    AppSub::PreviewAnchor,
    (conn, scheduler) => {
      guard editor_preview_scroll() is Some(scroll) else { return None }
      Some(
        @viewport.hold_preview_anchor(scroll, anchor, () => {
          conn.with_attached(_ => scheduler.add(scrolled_away))
        }),
      )
    },
    release=release => release(),
  )
}

///|
fn split_follow_subscription(
  reading : ScrollPane,
  activation : Int32,
  compact : Bool,
  preview : @editor.EditorState,
) -> @sub.Sub {
  let mut prev_preview = preview
  after_render_sub(
    "loomark.split-follow(\{reading.name()},\{activation},\{compact})",
    AppSub::SplitFollow(preview),
    (_, _) => {
      guard editor_text_area() is Some(area) &&
        editor_preview_scroll() is Some(scroll) else {
        return None
      }
      Some(
        match reading {
          TextPane => @viewport.follow_text_in_preview(area, scroll)
          PreviewPane => @viewport.follow_preview_in_text(scroll, area)
        },
      )
    },
    release=following => following.disconnect(),
    on_update=(conn, scheduler, payload) => {
      guard payload is AppSub::SplitFollow(next) && prev_preview != next else {
        return
      }
      prev_preview = next
      conn.after_render(scheduler, following => following.resync())
    },
  )
}
