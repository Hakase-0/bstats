# bstats Changelog

## 2.3.0 — 2026-03-23

### Improved
- **Tab bar fix** — replaced `Button` + `.plain` buttonStyle with `onTapGesture` + `.contentShape(Rectangle())` for reliable click handling across all tab targets
- **Double-click to edit temperature** — curve point temperatures now show as styled labels; double-click to open an inline text field, type a new value, press Return to commit
- **Tab icons updated** — Bluetooth now uses `dot.radiowaves.right` (radio waves), MLX uses `sparkle` instead of brain
- **Version label fix** — moved from `.overlay(bottomTrailing)` to `.safeAreaInset(bottom)` so it doesn't collide with Settings tab content
- **Footer uses `onTapGesture`** instead of `Button` for Settings and Quit to avoid hit-testing issues in the popover

---

## 2.2.0 — 2026-03-23

### Improved
- **New tab bar UI** — replaced segmented picker with icon+label tab bar. Each tab has an SF Symbol icon with a label beneath. Cleaner at 8 tabs than the cramped segmented control
- **Fan control moved to Settings** — removed "Fans" tab from popover. Fan control now lives in Settings > Fan Control tab where there's more room for the curve editor
- **Draggable curve chart** — control points can be dragged both vertically (fan %) and horizontally (temperature). Points grow and glow when grabbed. A tooltip shows the current value while dragging
- **Fixed mode picker** — replaced custom button-based picker with native `Picker(.segmented)` which reliably handles clicks between all modes (auto/manual/custom)
- **Compact point table** — temp and fan% shown inline with small sliders instead of separate text fields
- **Fan controller polling reduced** from every 3s to every 5s — fans don't need sub-second updates
- **SMC write deduplication** — fan target RPM is cached; SMC writes only happen when the value actually changes, eliminating redundant IOKit calls every tick

---

## 2.1.0 — 2026-03-23

### New
- **Fan speed curve control** — new "Fans" tab with 3 modes: Auto, Custom Curve, Manual
- **Visual curve editor** with interactive temperature→RPM graph, editable point list, and real-time fan status
- **Fan SMC write support** via IOKit for both Intel (fpe2) and Apple Silicon (flt) formats
- **Persistent fan settings** — mode, curve points, and manual percentage saved across launches

### Improved
- **Menu bar graph borders** slightly thicker (1.0→1.5px) with increased corner radius and opacity for better visibility
- **Warning threshold raised** from 70%→80% for CPU/GPU/memory usage colors — orange now only appears at genuinely high usage
- **Temperature thresholds unchanged** at 70°C (appropriate for thermal warnings)

### Fixed
- Remaining hardcoded `.blue`/`.green`/`.orange`/`.red` colors in GPUTabView, WeatherTabView, SettingsView replaced with theme colors
- `WidgetType.themedColor()` added so menu bar configurator widgets match the active theme
- Sub-views (`CoreCell`, `MLXProcessRow`, `ActiveSegmentView`, `PoolWidgetView`) now properly access theme via `@EnvironmentObject`

---

## 2.0.0 — 2026-03-23

Complete fork from tstats. Renamed to bstats, free forever, no analytics.

### New
- **Color theme system** with 6 built-in presets: Violet (default), Ocean, Mint, Ember, Rose, Mono
- **Theme picker** in Settings > Color Theme with live swatch preview
- **Themed colors across all views** — CPU, GPU, Memory, Network, Bluetooth, MLX, Weather tabs all respect the active theme
- **`WidgetType.themedColor()`** for menu bar configurator widgets to match the theme
- **Free forever** — no licensing, no trial, no subscription. Header shows "bstats — free forever"

### Improved
- **CPU optimization**: poll loop moved off main thread to background DispatchSourceTimer
- **3x fewer mach calls per poll**: combined `readMemoryAll()` replaces 3 separate `host_statistics64` calls
- **Cached static system info**: CPU core counts and total memory read once via lazy vars
- **Throttled slow monitors**: thermal/battery every 5th poll, bluetooth every 10th, MLX every 5th
- **History arrays mutated in place** instead of copy-on-append per poll
- **CPU freq helper reuse**: no longer recompiles on every app launch
- **Bundle identifier fix**: programmatic registration for `swift run`, plus proper .app packaging via `build.sh`
- **Cache directory creation on launch**: fixes `fopen failed for data file` errors

### Removed
- All Google Analytics tracking (AnalyticsService)
- GeoJS IP geolocation fallback (was sending IP to third party)
- License activation/checkout network calls
- Trial banner and activation paywall
- All `tstats` references (bundle ID, URL scheme, dispatch queues, temp files, logs)

## 1.1.3 — Original tstats release

Base version forked from tstats by the original author.
