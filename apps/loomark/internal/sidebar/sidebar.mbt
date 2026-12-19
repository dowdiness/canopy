///|
#derive(Eq)
priv struct SidebarState {
  collapsed : Bool
  mobile_open : Bool
}

///|
priv enum SidebarMessage {
  ToggleCollapsed
  SetCollapsed(Bool)
  ToggleMobile
  SetMobile(Bool)
}

///|
pub struct SidebarScope {
  priv collapsed : Bool
  priv mobile_open : Bool
  priv toggle_collapsed : @cmd.Cmd
  priv toggle_mobile : @cmd.Cmd
  priv close_mobile : @cmd.Cmd
}

///|
const UiBase : String = "box-sizing:border-box;font-family:Inter,ui-sans-serif,system-ui,-apple-system,BlinkMacSystemFont,\"Segoe UI\",sans-serif;-webkit-font-smoothing:antialiased;text-rendering:optimizeLegibility"

///|
const UiBox : String = "box-sizing:border-box"

///|
const UiTransition : String = "transition:color 150ms ease,background-color 150ms ease,border-color 150ms ease,box-shadow 150ms ease,opacity 150ms ease,transform 150ms ease"

///|
const UiDisabled : String = "cursor:not-allowed;pointer-events:none;opacity:0.5"

///|
const ButtonBaseStyle : String = "display:inline-flex;flex-shrink:0;align-items:center;justify-content:center;gap:var(--rui-button-gap,0.5rem);--rui-button-base-bg:transparent;--rui-button-base-fg:var(--rui-foreground,oklch(0.145 0 0));--rui-button-base-border:transparent;--rui-button-base-shadow:none;--rui-button-padding-inline:0;--rui-button-icon-size:1rem;border-style:solid;border-color:var(--rui-button-border,var(--rui-button-base-border,transparent));border-width:var(--rui-control-border-width,1px);border-radius:var(--rui-control-radius,calc(var(--rui-radius,0.625rem) - 0.125rem));margin:0;padding-block:0;padding-inline:var(--rui-button-padding-inline);background:var(--rui-button-bg,var(--rui-button-base-bg,transparent));background-clip:padding-box;color:var(--rui-button-fg,var(--rui-button-base-fg,currentColor));box-shadow:var(--rui-button-shadow,var(--rui-button-base-shadow,none));font-size:0.875rem;line-height:1.25rem;font-weight:500;white-space:nowrap;cursor:pointer;user-select:none;appearance:none;-webkit-appearance:none;outline:none;vertical-align:middle"

///|
const SidebarProviderStyle : String = "position:relative;display:flex;width:100%;min-height:100svh;align-items:stretch;background:var(--rui-sidebar-wrapper-background,var(--rui-background,oklch(1 0 0)));color:var(--rui-foreground,oklch(0.145 0 0))"

///|
const SidebarShellStyle : String = "position:relative;min-width:0;align-self:stretch;flex:none;order:0;transition:width 190ms cubic-bezier(0.77,0,0.175,1)"

///|
const SidebarBaseStyle : String = "position:relative;display:flex;min-width:0;flex-direction:column;flex-shrink:0;overflow:visible;background:var(--rui-sidebar,oklch(0.985 0 0));color:var(--rui-sidebar-foreground,var(--rui-foreground,oklch(0.145 0 0)));border-right:1px solid var(--rui-sidebar-border,var(--rui-border,oklch(0.922 0 0)));will-change:transform,opacity;transition:width 190ms cubic-bezier(0.77,0,0.175,1),transform 190ms cubic-bezier(0.77,0,0.175,1),opacity 190ms cubic-bezier(0.23,1,0.32,1)"

///|
const SidebarDesktopStyle : String = "position:absolute;top:0;bottom:0;left:0;z-index:10;width:var(--rui-sidebar-current-width,var(--rui-sidebar-width,16rem))"

///|
const SidebarDesktopClosedStyle : String = "opacity:0;transition:width 140ms cubic-bezier(0.77,0,0.175,1),transform 140ms cubic-bezier(0.77,0,0.175,1),opacity 100ms cubic-bezier(0.23,1,0.32,1);transform:translateX(-100%)"

///|
const SidebarMobileLayerStyle : String = "position:fixed;inset:0;width:auto;height:auto;max-width:none;max-height:none;margin:0;border:0;padding:0;background:transparent;color:inherit;overflow:visible;pointer-events:none;transition:display 200ms,overlay 200ms;transition-behavior:allow-discrete"

///|
const SidebarMobileStyle : String = "position:fixed;top:0;bottom:0;left:0;z-index:1;width:min(var(--rui-sidebar-width-mobile,18rem),calc(100vw - 2rem));max-width:100vw;margin:0;border-block:0;padding:0;overflow:hidden;pointer-events:auto;outline:none;box-shadow:0 16px 48px rgb(0 0 0 / 0.22);transition:transform 200ms ease-in-out,opacity 200ms ease-in-out"

///|
const SidebarOverlayStyle : String = "position:fixed;inset:0;z-index:0;background:rgb(0 0 0 / 0.5);opacity:var(--rui-sidebar-overlay-opacity,0);visibility:var(--rui-sidebar-overlay-visibility,hidden);pointer-events:var(--rui-sidebar-overlay-pointer-events,none);transition:opacity 200ms ease,visibility 0s linear var(--rui-sidebar-overlay-visibility-delay,200ms)"

///|
const SidebarOverlayOpenStyle : String = "--rui-sidebar-overlay-opacity:1;--rui-sidebar-overlay-visibility:visible;--rui-sidebar-overlay-pointer-events:auto;--rui-sidebar-overlay-visibility-delay:0s"

///|
const SidebarOverlayClosedStyle : String = "--rui-sidebar-overlay-opacity:0;--rui-sidebar-overlay-visibility:hidden;--rui-sidebar-overlay-pointer-events:auto;--rui-sidebar-overlay-visibility-delay:200ms"

///|
const SidebarHeaderFooterStyle : String = "display:flex;min-width:0;flex-direction:column;gap:0.5rem;padding:0.5rem;overflow:hidden"

///|
const SidebarContentStyle : String = "display:flex;min-width:0;min-height:0;flex:1;flex-direction:column;gap:0.5rem;overflow-x:hidden;overflow-y:var(--rui-sidebar-content-overflow-y,auto);scrollbar-width:none"

///|
const SidebarGroupStyle : String = "position:relative;display:flex;min-width:0;flex-direction:column;padding:0.5rem"

///|
const SidebarGroupContentStyle : String = "min-width:0;width:100%;font-size:0.875rem;line-height:1.25rem"

///|
const SidebarMenuStyle : String = "display:flex;min-width:0;width:100%;flex-direction:column;gap:0.25rem;margin:0;padding:0;list-style:none"

///|
const SidebarMenuItemStyle : String = "position:relative;display:block;min-width:0"

///|
const SidebarMenuButtonStyle : String = "display:flex;width:var(--rui-sidebar-item-collapse-width,100%);height:var(--rui-sidebar-item-collapse-height,2rem);min-width:0;align-items:center;justify-content:var(--rui-sidebar-item-justify-content,flex-start);gap:var(--rui-sidebar-item-collapse-gap,0.5rem);border:1px solid transparent;border-color:var(--rui-sidebar-item-border,var(--rui-sidebar-item-base-border,transparent));border-radius:calc(var(--rui-radius,0.625rem) - 0.125rem);margin:0;padding-inline-start:0.5rem;padding-inline-end:var(--rui-sidebar-item-local-padding-end,var(--rui-sidebar-item-padding-end,0.5rem));background:var(--rui-sidebar-item-bg,var(--rui-sidebar-item-base-bg,transparent));color:var(--rui-sidebar-item-fg,var(--rui-sidebar-item-base-fg,inherit));box-shadow:var(--rui-sidebar-item-shadow,var(--rui-sidebar-item-base-shadow,none));font-size:var(--rui-sidebar-item-collapse-font-size,var(--rui-sidebar-item-base-font-size,0.875rem));line-height:1.25rem;font-weight:var(--rui-sidebar-item-font-weight,var(--rui-sidebar-item-base-font-weight,400));text-align:start;text-decoration:none;white-space:nowrap;cursor:pointer;outline-offset:2px;overflow:hidden;appearance:none;-webkit-appearance:none;transition:width 200ms linear,height 200ms linear,gap 200ms linear,padding 200ms linear,font-size 150ms ease,color 150ms ease,background-color 150ms ease,border-color 150ms ease,box-shadow 150ms ease"

///|
const SidebarMenuButtonActiveStyle : String = "--rui-sidebar-item-base-bg:var(--rui-sidebar-accent,var(--rui-accent,oklch(0.97 0 0)));--rui-sidebar-item-base-fg:var(--rui-sidebar-accent-foreground,var(--rui-accent-foreground,var(--rui-foreground,oklch(0.145 0 0))));--rui-sidebar-item-base-font-weight:500"

///|
const SidebarMenuActionStyle : String = "position:absolute;top:var(--rui-sidebar-menu-action-top,0.375rem);inset-inline-end:0.25rem;z-index:2;display:var(--rui-sidebar-menu-action-display,inline-flex);opacity:var(--rui-sidebar-action-opacity,var(--rui-sidebar-action-base-opacity,1));transform:translateY(var(--rui-sidebar-action-press-offset,0));border-color:var(--rui-sidebar-action-border,var(--rui-button-border,transparent));background:var(--rui-sidebar-action-bg,var(--rui-button-bg,transparent));color:var(--rui-sidebar-action-fg,var(--rui-sidebar-foreground,inherit));box-shadow:var(--rui-sidebar-action-shadow,none);width:1.25rem;height:1.25rem;--rui-button-icon-size:1rem"

///|
fn ui_bool(v : Bool) -> String {
  if v {
    "true"
  } else {
    "false"
  }
}

///|
fn ui_attrs(attrs : @html.Attrs?) -> @html.Attrs {
  match attrs {
    Some(a) => a.copy()
    None => @html.Attrs::build()
  }
}

///|
fn ui_styles(parts : Array[String], extra : Array[String]) -> Array[String] {
  let out : Array[String] = []
  for p in parts {
    if p != "" {
      out.push(p)
    }
  }
  for p in extra {
    if p != "" {
      out.push(p)
    }
  }
  out
}

///|
pub struct SidebarProviderState {
  priv state : @rabbita.Val[SidebarState]
  priv emit : @cmd.Emit[SidebarMessage]
}

///|
pub fn SidebarProviderState::SidebarProviderState(
  default_collapsed : Bool,
  default_mobile_open~ : Bool = false,
) -> SidebarProviderState {
  let initial : SidebarState = {
    collapsed: default_collapsed,
    mobile_open: default_mobile_open,
  }
  let (state, emit) = @rabbita.create_state_with_init(
    init=_ => {
      (
        initial,
        if default_mobile_open {
          sidebar_mobile_effect_cmd(true, false)
        } else {
          @cmd.none
        },
      )
    },
    update=(state, msg, _) => {
      match msg {
        ToggleCollapsed | SetCollapsed(_) => {
          let collapsed = match msg {
            ToggleCollapsed => !state.collapsed
            SetCollapsed(v) => v
            _ => state.collapsed
          }
          if collapsed == state.collapsed {
            (state, @cmd.none)
          } else {
            (
              { ..state, collapsed, },
              if collapsed {
                sidebar_desktop_collapse_focus_cmd()
              } else {
                @cmd.none
              },
            )
          }
        }
        ToggleMobile | SetMobile(_) => {
          let mobile_open = match msg {
            ToggleMobile => !state.mobile_open
            SetMobile(v) => v
            _ => state.mobile_open
          }
          if mobile_open == state.mobile_open {
            (state, @cmd.none)
          } else {
            (
              { ..state, mobile_open, },
              sidebar_mobile_effect_cmd(mobile_open, true),
            )
          }
        }
      }
    },
  )
  { state, emit, }
}

///|
pub fn SidebarProviderState::visible(self : Self) -> @rabbita.Val[Bool] {
  self.state.map(state => !state.collapsed)
}

///|
pub fn SidebarProviderState::collapse(self : Self) -> @cmd.Cmd {
  (self.emit)(SetCollapsed(true))
}

///|
pub fn[T : Eq] sidebar_provider_with_state(
  state~ : SidebarProviderState,
  input~ : @rabbita.Val[T],
  class? : String,
  children : (SidebarScope, T) -> @html.Html,
) -> @rabbita.Val[@html.Html] {
  state.state.view2(input, (current, input) => {
    let scope : SidebarScope = {
      collapsed: current.collapsed,
      mobile_open: current.mobile_open,
      toggle_collapsed: (state.emit)(ToggleCollapsed),
      toggle_mobile: (state.emit)(ToggleMobile),
      close_mobile: (state.emit)(SetMobile(false)),
    }
    let attrs = @html.Attrs::build()
      .data_set("slot", "sidebar-wrapper")
      .data_set("state", if scope.collapsed { "collapsed" } else { "expanded" })
      .data_set("mobile", if scope.mobile_open { "open" } else { "closed" })
      .data_set("width", "auto")
    @html.div(
      style=[UiBase, SidebarProviderStyle],
      class?,
      attrs~,
      children(scope, input),
    )
  })
}

///|
pub fn sidebar_provider(
  default_mobile_open~ : Bool = false,
  children : (SidebarScope) -> @html.Html,
) -> @rabbita.Val[@html.Html] {
  let state = SidebarProviderState::SidebarProviderState(
    false,
    default_mobile_open~,
  )
  sidebar_provider_with_state(state~, input=@rabbita.Val::constant(()), (
    scope,
    _,
  ) => children(scope))
}

///|
pub fn sidebar_is_collapsed(scope : SidebarScope) -> Bool {
  scope.collapsed
}

///|
pub fn sidebar_close_mobile(scope : SidebarScope) -> @cmd.Cmd {
  scope.close_mobile
}

///|
pub fn sidebar_focus(id : String) -> @cmd.Cmd {
  @cmd.custom_cmd(kind=AfterRender, _ => {
    guard ui_has_global("document") &&
      @dom.document().get_element_by_id(id).to_option() is Some(root) &&
      root.get_attribute("aria-hidden").unwrap_or("") != "true" else {
      return
    }
    if @dom.document().get_active_element() is Some(active) &&
      root.contains(active.as_node()) {
      return
    }
    sidebar_focus_edge(root, false)
  })
}

///|
pub fn[C : @html.IsChildren] sidebar(
  scope : SidebarScope,
  mobile~ : Bool = false,
  aria_label~ : String = "Sidebar",
  id? : String,
  class? : String,
  children : C,
) -> @html.Html {
  let collapsed = !mobile && scope.collapsed
  let mobile_open = scope.mobile_open
  let state_str = if collapsed { "collapsed" } else { "expanded" }
  let mob_str = if mobile_open { "open" } else { "closed" }
  let element_attrs = @html.Attrs::build()
    .data_set("slot", "sidebar")
    .data_set("side", "left")
    .data_set("variant", "sidebar")
    .data_set("collapsible", "offcanvas")
    .data_set("state", state_str)
    .data_set("mobile", ui_bool(mobile))
    .data_set("mobile-state", mob_str)
    .aria_label(aria_label)
  if mobile {
    ignore(
      element_attrs
      .role("dialog")
      .aria_modal("true")
      .aria_hidden(ui_bool(!mobile_open))
      .inert(!mobile_open)
      .autofocus(mobile_open)
      .tabindex(-1),
    )
    sidebar_bind_mobile_dismiss(element_attrs, scope.close_mobile)
    if mobile_open {
      ignore(
        element_attrs.on_focus(_ => {
          ignore(sidebar_focus_open())
          @cmd.none
        }),
      )
    }
  } else {
    ignore(element_attrs.aria_hidden(ui_bool(collapsed)).inert(collapsed))
  }
  let surface = @html.aside(
    style=[
      UiBase,
      SidebarBaseStyle,
      if mobile {
        SidebarMobileStyle
      } else {
        SidebarDesktopStyle
      },
      if mobile {
        if mobile_open {
          "transform:translateX(0);opacity:1"
        } else {
          "transform:translateX(-100%);opacity:0"
        }
      } else if collapsed {
        SidebarDesktopClosedStyle
      } else {
        "transform:translateX(0)"
      },
    ],
    id?,
    class?,
    attrs=element_attrs,
    children,
  )
  if mobile {
    let backdrop_attrs = @html.Attrs::build()
      .data_set("slot", "sidebar-overlay")
      .data_set("state", mob_str)
      .aria_hidden("true")
    ignore(backdrop_attrs.on_click(_ => scope.close_mobile))
    @html.div(
      style=[UiBase, SidebarMobileLayerStyle],
      attrs=@html.Attrs::build()
        .data_set("slot", "sidebar-mobile-layer")
        .data_set("state", mob_str)
        .popover("manual"),
      [
        @html.div(
          style=[
            UiBox,
            SidebarOverlayStyle,
            if mobile_open {
              SidebarOverlayOpenStyle
            } else {
              SidebarOverlayClosedStyle
            },
          ],
          attrs=backdrop_attrs,
          @html.nothing,
        ),
        surface,
      ],
    )
  } else {
    @html.div(
      style=[
        UiBox,
        SidebarShellStyle,
        if collapsed {
          "width:0px;transition:width 140ms cubic-bezier(0.77,0,0.175,1)"
        } else {
          "width:var(--rui-sidebar-current-width,var(--rui-sidebar-width,16rem))"
        },
      ],
      attrs=@html.Attrs::build()
        .data_set("slot", "sidebar-shell")
        .data_set("side", "left")
        .data_set("variant", "sidebar")
        .data_set("collapsible", "offcanvas")
        .data_set("state", state_str),
      surface,
    )
  }
}

///|
fn[C : @html.IsChildren] control_button(
  slot~ : String,
  size_attr~ : String,
  command~ : @cmd.Cmd,
  disabled~ : Bool,
  id~ : String?,
  class~ : String?,
  title~ : String?,
  aria_label~ : String?,
  on_click~ : @cmd.Cmd?,
  attrs~ : @html.Attrs?,
  style~ : Array[String],
  children : C,
) -> @html.Html {
  let control_attrs = ui_attrs(attrs)
    .data_set("slot", slot)
    .data_set("variant", "ghost")
    .data_set("size", size_attr)
    .aria_disabled(ui_bool(disabled))
  if aria_label is Some(label) {
    ignore(control_attrs.aria_label(label))
  }
  if disabled {
    ignore(control_attrs.data_set("disabled", ""))
  } else {
    if on_click is Some(cmd) {
      ignore(control_attrs.on_click(_ => cmd))
    }
    ignore(control_attrs.on_click(_ => command))
  }
  @html.button(
    style=ui_styles(
      [
        UiBase,
        UiTransition,
        ButtonBaseStyle,
        if disabled {
          UiDisabled
        } else {
          ""
        },
      ],
      style,
    ),
    id?,
    class?,
    title?,
    type_="button",
    disabled~,
    attrs=control_attrs,
    children,
  )
}

///|
pub fn[C : @html.IsChildren] sidebar_trigger(
  scope : SidebarScope,
  mobile~ : Bool = false,
  controls? : String,
  class? : String,
  aria_label~ : String = "Toggle sidebar",
  on_click? : @cmd.Cmd,
  attrs? : @html.Attrs,
  children : C,
) -> @html.Html {
  let expanded = if mobile { scope.mobile_open } else { !scope.collapsed }
  let trigger_attrs = ui_attrs(attrs)
    .data_set("slot", "sidebar-trigger")
    .data_set("state", if expanded { "open" } else { "closed" })
    .aria_expanded(ui_bool(expanded))
  if controls is Some(value) {
    ignore(trigger_attrs.aria_controls(value))
  }
  if mobile && !scope.mobile_open {
    ignore(
      trigger_attrs.on_click(event => {
        if event.current_target().to_option() is Some(c) &&
          c.to_element() is Some(t) &&
          t.to_html_element() is Some(_) {
          sidebar_restore_trigger.val = Some(t)
        }
        @cmd.none
      }),
    )
  }
  control_button(
    slot="sidebar-trigger",
    size_attr="icon-sm",
    command=if mobile { scope.toggle_mobile } else { scope.toggle_collapsed },
    disabled=false,
    id=None,
    class~,
    title=None,
    aria_label=Some(aria_label),
    on_click~,
    attrs=Some(trigger_attrs),
    style=["width:1.75rem;height:1.75rem;--rui-button-base-shadow:0 0 #0000"],
    children,
  )
}

///|
pub fn[C : @html.IsChildren] sidebar_header(
  style~ : Array[String] = [],
  children : C,
) -> @html.Html {
  @html.div(
    style=ui_styles([UiBox, SidebarHeaderFooterStyle], style),
    attrs=@html.Attrs::build().data_set("slot", "sidebar-header"),
    children,
  )
}

///|
pub fn[C : @html.IsChildren] sidebar_footer(
  class? : String,
  children : C,
) -> @html.Html {
  @html.div(
    style=[UiBox, SidebarHeaderFooterStyle],
    class?,
    attrs=@html.Attrs::build().data_set("slot", "sidebar-footer"),
    children,
  )
}

///|
pub fn[C : @html.IsChildren] sidebar_content(children : C) -> @html.Html {
  @html.div(
    style=[UiBox, SidebarContentStyle],
    attrs=@html.Attrs::build().data_set("slot", "sidebar-content"),
    children,
  )
}

///|
pub fn[C : @html.IsChildren] sidebar_group(children : C) -> @html.Html {
  @html.div(
    style=[UiBox, SidebarGroupStyle],
    attrs=@html.Attrs::build().data_set("slot", "sidebar-group"),
    children,
  )
}

///|
pub fn[C : @html.IsChildren] sidebar_group_content(children : C) -> @html.Html {
  @html.div(
    style=[UiBox, SidebarGroupContentStyle],
    attrs=@html.Attrs::build().data_set("slot", "sidebar-group-content"),
    children,
  )
}

///|
pub fn[C : @html.IsChildren] sidebar_menu(children : C) -> @html.Html {
  @html.ul(
    style=[UiBox, SidebarMenuStyle],
    attrs=@html.Attrs::build().data_set("slot", "sidebar-menu"),
    children,
  )
}

///|
pub fn[C : @html.IsChildren] sidebar_menu_item(children : C) -> @html.Html {
  @html.li(
    style=[UiBox, SidebarMenuItemStyle],
    attrs=@html.Attrs::build().data_set("slot", "sidebar-menu-item"),
    children,
  )
}

///|
pub fn[C : @html.IsChildren] sidebar_menu_button(
  is_active~ : Bool = false,
  disabled~ : Bool = false,
  aria_label? : String,
  on_click? : @cmd.Cmd,
  class? : String,
  title? : String,
  attrs? : @html.Attrs,
  style~ : Array[String] = [],
  children : C,
) -> @html.Html {
  let element_attrs = ui_attrs(attrs)
    .data_set("slot", "sidebar-menu-button")
    .data_set("variant", "default")
    .data_set("size", "default")
    .data_set("active", ui_bool(is_active))
    .data_set("state", if is_active { "active" } else { "inactive" })
  if aria_label is Some(label) {
    ignore(element_attrs.aria_label(label))
  }
  if disabled {
    ignore(
      element_attrs.aria_disabled("true").data_set("disabled", "").tabindex(-1),
    )
  } else if on_click is Some(command) {
    ignore(element_attrs.on_click(_ => command))
  }
  @html.button(
    style=ui_styles(
      [
        UiBase,
        UiTransition,
        SidebarMenuButtonStyle,
        if is_active {
          SidebarMenuButtonActiveStyle
        } else {
          ""
        },
        if disabled {
          UiDisabled
        } else {
          ""
        },
      ],
      style,
    ),
    class?,
    title?,
    type_="button",
    disabled~,
    attrs=element_attrs,
    children,
  )
}

///|
pub fn[C : @html.IsChildren] sidebar_menu_action(
  disabled~ : Bool = false,
  id? : String,
  class? : String,
  title? : String,
  aria_label? : String,
  on_click? : @cmd.Cmd,
  attrs? : @html.Attrs,
  style~ : Array[String] = [],
  children : C,
) -> @html.Html {
  let element_attrs = ui_attrs(attrs)
    .data_set("slot", "sidebar-menu-action")
    .data_set("show-on-hover", "false")
  control_button(
    slot="sidebar-menu-action",
    size_attr="icon-xs",
    command=@cmd.none,
    disabled~,
    id~,
    class~,
    title~,
    aria_label~,
    on_click~,
    attrs=Some(element_attrs),
    style=ui_styles([SidebarMenuActionStyle], style),
    children,
  )
}
