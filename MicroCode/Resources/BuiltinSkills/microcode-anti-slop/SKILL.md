---
name: microcode-anti-slop
description: Quality bar that keeps agent output from reading as generic AI filler - in prose, code and UI. Use whenever you write user-facing text, code, commit messages, docs or interface designs, and before finalising a reply. Pairs with the slop_check tool and the frontend-design skill.
license: MIT
metadata:
  owner: MicroCode
  always_on: "true"
  tool: slop_check
  lint: "slop:ignore-file"
---

# MicroCode Anti-Slop & Human Interface Bar

Slop is output that could have been written for anyone about anything. It has no specific subject, no decision behind it, and no cost to produce. The fix is never a longer prompt; it is a specific, disciplined choice made for this task.

## Prose
Every sentence must tell the reader something they did not already know. Cut it otherwise.
- No openers or closers: "Certainly!", "Great question", "I'd be happy to", "I hope this helps", "Let me know if", "In conclusion", "Overall,".
- No filler verbs or adjectives: delve, leverage, unlock, elevate, empower, seamless, robust, powerful, cutting-edge, game-changer, tapestry, landscape, "it's worth noting that".
- No "not just X but Y", no automatic three-item lists, no em-dash rhythm, no emoji headings.
- Do not restate the question or summarise what you just did. State the result, the evidence, the open risk.
- Use the concrete noun, the number, the file name. Replace "improved performance" with "cold start 1.8 s to 0.6 s".

## Code
Write what a maintainer would be glad to inherit.
- Comments explain why, never what. Delete comments that restate the line below them.
- Never ship placeholders: `TODO: implement`, `...rest of code`, `pass`, `fatalError("not implemented")`, commented-out blocks.
- No swallowed errors: no empty `catch {}`, no `except: pass`. Handle at the layer that can act, or let it propagate.
- No speculative abstraction: an interface with one implementation, a config flag nobody sets, a `Manager`, `Helper` or `Utils` bucket.
- Names say intent. `data`, `result`, `temp`, `handleStuff` do not.
- Reuse the helper the codebase already has before writing a second one. Do not invent APIs; open the definition.
- Tests assert behaviour. A test that mocks everything and asserts nothing is noise.

## UI & Human Interface (HI) — Formal & Authoritative by Default
Start from the subject, not a template; pair with `frontend-design` (web) and `microcode-swift-macos-ui` (native macOS).
- Default aesthetic when the user does not specify a playful/artistic theme: calm, formal, institutional Apple HIG / Swiss precision — neutral paper/canvas or native semantic surfaces, crisp 1px hairline borders, one restrained domain accent, high-contrast typography, and `font-variant-numeric: tabular-nums` / `.monospacedDigit()` for all tables, amounts, KPIs, and dates.
- Strictly banned by default (automatically enforced by MicroCode's `check.ui_slop` harness gate unless the user explicitly opts in):
  * Purple/violet/indigo/pink gradients, gradient text (`background-clip: text`), neon glow `box-shadow` washes, and decorative frosted-glass card soup.
  * Emojis used as UI icons or inside headings/buttons/tabs, and AI-slop sparkle/wand icons (`sparkles`, `wand.and.stars`, `<Sparkles>`).
  * Identical floating rounded card grids with soft grey drop shadows, tracked ALL-CAPS eyebrows above every heading, `→` on every button, lorem ipsum, `Acme Corp`, or AI hype buzzwords (`Supercharge`, `Unlock the power`, `Next-Gen AI-Powered`).
- HI Layout & Runtime Hygiene:
  * Always include `[hidden] { display: none !important; }` whenever using HTML `hidden` on flex/grid drawers or modals.
  * Use `minmax(0, 1fr)` on CSS grids containing tables so narrow viewports never overflow horizontally.
  * Keep `:focus-visible` outlines visible, honor `prefers-reduced-motion`, and in SwiftPM macOS SwiftUI apps always call `NSApplication.shared.setActivationPolicy(.regular)` + `NSApp.activate(ignoringOtherApps: true)`.
  * Ship every state (empty, loading, error, disabled, focus) with concrete domain copy.

## Process
MicroCode's harness automatically runs the deterministic UI/HI quality gate (`check.ui_slop`) before concluding UI turns. You may also run `slop_check` directly when authoring new UI, docs, or landing pages, and visually verify rendered output via `preview_control` or `inspect_image`.
