///|
#derive(Eq)
pub(all) enum Selection {
  Editing
  Selectable
  Blocked
}

///|
#derive(Eq)
pub(all) enum RowStatus {
  Saved
  Unsaved
}

///|
#derive(Eq)
pub(all) enum DeletionScope {
  ThisBrowser
  AllDevices
}

///|
#derive(Eq)
pub(all) enum DeletionAvailability {
  Available(DeletionScope)
  Blocked
  Pending
  Failed(DeletionScope)
}

///|
/// Whether the person waits for the document to open.
#derive(Eq)
pub(all) enum OpeningStatus {
  Idle
  Loading
  Retryable
}

///|
#derive(Eq)
struct Seed[Id] {
  docid : Id
  source : String
  selection : Selection
  deletion : DeletionAvailability
  status : RowStatus
  opening : OpeningStatus
}

///|
pub fn[Id] Seed::Seed(
  docid~ : Id,
  source~ : String,
  selection~ : Selection,
  deletion~ : DeletionAvailability,
  status~ : RowStatus,
  opening~ : OpeningStatus,
) -> Seed[Id] {
  { docid, source, selection, deletion, status, opening, }
}

///|
pub fn[Id] Seed::docid(self : Seed[Id]) -> Id {
  self.docid
}

///|
pub fn[Id] Seed::source(self : Seed[Id]) -> String {
  self.source
}

///|
pub fn[Id] Seed::deletion(self : Seed[Id]) -> DeletionAvailability {
  self.deletion
}

///|
pub fn[Id] Seed::selection(self : Seed[Id]) -> Selection {
  self.selection
}

///|
pub fn[Id] Seed::status(self : Seed[Id]) -> RowStatus {
  self.status
}

///|
pub fn[Id] Seed::opening(self : Seed[Id]) -> OpeningStatus {
  self.opening
}

///|
pub enum Intent[Id] {
  Create
  Select(Id)
  RequestDelete(Id)
  CancelDelete
  ConfirmDelete(Id)
}

///|
#derive(Eq)
priv struct Row[Id] {
  seed : Seed[Id]
  lead : @lead.DocumentLead
}

///|
#derive(Eq)
priv struct PresentedRow[Id] {
  row : Row[Id]
  ordinal : (Int32, Int32)?
}

///|
fn[Id] row_base_label(row : Row[Id]) -> String {
  let p = row.lead.primary
  if p == "" {
    "Empty document"
  } else {
    p
  }
}

///|
fn[Id] rows_presented(
  rows : @vector.Vector[Row[Id]],
) -> @vector.Vector[PresentedRow[Id]] {
  let values = rows.to_array()
  @vector.Vector(
    values.mapi((i, row) => {
      let base = row_base_label(row)
      let total = values.count_if(o => row_base_label(o) == base)
      let ordinal = if total == 1 {
        None
      } else {
        Some(
          (
            values
            .exact_view(end=i + 1)
            .count_if(o => row_base_label(o) == base),
            total,
          ),
        )
      }
      { row, ordinal, }
    })[:],
  )
}

///|
fn[Id] row_label(row : PresentedRow[Id]) -> String {
  let base = row_base_label(row.row)
  match row.ordinal {
    Some((n, total)) => "\{base} (\{n} of \{total})"
    None => base
  }
}

///|
fn[Id] delete_confirmation_label(row : PresentedRow[Id]) -> String {
  "Delete \"\{row_label(row)}\"?"
}

///|
fn[Id] delete_confirmation_description(row : PresentedRow[Id]) -> String {
  match row.row.seed.deletion {
    Available(AllDevices) | Failed(AllDevices) =>
      "This deletes the synchronized document on all your devices."
    Available(ThisBrowser) | Failed(ThisBrowser) =>
      "This removes the document from this browser."
    Blocked | Pending => abort("delete dialog without an available deletion")
  }
}

///|
fn status_view(
  status : RowStatus,
  deletion : DeletionAvailability,
  opening : OpeningStatus,
) -> @html.Html {
  match deletion {
    Pending =>
      @html.span(
        class="block text-xs text-lm-muted",
        attrs=@html.Attrs::build().role("status"),
        "Deleting",
      )
    Failed(_) =>
      @html.span(
        class="block text-xs text-lm-muted",
        attrs=@html.Attrs::build().role("status"),
        "Delete failed",
      )
    Available(_) | Blocked if opening is Loading =>
      @html.span(
        class="i-lucide-loader-circle ml-1 inline-block size-3.5 animate-spin align-[-0.15em] text-lm-muted motion-reduce:animate-none",
        attrs=@html.Attrs::build().role("status").aria_label("Loading document"),
        @html.nothing,
      )
    Available(_) | Blocked =>
      if status is Unsaved {
        @html.span(
          class="i-lucide-alert-circle ml-1 inline-block size-3.5 align-[-0.15em] text-lm-muted",
          attrs=@html.Attrs::build().role("img").aria_label("Not saved"),
          @html.nothing,
        )
      } else {
        @html.nothing
      }
  }
}

///|
fn[Id : Show] render_row(
  key : Id,
  presented : PresentedRow[Id],
  emit : @cmd.Emit[Intent[Id]],
  close : @cmd.Cmd,
) -> @html.Html {
  let row = presented.row
  let seed = row.seed
  let label = row_label(presented)
  let attrs = @html.Attrs::build()
  let children = [
    @html.div(
      class=if row.lead.form is @lead.DocumentLeadForm::Code {
        "overflow-hidden whitespace-pre-wrap break-words rounded bg-lm-surface px-1 font-lm-mono text-xs leading-5 [display:-webkit-box] [-webkit-box-orient:vertical] [-webkit-line-clamp:2]"
      } else {
        "overflow-hidden whitespace-pre-wrap break-words text-sm leading-5 font-medium text-lm-ink [display:-webkit-box] [-webkit-box-orient:vertical] [-webkit-line-clamp:2]"
      },
      row.lead.primary,
    ),
  ]
  if row.lead.description != "" {
    children.push(
      @html.div(
        class="mt-1 overflow-hidden whitespace-pre-wrap break-words text-xs leading-5 text-lm-muted [display:-webkit-box] [-webkit-box-orient:vertical] [-webkit-line-clamp:2]",
        row.lead.description,
      ),
    )
    ignore(attrs.aria_description(row.lead.description))
  }
  children.push(status_view(seed.status, seed.deletion, seed.opening))
  @sidebar.sidebar_menu_item([
    @sidebar.sidebar_menu_button(
      is_active=seed.selection is Editing,
      disabled=seed.selection is Blocked,
      aria_label=label,
      title=label,
      attrs~,
      class="loomark-document-row active:opacity-50",
      on_click=if seed.selection is Blocked {
        @cmd.none
      } else {
        @cmd.batch([emit(Select(key)), close])
      },
      style=[
        "height:auto;min-height:2.5rem;align-items:flex-start;padding-block:0.5rem;padding-inline-end:2.5rem",
      ],
      @html.div(class="min-w-0", children),
    ),
    @sidebar.sidebar_menu_action(
      id="loomark-delete-\{key}",
      disabled=!(seed.deletion is (Available(_) | Failed(_))),
      aria_label="Delete \"\{label}\"",
      title="Delete \"\{label}\"",
      class="loomark-sidebar-action loomark-delete-action",
      style=["width:2rem;height:2rem"],
      on_click=emit(RequestDelete(key)),
      @view.trash_icon("block size-4 shrink-0"),
    ),
  ])
}

///|
pub struct RecentDocumentsFeature {
  priv navigation : @rabbita.Val[@html.Html]
  priv dialog : @rabbita.Val[@html.Html]
}

///|
pub fn RecentDocumentsFeature::navigation(
  self : Self,
) -> @rabbita.Val[@html.Html] {
  self.navigation
}

///|
pub fn RecentDocumentsFeature::dialog(self : Self) -> @rabbita.Val[@html.Html] {
  self.dialog
}

///|
const DELETE_DIALOG_ID : String = "loomark-delete-document"

///|
/// Show the native delete confirmation dialog modal after the current render
/// commits the `<dialog>` element to the document.
pub fn show_delete_dialog() -> @cmd.Cmd {
  @dialog.show(DELETE_DIALOG_ID)
}

///|
fn[Id] render_delete_dialog(
  id : Id,
  row : PresentedRow[Id],
  on_intent : @cmd.Emit[Intent[Id]],
) -> @html.Html {
  let on_close = on_intent.map(value => {
    if value == "confirm" {
      ConfirmDelete(id)
    } else {
      CancelDelete
    }
  })
  @rui.alert_dialog(
    id=DELETE_DIALOG_ID,
    on_close~,
    attrs=@html.Attrs::build()
      .aria_labelledby("loomark-delete-document-title")
      .aria_describedby("loomark-delete-document-description"),
    [
      @rui.alert_dialog_header([
        @rui.alert_dialog_title(
          id="loomark-delete-document-title",
          delete_confirmation_label(row),
        ),
        @rui.alert_dialog_description(
          id="loomark-delete-document-description",
          delete_confirmation_description(row),
        ),
      ]),
      @html.form(
        method_="dialog",
        @rui.alert_dialog_footer([
          @rui.alert_dialog_cancel(value="cancel", "Cancel"),
          @rui.alert_dialog_action(value="confirm", "Delete document"),
        ]),
      ),
    ],
  )
}

///|
pub fn[Id : Eq + Hash + Show] build(
  input~ : @rabbita.Val[@vector.Vector[Seed[Id]]],
  visible~ : @rabbita.Val[Bool],
  can_create~ : @rabbita.Val[Bool],
  compact~ : @rabbita.Val[Bool],
  delete_target~ : @rabbita.Val[Id?],
  on_intent~ : @cmd.Emit[Intent[Id]],
  close_after_action~ : @cmd.Cmd,
) -> RecentDocumentsFeature {
  let rows = input.assoc_by(
    (_, seed) => {
      let lead = seed.map(s => s.source).map(@lead.extract)
      seed.map2(lead, (seed, lead) => { seed, lead, })
    },
    by=seed => seed.docid,
  )
  let empty = () => @rabbita.Val::constant(@html.nothing)
  let content = visible.switch_by(
    v => {
      if v {
        rows
        .map(rows_presented)
        .assoc_by(
          (key, row) => {
            row.map2(compact, (row, c) => {
              render_row(
                key,
                row,
                on_intent,
                if c {
                  close_after_action
                } else {
                  @cmd.none
                },
              )
            })
          },
          by=r => r.row.seed.docid,
        )
        .view(rs => {
          if rs.is_empty() {
            @html.div(
              class="px-3 py-6 text-sm text-lm-muted",
              attrs=@html.Attrs::build().role("status"),
              "No documents yet",
            )
          } else {
            @sidebar.sidebar_menu(rs.to_array())
          }
        })
      } else {
        empty()
      }
    },
    by=v => if v { "visible" } else { "hidden" },
  )
  let navigation = can_create.map3(compact, content, (can, c, content) => {
    @html.div(class="contents", [
      @sidebar.sidebar_header(
        style=["align-items:flex-end"],
        @sidebar.sidebar_menu_button(
          disabled=!can,
          aria_label="New document",
          title="New document",
          class="loomark-new-document",
          style=["width:2rem;height:2rem;justify-content:center;padding:0"],
          on_click=@cmd.batch([
            on_intent(Create),
            if c {
              close_after_action
            } else {
              @cmd.none
            },
          ]),
          @view.square_pen_icon("pointer-events-none block size-4 shrink-0"),
        ),
      ),
      @sidebar.sidebar_content(
        @sidebar.sidebar_group(@sidebar.sidebar_group_content(content)),
      ),
    ])
  })
  let dialog = delete_target.switch_by(
    target => {
      match target {
        None => empty()
        Some(id) =>
          rows
          .map(rows_presented)
          .map(rs => rs.iter().find_first(r => r.row.seed.docid == id))
          .view(row => {
            match row {
              Some(row) => render_delete_dialog(id, row, on_intent)
              None => @html.nothing
            }
          })
      }
    },
    by=t => {
      match t {
        Some(id) => "confirm-\{id}"
        None => "closed"
      }
    },
  )
  { navigation, dialog, }
}
