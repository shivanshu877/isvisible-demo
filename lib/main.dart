// Minimal demo for flutter/flutter#185720 review.
//
// Exercises `SystemContextMenuController.show()` under three scenarios and
// shows whether exposing `isVisible` actually prevents flicker:
//
//   1. SAME-RECT flood       — Timer.periodic at 16 ms calls show() with the
//                              identical Rect every tick. The framework already
//                              short-circuits this case internally (text_input.dart
//                              line ~2964), so no platform call leaves the
//                              framework after the first frame. No flicker either
//                              way.
//
//   2. DRIFT-RECT flood      — Same timer, but the Rect is nudged by
//                              0.0001 pt each tick. The framework's internal
//                              dedup uses exact `==` Rect equality, so every
//                              tick is a real platform call. Visible flicker
//                              on iOS 16+.
//
//   3. ISVISIBLE-GUARDED     — Wrap the show() call with
//                              `if (!_controller.isVisible) ...`.
//                              The menu shows once and then stays put — the
//                              guard prevents subsequent platform calls.
//                              Note: the menu's anchor stops tracking the
//                              drifting Rect (because we stop calling show()),
//                              which is a real semantic difference, not a
//                              free win.
//
// The "Platform calls this run" counter (lower right) counts only show()
// calls that were NOT short-circuited by either the framework's internal
// dedup or by the isVisible guard. That's the honest measure of platform
// chatter.
//
// Run on a real iPhone (iOS 16+). The iOS simulator may not render the
// system context menu identically; flicker behaviour is most obvious on a
// physical device.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() => runApp(const DemoApp());

class DemoApp extends StatelessWidget {
  const DemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'isVisible demo',
      home: const DemoPage(),
    );
  }
}

enum _RectMode {
  same('Same rect each tick'),
  drift('Drift rect (+0.0001 pt/tick)');

  const _RectMode(this.label);
  final String label;
}

class DemoPage extends StatefulWidget {
  const DemoPage({super.key});

  @override
  State<DemoPage> createState() => _DemoPageState();
}

class _DemoPageState extends State<DemoPage> {
  // Required for show() to actually invoke the platform — there must be an
  // active TextInputConnection. The TextField below + autofocus does this.
  final TextEditingController _textController = TextEditingController(
    text: 'tap me, select text, then start the flood',
  );
  final FocusNode _focusNode = FocusNode();

  SystemContextMenuController? _controller;
  Timer? _floodTimer;

  bool _flooding = false;
  bool _useIsVisibleGuard = false;
  _RectMode _rectMode = _RectMode.same;

  int _ticks = 0;        // total timer ticks
  int _platformCalls = 0; // ticks that actually hit show() (i.e. not guarded out)

  final Rect _baseRect = const Rect.fromLTWH(100, 240, 200, 40);

  @override
  void initState() {
    super.initState();
    _controller = SystemContextMenuController(
      onSystemHide: () {
        // Surfaced in the bottom log so you can see when iOS dismisses the
        // menu (e.g. tap outside) — independent of any flood/guard logic.
        debugPrint('onSystemHide fired');
      },
    );
    // Auto-run all four scenarios on startup so we can collect empirical
    // results without needing the user to tap through them. Output is
    // printed to debug console; check the flutter run log to read it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future<void>.delayed(const Duration(seconds: 2), _runAutoTest);
    });
  }

  Future<void> _runAutoTest() async {
    // Make sure text field is focused + selection set so there's an active
    // TextInputConnection (required for show() to invoke the platform).
    _focusNode.requestFocus();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    _textController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _textController.text.length,
    );
    await Future<void>.delayed(const Duration(milliseconds: 500));

    debugPrint('===== AUTO-TEST BEGIN =====');
    debugPrint('TextField focused: ${_focusNode.hasFocus}, '
        'selection.isValid: ${_textController.selection.isValid}');

    for (final _RectMode mode in _RectMode.values) {
      for (final bool guard in <bool>[false, true]) {
        // Reset state between runs
        _controller?.hide();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        setState(() {
          _rectMode = mode;
          _useIsVisibleGuard = guard;
        });

        _resetCounters();
        debugPrint('--- scenario: mode=${mode.name} guard=$guard ---');
        debugPrint('  before flood: isVisible=${_controller!.isVisible}');

        // Manually run the same loop _toggleFlood() does, for 1.5 seconds
        final Stopwatch sw = Stopwatch()..start();
        while (sw.elapsedMilliseconds < 1500) {
          _ticks++;
          final Rect target = switch (mode) {
            _RectMode.same => _baseRect,
            _RectMode.drift => _baseRect.translate(_ticks * 0.0001, 0),
          };
          if (guard && _controller!.isVisible) {
            // skipped
          } else {
            _platformCalls++;
            _controller!.show(target);
          }
          await Future<void>.delayed(const Duration(milliseconds: 16));
        }
        debugPrint('  AFTER 1.5s: ticks=$_ticks platform_calls=$_platformCalls '
            'isVisible=${_controller!.isVisible}');
        _controller?.hide();
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
    debugPrint('===== AUTO-TEST END =====');
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _floodTimer?.cancel();
    _controller?.hide();
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _resetCounters() {
    setState(() {
      _ticks = 0;
      _platformCalls = 0;
    });
  }

  void _toggleFlood() {
    if (_flooding) {
      _floodTimer?.cancel();
      _floodTimer = null;
      _controller?.hide();
      setState(() => _flooding = false);
      return;
    }

    // Make sure the text field is focused & has a selection so there is an
    // active TextInputConnection — otherwise show() is a no-op.
    _focusNode.requestFocus();
    _textController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _textController.text.length,
    );

    _resetCounters();
    setState(() => _flooding = true);

    _floodTimer = Timer.periodic(const Duration(milliseconds: 16), (_) {
      _ticks++;
      final Rect target = switch (_rectMode) {
        _RectMode.same => _baseRect,
        _RectMode.drift => _baseRect.translate(_ticks * 0.0001, 0),
      };

      if (_useIsVisibleGuard && _controller!.isVisible) {
        if (mounted) setState(() {});
        return;
      }
      _platformCalls++;
      _controller!.show(target);
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final TextStyle mono = const TextStyle(
      fontFamily: 'Menlo',
      fontSize: 13,
    );

    return Scaffold(
      appBar: AppBar(title: const Text('isVisible demo (PR #185720)')),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Text(
              'Steps: focus the field below, then "Start flood". Watch the system '
              'context menu (Copy / Look Up / …) — does it flicker?',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _textController,
              focusNode: _focusNode,
              autofocus: true,
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
            const SizedBox(height: 24),
            DropdownButtonFormField<_RectMode>(
              initialValue: _rectMode,
              decoration: const InputDecoration(
                labelText: 'Rect mode',
                border: OutlineInputBorder(),
              ),
              items: _RectMode.values
                  .map((m) => DropdownMenuItem(value: m, child: Text(m.label)))
                  .toList(),
              onChanged: _flooding
                  ? null
                  : (m) => setState(() => _rectMode = m ?? _RectMode.same),
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              title: const Text('Use isVisible guard'),
              subtitle: const Text(
                'When ON, calls show() only if !_controller.isVisible. '
                'Skips re-shows once menu is up.',
              ),
              value: _useIsVisibleGuard,
              onChanged: _flooding
                  ? null
                  : (v) => setState(() => _useIsVisibleGuard = v),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _toggleFlood,
              child: Text(_flooding ? 'Stop flood' : 'Start flood'),
            ),
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.shade300),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('Mode:           ${_rectMode.name}', style: mono),
                  Text('Guard:          ${_useIsVisibleGuard ? "ON" : "OFF"}', style: mono),
                  Text('Flooding:       $_flooding', style: mono),
                  Text('Ticks (16ms):   $_ticks', style: mono),
                  Text('Platform calls: $_platformCalls', style: mono),
                  Text('isVisible now:  ${_controller?.isVisible ?? false}', style: mono),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Expected results:\n'
              '• same-rect, guard OFF → ticks≫1, platform calls grow but no flicker (framework dedupes)\n'
              '• drift-rect, guard OFF → ticks≫1, platform calls grow, visible flicker on physical device\n'
              '• same/drift, guard ON → platform calls flatline after the first one; no flicker but menu stops following the drifting rect',
              style: TextStyle(fontSize: 12, color: Colors.black54),
            ),
          ],
        ),
      ),
    );
  }
}
