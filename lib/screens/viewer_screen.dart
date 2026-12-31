import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_services.dart';
import '../services/models.dart';
import '../theme.dart';

/// Connected view: remote display(s), arrange side by side / stacked by
/// dragging, double-tap one display for full screen, tap = click,
/// long-press = right click, scroll, keyboard typing. Big buttons so it
/// works well inside a VR window too.
class ViewerScreen extends StatefulWidget {
  final AppServices services;
  const ViewerScreen({super.key, required this.services});
  @override
  State<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends State<ViewerScreen> {
  String? _fullDisplayId;
  bool _arrangeMode = false;
  final _keyboardController = TextEditingController();
  final _keyboardFocus = FocusNode();
  bool _showKeyboard = false;

  AppServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
      DeviceOrientation.portraitUp,
    ]);
    s.session.addListener(_onSession);
  }

  @override
  void dispose() {
    s.session.removeListener(_onSession);
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    _keyboardController.dispose();
    _keyboardFocus.dispose();
    super.dispose();
  }

  void _onSession() {
    if (!mounted) return;
    if (!s.session.isViewing &&
        s.session.state.name != 'reconnecting' &&
        s.session.state.name != 'connecting') {
      Navigator.of(context).maybePop();
      return;
    }
    setState(() {});
  }

  void _sendControl(String type, String displayId,
      {double x = 0, double y = 0, String button = 'left', double delta = 0,
      String key = '', String text = ''}) {
    s.session.sendControl({
      'type': type,
      'displayId': displayId,
      'x': x,
      'y': y,
      'button': button,
      'delta': delta,
      'key': key,
      'text': text,
    });
  }

  @override
  Widget build(BuildContext context) {
    final session = s.session;
    final displays = session.remoteDisplays;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            _toolbar(context),
            if (session.weakNetwork) _weakBanner(context),
            Expanded(
              child: displays.isEmpty
                  ? const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(color: NexaColors.primary),
                          SizedBox(height: 14),
                          Text('Waiting for the screen…',
                              style: TextStyle(color: Colors.white)),
                        ],
                      ),
                    )
                  : _fullDisplayId != null
                      ? _displayView(context,
                          displays.firstWhere((d) => d.id == _fullDisplayId,
                              orElse: () => displays.first),
                          full: true)
                      : _arrangedView(context, displays),
            ),
            if (_showKeyboard) _keyboardBar(context),
          ],
        ),
      ),
    );
  }

  Widget _toolbar(BuildContext context) {
    final session = s.session;
    return Container(
      color: const Color(0xFF0B1220),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            tooltip: 'Disconnect',
            onPressed: () async {
              await s.session.disconnect();
              if (mounted) Navigator.of(context).maybePop();
            },
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(session.peerName ?? 'Device',
                    style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 16),
                    overflow: TextOverflow.ellipsis),
                Text(
                  session.state.name == 'reconnecting'
                      ? 'Reconnecting…'
                      : '${session.incomingFps.toStringAsFixed(0)} fps • '
                          '${session.latencyMs} ms • ${s.store.quality.label}',
                  style:
                      const TextStyle(color: Color(0xFF93A4C4), fontSize: 12),
                ),
              ],
            ),
          ),
          if (session.remoteDisplays.length > 1)
            IconButton(
              icon: Icon(
                  _arrangeMode ? Icons.done : Icons.dashboard_customize,
                  color: Colors.white),
              tooltip: _arrangeMode ? 'Done arranging' : 'Arrange displays',
              onPressed: () => setState(() {
                _arrangeMode = !_arrangeMode;
                _fullDisplayId = null;
              }),
            ),
          IconButton(
            icon: Icon(
                s.store.soundOn ? Icons.volume_up : Icons.volume_off,
                color: Colors.white),
            tooltip: 'Sound',
            onPressed: () async {
              await s.store.setSoundOn(!s.store.soundOn);
              if (!s.store.soundOn) s.native.stopAudio();
              setState(() {});
            },
          ),
          PopupMenuButton<QualityMode>(
            icon: const Icon(Icons.high_quality, color: Colors.white),
            tooltip: 'Quality',
            initialValue: s.store.quality,
            onSelected: (q) => s.session.setQuality(q),
            itemBuilder: (_) => QualityMode.values
                .map((q) => PopupMenuItem(
                      value: q,
                      child: Row(
                        children: [
                          if (q == s.store.quality)
                            const Icon(Icons.check,
                                color: NexaColors.primary, size: 18)
                          else
                            const SizedBox(width: 18),
                          const SizedBox(width: 8),
                          Text(q.label),
                        ],
                      ),
                    ))
                .toList(),
          ),
          IconButton(
            icon: const Icon(Icons.keyboard, color: Colors.white),
            tooltip: 'Keyboard',
            onPressed: () {
              setState(() => _showKeyboard = !_showKeyboard);
              if (_showKeyboard) _keyboardFocus.requestFocus();
            },
          ),
        ],
      ),
    );
  }

  Widget _weakBanner(BuildContext context) {
    return Container(
      color: const Color(0xFF3A2A00),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        children: [
          const Icon(Icons.wifi_off, color: Colors.amber, size: 18),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Network is weak, so the picture is slow. Quality stays '
              'original unless you change it.',
              style: TextStyle(color: Colors.amber, fontSize: 12.5),
            ),
          ),
          TextButton(
            onPressed: () => s.session.setQuality(QualityMode.balanced),
            child: const Text('Use Balanced'),
          ),
        ],
      ),
    );
  }

  Widget _keyboardBar(BuildContext context) {
    final displayId = _fullDisplayId ??
        (s.session.remoteDisplays.isNotEmpty
            ? s.session.remoteDisplays.first.id
            : 'main');
    return Container(
      color: const Color(0xFF0B1220),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _keyboardController,
              focusNode: _keyboardFocus,
              style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(
                hintText: 'Type here, it goes to the other device',
                hintStyle: TextStyle(color: Color(0xFF93A4C4)),
              ),
              onChanged: (value) {
                if (value.isEmpty) return;
                _sendControl('text', displayId, text: value);
                _keyboardController.clear();
              },
              onSubmitted: (_) => _sendControl('key', displayId, key: 'enter'),
            ),
          ),
          const SizedBox(width: 8),
          _keyButton(displayId, 'esc', 'Esc'),
          _keyButton(displayId, 'tab', 'Tab'),
          _keyButton(displayId, 'backspace', '⌫'),
          _keyButton(displayId, 'enter', 'Enter'),
        ],
      ),
    );
  }

  Widget _keyButton(String displayId, String key, String label) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white,
          side: const BorderSide(color: Color(0xFF22314F)),
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: 12),
        ),
        onPressed: () => _sendControl('key', displayId, key: key),
        child: Text(label),
      ),
    );
  }

  /// All displays together; drag to arrange in arrange mode, positions saved.
  Widget _arrangedView(BuildContext context, List<DisplayInfo> displays) {
    if (displays.length == 1) {
      return _displayView(context, displays.first, full: true);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final layout = s.store.displayLayout;
        return Stack(
          children: [
            for (var i = 0; i < displays.length; i++)
              _positionedDisplay(context, displays[i], i, constraints, layout),
          ],
        );
      },
    );
  }

  Widget _positionedDisplay(BuildContext context, DisplayInfo d, int index,
      BoxConstraints constraints, Map<String, dynamic> layout) {
    final saved = layout[d.id] as Map?;
    final count = s.session.remoteDisplays.length;
    final defaultW = constraints.maxWidth / count;
    final w = (saved?['w'] as num?)?.toDouble() ?? defaultW;
    final h = w / d.aspect;
    final x = (saved?['x'] as num?)?.toDouble() ?? index * defaultW;
    final y = (saved?['y'] as num?)?.toDouble() ??
        (constraints.maxHeight - h) / 2;
    return Positioned(
      left: x.clamp(0, constraints.maxWidth - 80),
      top: y.clamp(0, constraints.maxHeight - 60),
      width: w,
      height: h,
      child: GestureDetector(
        onPanUpdate: _arrangeMode
            ? (details) {
                final l = Map<String, dynamic>.from(s.store.displayLayout);
                l[d.id] = {
                  'x': x + details.delta.dx,
                  'y': y + details.delta.dy,
                  'w': w,
                };
                s.store.displayLayout = l;
                setState(() {});
              }
            : null,
        onPanEnd: _arrangeMode
            ? (_) => s.store.saveLayout(s.store.displayLayout)
            : null,
        child: _displayView(context, d, full: false),
      ),
    );
  }

  Widget _displayView(BuildContext context, DisplayInfo d,
      {required bool full}) {
    final frame = s.session.frames[d.id];
    return LayoutBuilder(
      builder: (context, constraints) {
        // Fit display aspect inside available space.
        var w = constraints.maxWidth;
        var h = w / d.aspect;
        if (h > constraints.maxHeight) {
          h = constraints.maxHeight;
          w = h * d.aspect;
        }
        return Center(
          child: SizedBox(
            width: w,
            height: h,
            child: GestureDetector(
              onDoubleTap: () => setState(() {
                _fullDisplayId = full && s.session.remoteDisplays.length > 1
                    ? null
                    : d.id;
                _arrangeMode = false;
              }),
              onTapDown: _arrangeMode
                  ? null
                  : (details) {
                      final nx = details.localPosition.dx / w;
                      final ny = details.localPosition.dy / h;
                      _sendControl('move', d.id, x: nx, y: ny);
                      _sendControl('down', d.id, x: nx, y: ny);
                    },
              onTapUp: _arrangeMode
                  ? null
                  : (details) {
                      final nx = details.localPosition.dx / w;
                      final ny = details.localPosition.dy / h;
                      _sendControl('up', d.id, x: nx, y: ny);
                    },
              onLongPressStart: _arrangeMode
                  ? null
                  : (details) {
                      final nx = details.localPosition.dx / w;
                      final ny = details.localPosition.dy / h;
                      _sendControl('move', d.id, x: nx, y: ny);
                      _sendControl('down', d.id,
                          x: nx, y: ny, button: 'right');
                      _sendControl('up', d.id, x: nx, y: ny, button: 'right');
                    },
              onPanUpdate: _arrangeMode
                  ? null
                  : (details) {
                      final nx =
                          (details.localPosition.dx / w).clamp(0.0, 1.0);
                      final ny =
                          (details.localPosition.dy / h).clamp(0.0, 1.0);
                      _sendControl('move', d.id, x: nx, y: ny);
                    },
              child: Container(
                color: const Color(0xFF111111),
                child: frame == null
                    ? const Center(
                        child: CircularProgressIndicator(
                            color: NexaColors.primary))
                    : Image.memory(
                        frame.jpeg,
                        width: w,
                        height: h,
                        fit: BoxFit.fill,
                        gaplessPlayback: true,
                      ),
              ),
            ),
          ),
        );
      },
    );
  }
}
