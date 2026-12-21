///|
extern "js" fn js_sidebar_focus_id(id : String) -> Unit =
  #| (id) => {
  #|   if (typeof document === "undefined") return;
  #|   const root = document.getElementById(id);
  #|   if (!root || root.getAttribute("aria-hidden") === "true") return;
  #|   if (document.activeElement && root.contains(document.activeElement)) return;
  #|   const S = 'a[href]:not([aria-disabled="true"]):not([tabindex="-1"]),button:not(:disabled):not([aria-disabled="true"]):not([tabindex="-1"]),input:not(:disabled):not([aria-disabled="true"]):not([tabindex="-1"]),select:not(:disabled):not([aria-disabled="true"]):not([tabindex="-1"]),textarea:not(:disabled):not([aria-disabled="true"]):not([tabindex="-1"]),[tabindex]:not([tabindex="-1"]):not(:disabled):not([disabled]):not([aria-disabled="true"])';
  #|   const first = [...root.querySelectorAll(S)].find(el => el.getClientRects().length > 0 && !el.closest("[inert]") && !el.hasAttribute("disabled") && el.getAttribute("aria-disabled") !== "true");
  #|   (first || root).focus?.({ preventScroll: true });
  #| }

///|
extern "js" fn js_sidebar_capture_trigger(ev : @dom.MouseEvent) -> Unit =
  #| (ev, pick) => {
  #|   const t = ev.currentTarget;
  #|   if (t instanceof HTMLElement) globalThis.__lmSidebarTrigger = t;
  #| }

///|
extern "js" fn js_sidebar_trap_focus(
  ev : @dom.KeyboardEvent,
  pick : (Int32, Int32, Bool) -> Int32,
) -> Bool =
  #| (ev, pick) => {
  #|   if (ev.key !== "Tab" || ev.altKey || ev.ctrlKey || ev.metaKey) return false;
  #|   const root = ev.currentTarget;
  #|   if (!(root instanceof Element) || root.getAttribute("aria-hidden") === "true") return false;
  #|   const items = globalThis.__lmSidebarFocusables(root);
  #|   if (!items.length) { root.focus?.({ preventScroll: true }); return true; }
  #|   const idx = items.indexOf(document.activeElement);
  #|   const next = pick(items.length, idx, ev.shiftKey);
  #|   if (next >= 0) items[next]?.focus?.({ preventScroll: true });
  #|   return true;
  #| }

///|
extern "js" fn js_sidebar_focus_open() -> Bool =
  #| () => {
  #|   if (typeof document === "undefined") return false;
  #|   const S = 'a[href]:not([aria-disabled="true"]):not([tabindex="-1"]),button:not(:disabled):not([aria-disabled="true"]):not([tabindex="-1"]),input:not(:disabled):not([aria-disabled="true"]):not([tabindex="-1"]),select:not(:disabled):not([aria-disabled="true"]):not([tabindex="-1"]),textarea:not(:disabled):not([aria-disabled="true"]):not([tabindex="-1"]),[tabindex]:not([tabindex="-1"]):not(:disabled):not([disabled]):not([aria-disabled="true"])';
  #|   const focusables = (root) => [...root.querySelectorAll(S)].filter(el =>
  #|     el.getClientRects().length > 0 && !el.closest("[inert]") && !el.hasAttribute("disabled") && el.getAttribute("aria-disabled") !== "true" &&
  #|     (typeof window === "undefined" || (getComputedStyle(el).display !== "none" && getComputedStyle(el).visibility !== "hidden"))
  #|   );
  #|   const focusEdge = (root, last) => {
  #|     const items = focusables(root);
  #|     const target = items.length ? items[last ? items.length - 1 : 0] : root;
  #|     target.focus?.({ preventScroll: true });
  #|     if (target === root && typeof window !== "undefined") {
  #|       requestAnimationFrame(() => {
  #|         if (!root.isConnected || root.getAttribute("data-mobile-state") !== "open" || document.activeElement !== root) return;
  #|         const r = focusables(root);
  #|         if (r.length) r[last ? r.length - 1 : 0].focus?.({ preventScroll: true });
  #|       });
  #|     }
  #|   };
  #|   globalThis.__lmSidebarFocusables = focusables;
  #|   globalThis.__lmSidebarFocusEdge = focusEdge;
  #|   const currentRoot = () => [...document.querySelectorAll('[data-slot="sidebar"][data-mobile="true"][data-mobile-state="open"]')].filter(r => !r.hasAttribute("hidden") && r.getAttribute("aria-hidden") !== "true").pop() || null;
  #|   const release = () => {
  #|     const m = globalThis.__lmSidebarModal;
  #|     if (!m) return;
  #|     m.obs?.disconnect();
  #|     for (let i = m.recs.length - 1; i >= 0; i--) {
  #|       const r = m.recs[i];
  #|       r.hi ? r.n.setAttribute("inert", r.iv) : r.n.removeAttribute("inert");
  #|       r.ha ? r.n.setAttribute("aria-hidden", r.av) : r.n.removeAttribute("aria-hidden");
  #|     }
  #|     globalThis.__lmSidebarModal = null;
  #|   };
  #|   globalThis.__lmSidebarRelease = release;
  #|   if (!document.__lmSidebarBound) {
  #|     document.__lmSidebarBound = true;
  #|     document.addEventListener("focusin", (ev) => {
  #|       const r = currentRoot();
  #|       if (!r) return release();
  #|       if (!(ev.target instanceof Node) || !r.contains(ev.target)) focusEdge(r, false);
  #|     }, true);
  #|     document.addEventListener("keydown", (ev) => {
  #|       const r = currentRoot();
  #|       if (!r) return release();
  #|       if (ev.defaultPrevented) return;
  #|       const out = document.activeElement && !r.contains(document.activeElement);
  #|       if (ev.key === "Tab" && out) { ev.preventDefault(); focusEdge(r, ev.shiftKey); }
  #|       else if (ev.key === "Escape" && (!(ev.target instanceof Node) || !r.contains(ev.target))) {
  #|         ev.preventDefault();
  #|         queueMicrotask(() => { if (r.isConnected && r.getAttribute("data-mobile-state") === "open") r.dispatchEvent(ev); });
  #|       }
  #|     }, true);
  #|   }
  #|   const root = currentRoot();
  #|   if (!root) return false;
  #|   const ae = document.activeElement;
  #|   if (!globalThis.__lmSidebarTrigger && ae instanceof HTMLElement && !root.contains(ae) && ae !== document.body && ae !== document.documentElement) globalThis.__lmSidebarTrigger = ae;
  #|   if (globalThis.__lmSidebarModal?.root !== root) {
  #|     release();
  #|     const recs = [];
  #|     for (let n = root; n.parentElement; n = n.parentElement) {
  #|       for (const s of n.parentElement.children) {
  #|         if (s !== n && s.getAttribute("data-slot") !== "sidebar-overlay") {
  #|           recs.push({ n: s, hi: s.hasAttribute("inert"), iv: s.getAttribute("inert") || "", ha: s.hasAttribute("aria-hidden"), av: s.getAttribute("aria-hidden") || "" });
  #|           s.setAttribute("inert", ""); s.setAttribute("aria-hidden", "true");
  #|         }
  #|       }
  #|       if (n.parentElement === document.body) break;
  #|     }
  #|     const obs = new MutationObserver(() => {
  #|       if (!root.isConnected || root.hasAttribute("hidden") || root.getAttribute("aria-hidden") === "true" || root.getAttribute("data-mobile-state") !== "open") release();
  #|     });
  #|     if (document.documentElement) obs.observe(document.documentElement, { attributes: true, childList: true, subtree: true, attributeFilter: ["data-mobile-state", "aria-hidden", "hidden"] });
  #|     globalThis.__lmSidebarModal = { root, recs, obs };
  #|   }
  #|   if (!document.activeElement || !root.contains(document.activeElement)) focusEdge(root, false);
  #|   return !!(document.activeElement && (root.contains(document.activeElement) || document.activeElement === root));
  #| }

///|
extern "js" fn js_sidebar_mobile_effect(open : Bool, restore : Bool) -> Unit =
  #| (open, restore) => {
  #|   if (typeof document === "undefined") return;
  #|   const layers = globalThis.__lmSidebarLayers || (globalThis.__lmSidebarLayers = new Map());
  #|   for (const [el, t] of layers) { if (!el.isConnected) { clearTimeout(t); layers.delete(el); } }
  #|   for (const layer of document.querySelectorAll('[data-slot="sidebar-mobile-layer"][popover]')) {
  #|     const req = layer.getAttribute("data-state") === "open";
  #|     const nat = layer.matches(":popover-open");
  #|     if (req) {
  #|       if (layers.has(layer)) { clearTimeout(layers.get(layer)); layers.delete(layer); }
  #|       if (!nat) layer.showPopover?.();
  #|     } else if (nat && !layers.has(layer)) {
  #|       const hide = () => { layers.delete(layer); if (layer.getAttribute("data-state") !== "open" && layer.matches(":popover-open")) layer.hidePopover?.(); };
  #|       layers.set(layer, setTimeout(hide, 200));
  #|     }
  #|   }
  #|   if (open) { globalThis.__lmSidebarFocusOpen?.(); }
  #|   else if (restore) {
  #|     globalThis.__lmSidebarRelease?.();
  #|     const t = globalThis.__lmSidebarTrigger;
  #|     globalThis.__lmSidebarTrigger = null;
  #|     if (t?.isConnected && !t.hasAttribute("disabled") && t.getAttribute("aria-disabled") !== "true" && !t.closest('[inert],[hidden],[aria-hidden="true"]')) t.focus({ preventScroll: true });
  #|   }
  #| }

///|
extern "js" fn js_sidebar_desktop_capture() -> Unit =
  #| () => {
  #|   globalThis.__lmDesktopFocus = null;
  #|   if (typeof document === "undefined") return;
  #|   const active = document.activeElement;
  #|   const sb = active?.closest?.('[data-slot="sidebar"][data-mobile="false"]');
  #|   if (sb) globalThis.__lmDesktopFocus = { active, sb, wrap: sb.closest('[data-slot="sidebar-wrapper"]') };
  #| }

///|
extern "js" fn js_sidebar_desktop_restore() -> Unit =
  #| () => {
  #|   const s = globalThis.__lmDesktopFocus;
  #|   globalThis.__lmDesktopFocus = null;
  #|   if (!s || typeof document === "undefined" || !s.sb.isConnected || s.sb.getAttribute("data-state") !== "collapsed") return;
  #|   const cur = document.activeElement;
  #|   if (cur !== s.active && cur !== document.body) return;
  #|   s.wrap?.querySelector('[data-slot="sidebar-trigger"][aria-expanded="false"]:not(:disabled):not([aria-disabled="true"])')?.focus?.({ preventScroll: true });
  #| }

///|
fn sidebar_mobile_effect_cmd(open : Bool, restore : Bool) -> @cmd.Cmd {
  @cmd.custom_cmd(kind=AfterRender, _ => {
    js_sidebar_mobile_effect(open, restore)
    if open {
      ignore(js_sidebar_focus_open())
    }
  })
}

///|
fn sidebar_desktop_collapse_focus_cmd() -> @cmd.Cmd {
  @cmd.batch([
    @cmd.custom_cmd(kind=Immediately, _ => js_sidebar_desktop_capture()),
    @cmd.custom_cmd(kind=AfterRender, _ => js_sidebar_desktop_restore()),
  ])
}
