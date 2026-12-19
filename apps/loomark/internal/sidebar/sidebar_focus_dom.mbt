///|
const SidebarFocusableSelector : String = "a[href]:not([aria-disabled=\"true\"]):not([tabindex=\"-1\"]),button:not(:disabled):not([aria-disabled=\"true\"]):not([tabindex=\"-1\"]),input:not(:disabled):not([aria-disabled=\"true\"]):not([tabindex=\"-1\"]),select:not(:disabled):not([aria-disabled=\"true\"]):not([tabindex=\"-1\"]),textarea:not(:disabled):not([aria-disabled=\"true\"]):not([tabindex=\"-1\"]),[tabindex]:not([tabindex=\"-1\"]):not(:disabled):not([disabled]):not([aria-disabled=\"true\"])"

///|
priv struct SidebarModalRecord {
  node : @dom.Element
  had_inert : Bool
  inert_value : String
  had_aria_hidden : Bool
  aria_hidden : String
}

///|
priv struct SidebarModalState {
  root : @dom.Element
  records : Array[SidebarModalRecord]
  observer : @dom.MutationObserver?
}

///|
priv struct SidebarDesktopCollapseFocus {
  active : @dom.Element
  sidebar : @dom.Element
  wrapper : @dom.Element?
}

///|
priv struct SidebarMobileLayerBinding {
  layer : @dom.Element
  mut close_timer : Int32?
}

///|
let sidebar_restore_trigger : Ref[@dom.Element?] = Ref(None)

///|
let sidebar_modal_state : Ref[SidebarModalState?] = Ref(None)

///|
let sidebar_desktop_collapse_focus : Ref[SidebarDesktopCollapseFocus?] = Ref(
  None,
)

///|
let sidebar_focus_bound_documents : Array[@dom.Document] = []

///|
let sidebar_mobile_layer_bindings : Array[SidebarMobileLayerBinding] = []

///|
fn ui_has_global(name : String) -> Bool {
  let value : @js.Value = @js.globalThis.get_with_string(name)
  !value.is_undefined() && !value.is_null()
}

///|
fn ui_element_contains_target(
  root : @dom.Element,
  target : @dom.EventTarget,
) -> Bool {
  match target.to_node() {
    Some(node) => root.contains(node)
    None => false
  }
}

///|
fn ui_focus_element_without_scroll(element : @dom.Element) -> Unit {
  if element.to_html_element() is Some(html_element) {
    html_element.focus_with_options(prevent_scroll=true)
  }
}

///|
fn ui_element_is_enabled(element : @dom.Element) -> Bool {
  !element.has_attribute("disabled") &&
  element.get_attribute("aria-disabled").unwrap_or("") != "true"
}

///|
fn sidebar_document_elements(selector : String) -> Array[@dom.Element] {
  let elements : Array[@dom.Element] = []
  if !ui_has_global("document") {
    return elements
  }
  let nodes = @dom.document().query_selector_all(selector)
  for index in 0..<nodes.get_length().to_int() {
    if nodes.item(index.to_double()).to_option() is Some(node) &&
      node.to_element() is Some(element) {
      elements.push(element)
    }
  }
  elements
}

///|
fn sidebar_element_is_visible(element : @dom.Element) -> Bool {
  if element.get_client_rects().length() == 0 ||
    element.closest("[inert]") is Some(_) ||
    !ui_element_is_enabled(element) {
    return false
  }
  if ui_has_global("window") {
    let style = @dom.window().get_computed_style(element)
    style.get_property_value("display") != "none" &&
    style.get_property_value("visibility") != "hidden"
  } else {
    true
  }
}

///|
fn sidebar_focusable_elements(root : @dom.Element) -> Array[@dom.Element] {
  root
  .query_selector_all(SidebarFocusableSelector)
  .iter()
  .filter(sidebar_element_is_visible)
  .collect()
}

///|
fn sidebar_focus_edge(root : @dom.Element, last : Bool) -> Unit {
  let items = sidebar_focusable_elements(root)
  let target = match sidebar_focus_index(items.length(), -1, last) {
    Some(index) => items[index]
    None => root
  }
  ui_focus_element_without_scroll(target)
  if target.is_same_node(root.as_node()) && ui_has_global("window") {
    ignore(
      @dom.window().request_animation_frame(_ => {
        if !root.get_is_connected() ||
          root.get_attribute("data-mobile-state").unwrap_or("") != "open" ||
          !ui_has_global("document") {
          return
        }
        guard @dom.document().get_active_element() is Some(active) &&
          active.is_same_node(root.as_node()) else {
          return
        }
        let refreshed = sidebar_focusable_elements(root)
        if sidebar_focus_index(refreshed.length(), -1, last) is Some(index) {
          ui_focus_element_without_scroll(refreshed[index])
        }
      }),
    )
  }
}

///|
fn sidebar_trap_focus(event : @dom.KeyboardEvent) -> Bool {
  if event.key() != "Tab" ||
    event.alt_key() ||
    event.ctrl_key() ||
    event.meta_key() {
    return false
  }
  guard event.current_target().to_option() is Some(current) &&
    current.to_element() is Some(root) &&
    root.get_attribute("aria-hidden").unwrap_or("") != "true" else {
    return false
  }
  let items = sidebar_focusable_elements(root)
  if items.length() == 0 {
    ui_focus_element_without_scroll(root)
    return true
  }
  let mut active_index = -1
  if ui_has_global("document") &&
    @dom.document().get_active_element() is Some(active) {
    for index, item in items {
      if item.is_same_node(active.as_node()) {
        active_index = index
      }
    }
  }
  if sidebar_focus_index(items.length(), active_index, event.shift_key())
    is Some(index) {
    ui_focus_element_without_scroll(items[index])
  }
  true
}

///|
fn sidebar_bind_mobile_dismiss(attrs : @html.Attrs, command : @cmd.Cmd) -> Unit {
  ignore(
    attrs.on_keydown(event => {
      if event.key() == "Escape" {
        event.prevent_default()
        command
      } else if sidebar_trap_focus(event) {
        event.prevent_default()
        @cmd.none
      } else {
        @cmd.none
      }
    }),
  )
}

///|
fn sidebar_current_mobile_root() -> @dom.Element? {
  let roots = sidebar_document_elements(
    "[data-slot=\"sidebar\"][data-mobile=\"true\"][data-mobile-state=\"open\"]",
  ).filter(root => {
    !root.has_attribute("hidden") &&
    root.get_attribute("aria-hidden").unwrap_or("") != "true"
  })
  roots.get(roots.length() - 1)
}

///|
fn sidebar_release_modal() -> Unit {
  guard sidebar_modal_state.val is Some(state) else { return }
  if state.observer is Some(observer) {
    observer.disconnect()
  }
  for i = state.records.length() - 1; i >= 0; i = i - 1 {
    let record = state.records[i]
    if record.had_inert {
      record.node.set_attribute("inert", record.inert_value)
    } else {
      record.node.remove_attribute("inert")
    }
    if record.had_aria_hidden {
      record.node.set_attribute("aria-hidden", record.aria_hidden)
    } else {
      record.node.remove_attribute("aria-hidden")
    }
  }
  sidebar_modal_state.val = None
}

///|
fn sidebar_contain_background(root : @dom.Element) -> Unit {
  if sidebar_modal_state.val is Some(state) &&
    state.root.is_same_node(root.as_node()) {
    return
  }
  sidebar_release_modal()
  let records : Array[SidebarModalRecord] = []
  let body = if ui_has_global("document") {
    @dom.document().get_body()
  } else {
    None
  }
  let mut node = root
  while node.get_parent_element() is Some(parent) {
    for sibling in parent.get_children() {
      if !sibling.is_same_node(node.as_node()) &&
        sibling.get_attribute("data-slot").unwrap_or("") != "sidebar-overlay" {
        records.push({
          node: sibling,
          had_inert: sibling.has_attribute("inert"),
          inert_value: sibling.get_attribute("inert").unwrap_or(""),
          had_aria_hidden: sibling.has_attribute("aria-hidden"),
          aria_hidden: sibling.get_attribute("aria-hidden").unwrap_or(""),
        })
        sibling.set_attribute("inert", "")
        sibling.set_attribute("aria-hidden", "true")
      }
    }
    node = parent
    if body is Some(body) && node.is_same_node(body.as_node()) {
      break
    }
  }
  let observer = @dom.MutationObserver::new((_, _) => {
    if !root.get_is_connected() ||
      root.has_attribute("hidden") ||
      root.get_attribute("aria-hidden").unwrap_or("") == "true" ||
      root.get_attribute("data-mobile-state").unwrap_or("") != "open" {
      sidebar_release_modal()
    }
  })
  if ui_has_global("document") &&
    @dom.document().get_document_element() is Some(document_element) {
    observer.observe(
      document_element.as_node(),
      attributes=true,
      child_list=true,
      subtree=true,
      attribute_filter=["data-mobile-state", "aria-hidden", "hidden"],
    )
  }
  sidebar_modal_state.val = Some({ root, records, observer: Some(observer), })
}

///|
fn sidebar_bind_focus_document(document : @dom.Document) -> Unit {
  for bound in sidebar_focus_bound_documents {
    if bound.to_node().is_same_node(document.to_node()) {
      return
    }
  }
  sidebar_focus_bound_documents.push(document)
  document.add_event_listener_with_options(
    "focusin",
    event => {
      if sidebar_current_mobile_root() is Some(root) {
        if !ui_element_contains_target(root, event.target()) {
          sidebar_focus_edge(root, false)
        }
      } else {
        sidebar_release_modal()
      }
    },
    capture=true,
  )
  document.add_event_listener_with_options(
    "keydown",
    event => {
      guard event.to_keyboard_event() is Some(keyboard) else { return }
      guard sidebar_current_mobile_root() is Some(root) else {
        sidebar_release_modal()
        return
      }
      if keyboard.get_default_prevented() {
        return
      }
      let active_outside = document.get_active_element() is Some(active) &&
        !root.contains(active.as_node())
      if keyboard.key() == "Tab" && active_outside {
        keyboard.prevent_default()
        sidebar_focus_edge(root, keyboard.shift_key())
      } else if keyboard.key() == "Escape" &&
        !ui_element_contains_target(root, keyboard.target()) {
        keyboard.prevent_default()
        if ui_has_global("window") {
          @dom.window().queue_microtask(() => {
            if root.get_is_connected() &&
              root.get_attribute("data-mobile-state").unwrap_or("") == "open" {
              root.dispatch_event(keyboard.as_event())
            }
          })
        }
      }
    },
    capture=true,
  )
}

///|
fn sidebar_focus_open() -> Bool {
  if !ui_has_global("document") {
    return false
  }
  let document = @dom.document()
  sidebar_bind_focus_document(document)
  guard sidebar_current_mobile_root() is Some(root) else { return false }
  if sidebar_restore_trigger.val is None &&
    document.get_active_element() is Some(active) &&
    !root.contains(active.as_node()) &&
    active.to_html_element() is Some(_) &&
    !(document.get_body() is Some(b) && active.is_same_node(b.as_node())) &&
    !(document.get_document_element() is Some(d) &&
    active.is_same_node(d.as_node())) {
    sidebar_restore_trigger.val = Some(active)
  }
  sidebar_contain_background(root)
  if !(document.get_active_element() is Some(active) &&
    root.contains(active.as_node())) {
    sidebar_focus_edge(root, false)
  }
  document.get_active_element() is Some(active) &&
  (root.contains(active.as_node()) || active.is_same_node(root.as_node()))
}

///|
fn sidebar_restore_captured_trigger() -> Unit {
  sidebar_release_modal()
  let trigger = sidebar_restore_trigger.val
  sidebar_restore_trigger.val = None
  guard trigger is Some(trigger) else { return }
  if trigger.get_is_connected() &&
    ui_element_is_enabled(trigger) &&
    trigger.closest("[inert],[hidden],[aria-hidden=\"true\"]") is None {
    ui_focus_element_without_scroll(trigger)
  }
}

///|
fn sidebar_finish_mobile_layer_close(
  binding : SidebarMobileLayerBinding,
) -> Unit {
  binding.close_timer = None
  if binding.layer.get_attribute("data-state").unwrap_or("") != "open" &&
    binding.layer.to_html_element() is Some(layer) &&
    binding.layer.matches(":popover-open") {
    layer.hide_popover()
  }
}

///|
fn sidebar_sync_mobile_layers() -> Unit {
  if !ui_has_global("document") {
    return
  }
  let mut i = 0
  while i < sidebar_mobile_layer_bindings.length() {
    let b = sidebar_mobile_layer_bindings[i]
    if b.layer.get_is_connected() {
      i += 1
    } else {
      if b.close_timer is Some(timer) && ui_has_global("window") {
        @dom.window().clear_timeout(timer)
      }
      ignore(sidebar_mobile_layer_bindings.remove(i))
    }
  }
  for
    layer in sidebar_document_elements(
      "[data-slot=\"sidebar-mobile-layer\"][popover]",
    ) {
    let binding = match
      sidebar_mobile_layer_bindings.search_by(b => {
        b.layer.is_same_node(layer.as_node())
      }) {
      Some(idx) => sidebar_mobile_layer_bindings[idx]
      None => {
        let b : SidebarMobileLayerBinding = { layer, close_timer: None, }
        sidebar_mobile_layer_bindings.push(b)
        b
      }
    }
    let requested = layer.get_attribute("data-state").unwrap_or("") == "open"
    let native_open = layer.matches(":popover-open")
    if requested {
      if binding.close_timer is Some(timer) {
        if ui_has_global("window") {
          @dom.window().clear_timeout(timer)
        }
        binding.close_timer = None
      }
      if !native_open && layer.to_html_element() is Some(html) {
        html.show_popover()
      }
    } else if native_open && binding.close_timer is None {
      if ui_has_global("window") {
        binding.close_timer = Some(
          @dom.window().set_timeout(
            () => sidebar_finish_mobile_layer_close(binding),
            200,
          ),
        )
      } else {
        sidebar_finish_mobile_layer_close(binding)
      }
    }
  }
}

///|
fn sidebar_mobile_effect_cmd(open : Bool, restore_on_close : Bool) -> @cmd.Cmd {
  @cmd.custom_cmd(kind=AfterRender, _ => {
    sidebar_sync_mobile_layers()
    if open {
      ignore(sidebar_focus_open())
    } else if restore_on_close && !sidebar_focus_open() {
      sidebar_restore_captured_trigger()
    }
  })
}

///|
fn sidebar_desktop_collapse_focus_cmd() -> @cmd.Cmd {
  @cmd.batch([
    @cmd.custom_cmd(kind=Immediately, _ => {
      sidebar_desktop_collapse_focus.val = None
      guard ui_has_global("document") &&
        @dom.document().get_active_element() is Some(active) &&
        active.closest("[data-slot=\"sidebar\"][data-mobile=\"false\"]")
        is Some(sidebar) else {
        return
      }
      sidebar_desktop_collapse_focus.val = Some({
        active,
        sidebar,
        wrapper: sidebar.closest("[data-slot=\"sidebar-wrapper\"]"),
      })
    }),
    @cmd.custom_cmd(kind=AfterRender, _ => {
      let captured = sidebar_desktop_collapse_focus.val
      sidebar_desktop_collapse_focus.val = None
      guard captured is Some(state) &&
        ui_has_global("document") &&
        state.sidebar.get_is_connected() &&
        state.sidebar.get_attribute("data-state").unwrap_or("") == "collapsed" &&
        @dom.document().get_active_element() is Some(current) else {
        return
      }
      let body_is_current = @dom.document().get_body() is Some(b) &&
        current.is_same_node(b.as_node())
      if !current.is_same_node(state.active.as_node()) && !body_is_current {
        return
      }
      if state.wrapper is Some(wrapper) &&
        wrapper.query_selector(
          "[data-slot=\"sidebar-trigger\"][aria-expanded=\"false\"]:not(:disabled):not([aria-disabled=\"true\"])",
        )
        is Some(trigger) {
        ui_focus_element_without_scroll(trigger)
      }
    }),
  ])
}
