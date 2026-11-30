# Blinders

Mac app that blurs everything except the active window. Lives in the Dock, not
the menu bar. Closing the window keeps it running; click the Dock icon to get it back.

- Toggle: a shortcut (⌃⌥B by default), shake the cursor (side to side or up and
  down), the switch in the window, or right-click the Dock icon
- Shortcuts, all changeable in the window: Turn on or off (⌃⌥B), Blackout on or
  off (⌃⌥K), Next background, Open Blinders. Click one, then press the new combo;
  Esc cancels, Delete removes. A combo needs ⌘, ⌥, or ⌃, or can be an F-key alone.
  A combo already used by another action moves to the new one.
- Opened at login, it starts without showing the window
- Always Visible: windows of the apps on this list are never blurred. Blinders
  tiles the blur around their uncovered parts (up to 48 tiles, then it gives up
  on holes). Add App… picks from /Applications.
- Background: Light, Medium, Heavy (blur), or Blackout (solid black, no grain)
- Grain: Off, Subtle, Strong (film-grain speckle over the blur, see `docs/grain-sample.png`)
- Shake Sensitivity: High, Medium (default), Low
- Fades in and out, easing blur radius and opacity together
- Fade speed: Fast, Normal (default), Slow (0.2 / 0.35 / 0.6 s on and off).
  Switching windows is instant.
- Debug log: `defaults write com.tannergrandstaff.blinders debugLog -bool true`,
  relaunch, then read `~/Library/Logs/Blinders.log`
- Hides during Mission Control (`.transient` collection behavior)
- Automation: `open -g blinders://on`, `blinders://off`, `blinders://toggle`, `blinders://blackout`, `blinders://settings`

## Install

1. Download `Blinders-0.5.1.zip` from [Releases](https://github.com/tannergrand/blinders/releases/latest).
2. Unzip it and drag `Blinders.app` into Applications.
3. The app isn't notarized, so macOS blocks the first open. Right-click it and choose **Open**.
   On newer macOS, go to System Settings → Privacy & Security and click **Open Anyway**.

Needs no permissions. Uses a private macOS API for the blur, so a future macOS update could break it.

## Build

```bash
./build.sh             # builds Blinders.app here
./build.sh --install   # copies to ~/Applications and launches it
Blinders.app/Contents/MacOS/Blinders --selftest
Blinders.app/Contents/MacOS/Blinders --shake-bench   # scores shake settings
Blinders.app/Contents/MacOS/Blinders --render-window out.png [--dark]
./tools/make-icon.sh   # redraws Resources/AppIcon.icns from tools/MakeIcon.swift
```

## How it works

- One click-through, borderless window per screen, ordered directly behind the
  frontmost window (`CGWindowListCopyWindowInfo` + `order(.below, relativeTo:)`).
- Blur comes from SkyLight's private `SLSSetWindowBackgroundBlurRadius`, looked
  up with `dlsym`. If it ever disappears, it falls back to `NSVisualEffectView`.
- No TCC permissions: the hotkey is Carbon, and the shake reads mouse-move
  events, which need no Accessibility grant. That's why ad-hoc signing is fine.

## Shake presets

Picked with `--shake-bench`: 600 simulated shakes per size (gentle 40–80 pt,
normal 80–160 pt, vigorous 160–300 pt; 3–6.5 Hz, both axes) and 20 simulated
hours of ordinary mouse use. Synthetic, not recorded from a real hand.

| Preset | Gentle | Normal | Vigorous | False toggles/hr |
|---|---|---|---|---|
| High (legs ≥ 25 pt) | 49% | 100% | 100% | 0 |
| Medium (legs ≥ 35 pt) | 28% | 100% | 100% | 0 |
| Low (legs ≥ 70 pt) | 0% | 81% | 100% | 0 |

All three need four quick turns inside 0.6 s, with no leg slower than 0.3 s.
That last rule took false toggles from about 1.5/hr to 0: it rejects
text-selection scrubs and scrollbar drags. Three turns caught more gentle
shakes but false-toggled 6–33 times an hour, so no preset uses it.

## Verified / not verified (v0.5.2, 2026-11-23)

- Verified: shake-detector logic (13 synthetic cases, both axes, including the sensitivity
  ends), blur symbols resolve on macOS 27.2, overlay lands directly behind the
  frontmost window, off removes it, grain levels measured on a rendered sample.
- Not verified by Claude: the blur's look (no screen capture on this Mac) and a
  real hand shake (synthetic mouse events are dropped without Accessibility),
  and Mission Control hiding (the Mac was locked).
- v0.5.0–0.5.4 tried a crossfade when switching windows. Each round fixed a
  measured cause (re-blurring the new window, a buried patch, the old window's
  shadow, grain that jumped, a frame between two window-server requests), but
  the old window's edge still snapped at the end. v0.6.0 removed the option:
  switching is instant again.
- v0.6.1: instant switching still flashed now and then. macOS can post the
  activation notice before it raises the new window, so the blur was placed
  under a window that was still low in the stack, and it stayed there until a
  once-a-second recheck. Every tick (now 20 Hz) checks that the blur sits
  directly under the front window and fixes it if not. After a Space change it
  waits 0.3 s for the slide to finish before placing the blur, and all screens'
  overlays move in one frame. The follow-up checks and the Space wait are taken
  from Dimsum (github.com/nshi/dimsum, MIT). Not yet measured on screen: the Mac
  was locked.
- v0.6.2, from the v0.6.1 log of real use: 11 switches each needed one fix
  40–160 ms later (the case v0.6.1 targets), but under Claude and Teams the
  check failed every tick for 1–2 s at a time, and Blinders re-placed the blur
  every 50 ms. Windows of the front app itself (popovers, panels) may now sit
  between it and the blur, and fixes are capped at 3 a second.
- v0.6.2 cost: one window-list read per check instead of two, and checks run
  20 times a second only for 0.6 s after a click, an app switch, or a fix
  (4 times a second otherwise). CPU went from 2.4% to 1.3% of one core over
  30 s of normal use. ⌘` switches inside one app are caught at the slow rate.
- v0.7.0: Blackout checked in the settings render only; not looked at on screen.
- v0.8.0 shortcuts: display, defaults, moving a combo between actions, save and
  load, which combos are refused, and registering with macOS are self-tested.
  Typing a new shortcut into the window and pressing it system-wide are not
  tested by Claude (synthetic key presses need Accessibility permission).
- v0.9.0 Always Visible: the hole math (tiles cover exactly the rest, never
  overlap a hole or each other, skip parts covered by windows above) is
  self-tested, and the list renders in the window. Not yet checked on screen:
  the Mac was locked. Hole corners are square, so a rounded window's corners
  show a sliver of sharp background.
