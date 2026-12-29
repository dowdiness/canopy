# Loomark

**An easy editor for every day.**

Simple, distraction-free writing, in sync across your devices.
Write in Markdown, switch between writing and reading, and use Focus Mode to
keep your attention on the paragraph at hand.

Open the browser and start writing without an account. Sign in with Google when
you want to sync documents across devices.

---

## The Philosophy: A Quiet Desk

Loomark gives you a quiet place to write, read, and return to your thoughts:

1. **Write in Markdown:** Write, read, or both. Switch between Text, Preview, and Split without losing your place, and export your writing as a standard Markdown file.
2. **The Tool Stays Out of Your Way:** Choose Focus Mode when you want the editor to recede. Your active thought stays in focus, and surrounding paragraphs gently fade into the background.
3. **Your Words Belong to You:** Once loaded, Loomark lets you keep writing without an internet connection. It saves directly to your device first, and you can export standard Markdown at any moment.
4. **Reliability Over Novelty:** Every interaction—from caret navigation to native Undo/Redo—respects your natural muscle memory.

---

## The Experience

### ✍️ Pure, Distraction-Free Drafting
- **Natural Native Typing:** Standard browser text editing keeps IME composition and browser Undo/Redo completely natural.
- **Zero Visual Noise:** No dictionary red lines, no autocorrect interruptions, and no unexpected formatting jumps. Write freely in any language, dialect, or code snippet.
- **Dot-Grid Paper:** Text sits on faint dots that follow its lines, giving quiet order without ruled lines.
- **Room Below the Last Line:** In Text and Split, writing scrolls past the end of the document until its last line reaches the top, so you never have to write at the bottom edge of the screen. Preview ends with its text.
- **Focus Mode:** Toggle the bottom-right icon to hide navigation and routine controls without changing your Text, Preview, or Split view. Surrounding paragraphs gently fade while the textarea has focus. Toggle again or press Escape to restore the controls. Normal mode keeps all paragraphs fully readable.
- **A Soft Caret:** The caret fades in softly, keeps pace with every keystroke, glides when you move it with the arrow keys or the pointer, and gently breathes when you pause instead of flashing. Reduced-motion settings remove the glide.
- **Two Typefaces, Two Moments:** Draft in a warm duospaced writing face paired with IBM Plex Sans JP for Japanese; read in a literary serif paired with BIZ UDMincho. All faces ship with the app, so they work offline once loaded.
- **Japanese-Aware:** Japanese documents keep kana and kanji upright, show emphasis with emphasis dots, and use strict line breaking and roomier lines in Preview.
- **A Quiet Character Count:** Wide screens show the document's character count (excluding spaces and line breaks) beside the mode switcher, settling after a short pause instead of flickering with every keystroke.

### 🍃 Thoughtful Modes & Viewport
- **Three Views:** Toggle effortlessly between **Text** (pure drafting), **Preview** (clean formatted reading), and **Split** (side-by-side with a draggable divider). Switching keeps your place: the paragraph you are writing, or the one you are reading, stays at the same height on screen.
- **Light & Dark:** Follows your system appearance with the same warm paper tone; printing from Preview produces a clean reading page.
- **Mobile Responsive:** Adapts cleanly to on-screen keyboards and device rotation, hiding extraneous bottom bars to maximize vertical writing space.

### ☕ Local-First Peace of Mind
- **Quiet Autosave:** Automatically persists to your browser after a short pause in typing or when switching tabs. The footer confirms local save status outside Focus Mode; an unsaved indicator remains visible in either mode. After a save failure, the next edit starts saving again without a manual retry button.
- **Quiet Error Notifications:** Autosave failures use only the existing `Not saved` indicator, without a duplicate toast. RUI Sonner reports explicit operation failures, such as import and deletion, with its Destructive style without resizing the writing surface. Notifications contain no retry actions; operations can be repeated from their original controls.
- **Start Immediately:** Open the app and write. A first visit, with nothing stored yet, opens the Welcome document. Loomark derives recognizable document leads from your first heading or line without requiring you to name or organize files first.
- **Recent Documents:** A lightweight slide-out sidebar lets you revisit and switch between recent documents seamlessly.

### 🛡️ Freedom & Optional Sync
- **Zero Lock-In:** Import any standard UTF-8 Markdown file cleanly. Export your current note as a `.md` file with one click at any time.
- **Opt-In Cloud Sync:** Sign in with Google to sync individual documents across devices when you choose. Sync is explicitly chosen per document, never forced on your private notes.
- **Edits Come Together:** When you edit a document in two tabs or on two devices, changes to different lines are both kept. If both changed the same line, the line where you are writing counts, and the other version of it is replaced.

---

## The Interface: Simple & Intentional

Loomark has zero clutter, keeping all essential tools right at your fingertips:

- **Top-Left (Menu icon):** Opens the Recent documents drawer to switch between documents or view automatically extracted leads.
- **Top-Right (Pen icon):** Starts a fresh document instantly.
- **Mode Switcher (Text / Preview / Split):** Toggle between drafting, rendered reading, or side-by-side editing with a draggable divider.
- **More Actions (`...` menu):** Cleanly export your current note as a `.md` file, import existing Markdown documents, or manage optional cloud sync.
- **Footer:** Displays quiet durability feedback (`Saved on this device`, `Saving on this device`, or `Not saved`) without a manual save-retry button, and the character count on wide screens.
- **Bottom-Right (Focus icon):** Toggles Focus Mode without opening the on-screen keyboard. The exit stays available while the other controls are hidden; like the view switcher, it steps aside while an on-screen keyboard is open.

---

## When to Reach for Loomark

- **Morning stream of consciousness & journaling:** Open a blank tab and let thoughts flow without deciding on filenames or folder structures first.
- **Deep writing & long-form drafting:** Enable *Focus Mode* to hide distractions and dim surrounding paragraphs, keeping your eyes on the sentence you are shaping right now.
- **Scratchpad for code & ideas:** Draft technical notes, checklists, or prose with zero red squiggles or autocorrect getting in the way.
- **Writing on the go:** Keep writing on trains, planes, or off the grid with confidence that your words remain on your device.

---

## Quick Start (For Developers)

### Standalone Web App (Local-Only)

Run the editor locally in your browser with local IndexedDB storage:

```bash
./scripts/install-local-warren.sh
cd apps/loomark
npm ci
npm run build:styles
../../_build/tools/bin/warren dev --direct
```

### Full-Stack (With Optional Sync)

Run the Cloudflare Worker backend alongside the editor:

```bash
cd apps/loomark
cp .env.example .env
npm ci
npm run db:migrate:local
npm run dev:worker
```

### Command-Line Tool (Folders of Markdown Files)

`loomark sync` keeps a folder of ordinary Markdown files the same as the
documents of an account, so that any editor or agent can work on them. There is
no packaged release yet. From the repository root, build it and read its help:

```bash
moon build --release --target native apps/loomark-cli/main
./_build/native/release/build/dowdiness/loomark_cli/main/main.exe --help
```

### Running Tests

```bash
cd apps/loomark
npm run test:server
npm run typecheck:server
moon test --target js -p dowdiness/loomark/server/internal/access dowdiness/loomark_doc/cli_token dowdiness/sync_store/protocol
```

---

## Documentation & Architecture

- **[Documentation Index (docs/README.md)](docs/README.md)** — Overview map of all architecture, operations, and design guides.
- **[Product Vocabulary & Behavior Contract (CONTEXT.md)](CONTEXT.md)** — Canonical terms, UI states, and product design rules.
- **[Introduction page (public/about/)](public/about/index.html)** — Static English landing page served at `/about/`. Its opening section embeds the real editor from `/`, which opens empty there instead of with the Welcome document.
- **[Technical Architecture (docs/architecture.md)](docs/architecture.md)** — Rabbita structure, incremental parser, viewport mechanics, and DOM lifecycle.
- **[Sync and Account Architecture (docs/sync-and-account.md)](docs/sync-and-account.md)** — Causal replicas, authentication, and conflicts.
- **[Production Release Runbook (docs/production.md)](docs/production.md)** — Cloudflare deployment, database migrations, and validation.
