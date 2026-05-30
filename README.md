# isVisible demo for flutter/flutter#185720

Minimal Flutter app exercising `SystemContextMenuController.show()` under three
scenarios to evaluate whether exposing the `isVisible` getter (as proposed in
PR [#185720](https://github.com/flutter/flutter/pull/185720)) prevents flicker.

## Setup

```bash
cd isvisible_demo
flutter pub get
flutter run -d <iphone-id>   # iOS 16+ required; physical device strongly recommended
```

`flutter devices` will list connected iOS devices.

## Usage

1. Run the app; the text field is auto-focused with selection so the system
   context menu (Copy / Look Up / …) can be shown.
2. Choose a **Rect mode**:
   - **Same rect each tick** — every `Timer.periodic` tick passes the
     identical `Rect`. The framework already short-circuits this in
     `text_input.dart` (~line 2964): `if (_lastShown!._lastTargetRect == targetRect) return;`.
     So no platform call leaves the framework after the first frame, and no
     flicker occurs.
   - **Drift rect by 0.0001 each tick** — every tick the `Rect` is nudged by
     0.0001 pt. The framework's internal dedup uses `Rect ==` (exact equality),
     so each tick is a real platform call. On a physical iPhone you should
     see the system menu flicker.
3. Optionally enable the **isVisible guard** — wraps the `show()` call with
   `if (!_controller.isVisible) ...`. The menu is shown once, then re-show
   calls are skipped. **Note:** with the guard ON, the menu stops following
   the drifting `Rect` (because we stop calling `show()`) — that is a real
   semantic difference, not a free win.
4. Tap **Start flood** / **Stop flood**.
5. Read the counters: **Ticks** counts `Timer.periodic` ticks; **Platform calls**
   counts only `show()` invocations that were NOT short-circuited by either
   the framework's internal dedup or by the `isVisible` guard.

## What the analyzer says

`flutter analyze` on this demo emits:

```
warning • The member 'isVisible' can only be used within
'package:flutter/src/services/text_input.dart' or a test
• lib/main.dart:146:46 • invalid_use_of_visible_for_testing_member
```

That warning is the friction this PR removes from production code.

## Honest summary of what the demo shows

| Rect mode | Guard | Expected behaviour |
|---|---|---|
| Same rect | OFF | Platform calls counter grows; no flicker (framework dedupes). |
| Same rect | ON | Platform calls counter stays at 1; no flicker. |
| Drift rect | OFF | Platform calls counter grows; **flicker visible on physical iPhone**. |
| Drift rect | ON | Platform calls counter stays at 1; no flicker, but menu stops tracking the drifting rect. |

The drift-rect / guard-OFF row is the case PR #185720 is meant to help with.
The drift-rect / guard-ON row reveals the semantic trade-off: the guard
keeps the menu visible but stops it from following the moving anchor. A
fuller fix would expose the last-shown `Rect` too, so callers can do their
own approximate-equal check.

## Why iOS

`SystemContextMenuController` is currently iOS-only (iOS 16+). The simulator
may not render the menu identically to a physical device; flicker is most
obvious on real hardware.
