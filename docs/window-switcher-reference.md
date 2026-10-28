# AltTab integration reference

The window switcher is built into Atoll; it does not launch AltTab or require a separate helper app.

Reference: the user's installed `/Applications/AltTab.app` (0.1.2), with source at
`/Users/he/Documents/ChatGPT/zaxiang/mac-window-manager/alt-tab-macos`, commit
`eb63ac15209b754600bacd2f1676fbf870aa7d19`. Upstream: https://github.com/lwouis/alt-tab-macos.
These derived components are GPL-3.0; the complete license is bundled in
`DynamicIsland/Resources/Licenses/AltTab-GPL-3.0.txt`.

Directly reused arithmetic and admission rules:

- `src/switcher/main-window/TileGridLayout.swift` → `WindowSwitcherTileGridLayout.swift`.
- `src/switcher/AppearanceTestable.swift` → `WindowSwitcherAppearance.swift`.
- `src/switcher/state/WindowAdmissionResolver.swift` → `WindowSwitcherAdmission.swift`.
- `src/windowserver/WsWindowState.swift` → `WindowSwitcherSurface.swift`.
- The original grid regression tests are included in `WindowSwitcherSelectionTests.swift`.

Adapted to Atoll's SwiftUI renderer and existing settings/event-tap lifecycle:

- `Appearance.swift`, `TileView.swift` and `TilesView.swift` measurements → `WindowSwitcherGeometry.swift`.
  The same large/medium/small auto fit, comfortable display width, 80% maximum screen height,
  12 pt tile inset, 1 pt intertile gap, natural window aspect ratio, 120 pt app tiles and 56 pt app icons
  drive both panel sizing and card placement. Every row, including app-only rows, is centered as a group.
- `TilesPanelBackgroundView.swift`: native regular `NSGlassEffectView` on macOS 26+, with the original frosted-material fallback on older systems.
- `WindowServerQuery.swift` and SkyLight wrappers → `WindowSwitcherWindowServer.swift`.
  One batched snapshot reads exact parent, alpha, ordered-in, minimized and hidden state. Private symbols
  are dynamically resolved; unavailable APIs fall back to published AX windows.
- `WindowElementAcquisition.swift`, `AXUIElement.swift` → `WindowSwitcherCatalog.swift`.
  Published windows plus focused/main windows, followed by one shared 250 ms remote-token traversal per
  app for unresolved IDs. Matching requires the exact CGWindowID **and** an AXWindow root. Own-process
  AppKit AX access runs on main; other AX work runs in a bounded background queue.
- `Window.swift`'s window-specific front-process → key-window → AX raise sequence and
  `SkyLight.framework.swift`'s zero-initialized 0x100 event record → `WindowSwitcherCatalog.swift`
  and `WindowSwitcherWindowServer.swift`. The incomplete off-content mouse-down makes the exact
  window key without clicking its controls. Focus commands are serial, check a superseding session
  before each step, and heal stale AX elements by exact window ID.
- `FocusIntentPolicy.swift`'s `FocusOutcomePolicy` and seven original regression cases →
  `WindowSwitcherFocusOutcome.swift` / `WindowSwitcherSelectionTests.swift`. A bounded second raise
  is allowed only while the target remains the user's focused window and is covered by another app.
- `PhantomWindowDetector.swift`: transparent/ordered-out helpers are excluded, while minimized, hidden-app
  and other-Space windows are retained. Finder without a window is omitted, matching the user's original exception.

The configured Atoll shortcut is Option–Tab on this machine; standalone AltTab is currently stopped.
Control–Option–Tab remains available in Settings if both apps run together. Atoll commits on
modifier release, as requested; its settings preview stays open until click, Return or Escape. Thumbnails
are captured using ScreenCaptureKit (the original screenshot path for normal windows and sample-buffer path for inactive fullscreen Spaces) and stay in memory only. The standalone installation and its source
remain intact until the integrated result has been checked.

Validation: 63 selected XCTest cases passed (selection, original grid and focus-outcome regressions, admission, geometry, Codex completion and Bark request regression tests). Native UI verification compares the installed Atoll with the original AltTab.

Runtime check on 2026-10-19: both installed switchers showed the same 17 entries (14 windows and 3 app-only entries). Atoll displayed the inactive-fullscreen player thumbnail. Search reduced the panel to its match; Right changed the highlighted window; Escape cancelled; Return selected Safari; the shortcut log confirmed open → 17 entries loaded → commit on modifier release. Screenshots: `build/window-switcher-reference.png` and `build/window-switcher-integrated.png`. The original installation is retained for the user to compare before cleanup.

## Cached presentation and exact-window activation (2026-10-19)

The window inventory is prepared when enabled and refreshed by workspace/application/window accessibility
notifications, coalesced for 150 ms. There is no periodic AX scan. App icons and thumbnails survive closing
the panel. Sleep, session deactivation, disabling the feature and process exit clear the cache. Each visible
session keeps its own ordered snapshot, so a background scan cannot move the selected tile. A cold startup
can offer app destinations until the first full inventory arrives; releasing the shortcut never queues a
later jump behind discovery. Screenshot capture continues independently of panel dismissal and prunes
closed destinations. The computer-use software-cursor overlay is excluded from switch destinations.

The activation outcome now checks the actual foreground PID, AX focused-window ID, onscreen membership
and overlap with other apps. A successful API return or an attempted commit is not treated as proof.
Native runtime observations before the final diagnostic/overlap guard were added: Chrome id 69594,
minimized Bilibili id 83390 and the fullscreen player id 84552 all became their application's actual focused
window. Opening the retained panel took 15.4–22.2 ms after its first construction (78.1 ms).

Final installed build: 63 tests passed, code signature verified, original bundle/team identity retained.
A 250 ms Option–Tab chord committed immediately on release, with no inventory wait. Its outcome was
`target pid=69304 id=85428, actual pid=69304 id=85428, visible=1 covered=0 landed=1`.
The first panel construction in that run took 94.2 ms. A further UI run was initially interrupted by the
Mac locking; the user unlocked it and the remaining checks were completed below. The app is installed in
`/Applications/Atoll.app` and the successful chord ran that build.


Follow-up after unlock (2026-10-19, installed app PID 56083):

- Selected the WeChat window shown with the minimized indicator: target/actual PID 81564, window ID 42527,
  `visible=1 covered=0 landed=1` after restoration.
- Selected the fullscreen player: target/actual PID 30822, window ID 84552,
  `visible=1 covered=0 landed=1`.
- Two 150 ms Option–Tab chords each committed on modifier release. The first selected Atoll's own
  settings window (PID 56083, ID 86557), the second Finder (PID 69304, ID 85428); both reported
  `visible=1 covered=0 landed=1`. No inventory completion gated either commit.
- Retained panel opens took 9.3, 16.4 and 31.4 ms; first construction in this app process took 54.2 ms.
  All thumbnails were already visible when the preview opened. The application section remained centered.

Evidence: `build/window-switcher-unlock-validation.log`. The user can resume normal keyboard/mouse use;
no further UI verification is pending for cached presentation and exact-window activation.

## Glide reference review and Retina previews (2026-10-19)

The user confirmed that “glide3” means **Vatsal057/Glide**. Two relevant,
distinct projects were inspected without running their code:

- Local `mac-window-manager/glide`: https://github.com/tmandry/glide at
  `ef3b30f88445fe4b517eb4c60023011f6d3725dd`, particularly `src/actor/app.rs`'s
  activation-before-raise ordering, serialized commands and superseded-request checks.
- https://github.com/Vatsal057/Glide at `278a05177423c9458af521719abc4a17d812563a`,
  particularly `AppSwitcherState.swift`, `AppSwitcherPreviews.swift` and `WindowTargeting.swift`:
  observed focus history, persistent previews, selected-window capture priority and exact-window targeting.
  That project's app-rail layout is different from the user's requested AltTab grid and was not adopted.

Changes informed by that review (independently implemented in Atoll):

- Observe focused-window changes and app activations in the background to retain actual MRU order,
  including multiple windows in the same app. Preserve windowless apps in their centered bottom section.
  A visible session keeps a frozen order; unsuccessful commits do not optimistically promote a target.
- Register the app-activation observer before requesting activation; wait up to 120 ms off the main
  thread when activation is still pending, then raise the exact window. Existing serial ordering,
  superseding-generation checks and actual-focus verification remain in force.
- Up/Down now selects the horizontally nearest item in the adjacent visual row, wrapping across the
  centered app row. Left/Right and Tab retain linear traversal.
- Replace the fixed 440×260 thumbnail limit with aspect-fit backing pixels computed from preview bounds
  and each screen's scale. Limit to native source pixels and a two-megapixel budget. Preserve an existing
  higher-resolution cache when updating on another display, and request a sharper image when the panel's
  search layout needs it. Use high-quality interpolation without changing the grid's dimensions.
- Capture selected windows first; coalesce overlapping capture batches, reuse images younger than three
  seconds when their resolution and source bounds are sufficient, and share the Core Image context.

Validation: the Debug build and 74 selected XCTest cases passed, including Retina/portrait/ultrawide
capture bounds, native-size and memory limits, same-app MRU, recycled IDs, centered-app placement and
spatial keyboard traversal. Installed `/Applications/Atoll.app` with its original signing identity;
deep/strict signature verification passed. A leftover XCTest plug-in from another build was removed
by replacing the bundle from the verified staging copy; the previous bundle is recoverable under
`/var/folders/qf/10m75wz55cjdtfs49lbqvflc0000gn/T/atoll-install-backup-ki38alyu/Atoll.app`.
The first native verification attempt was blocked by the Mac locking; the user subsequently unlocked it.

## Thumbnail close / quit controls

Each window tile now exposes a red close button and a purple power button; app-only tiles expose quit.
Close presses the exact AX window's native close button (or AppKit `performClose` for Atoll's own windows).
Quit requests normal application termination, with no force kill. Buttons have distinct accessibility
labels/identifiers and help text; they do not activate the tile behind them. Clicking an action keeps the
switcher interactive instead of committing another tile when Option is released.

Only explicitly requested closures are reconciled against the next complete catalog. Application siblings
are removed after the process exits. Closed NSWindows may remain in CGWindowList, so raw server membership
alone is not used to keep a closed tile alive. Refused actions and cancelled save prompts retain their
destinations. An outstanding modal sheet dismisses the switcher and brings its application forward,
including when a timed-out AX press nevertheless opened the sheet.

Native capture on this OS sometimes returns full-size pixels despite requested dimensions. A final
high-quality downsample now enforces the requested cache bounds without enlarging smaller sources.
The raster regression verifies actual pixel dimensions in addition to the Retina sizing arithmetic.
Validation: 75 selected XCTest cases passed.

Final native verification (installed app PID 86541):

- A disposable two-window AppKit fixture verified closing A removes only A while B stays visible.
  Closing B opened its native confirmation sheet; Atoll dismissed the switcher and exposed the sheet.
  Cancel retained B. The power button then terminated the fixture, and its tile disappeared while
  the switcher remained open. The fixture was used instead of closing any user documents.
- A 150 ms Option–Tab chord committed on modifier release and focused Terminal:
  target/actual PID 39561, ID 89778, `visible=1 covered=0 landed=1`.
- Down selected the closest window in the next visual row. Return then focused Chrome:
  target/actual PID 35900, ID 69594, `visible=1 covered=0 landed=1`.
- Captures remained at measured backing-pixel sizes across later refreshes: Chrome 842×424,
  Code 736×460, ChatGPT 795×460, WeChat 824×460. NSImage bitmap representations and explicit
  captured-raster metadata prevent logical-size reporting from inflating subsequent requests.
- First panel construction took 88.1 ms; the next preview opened in 40.4 ms. App-only tiles stayed
  centered below the windows. Close/quit controls were visible, labelled and separately clickable.
- All 75 selected tests passed; installed code signature passed deep/strict verification.

Evidence: `build/window-switcher-actions-validation.log` and `build/window-switcher-tests.log`.
No further native verification is pending for this revision.
