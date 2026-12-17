import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../catalog/catalog_grower.dart';

// Shown while the app starts. The start-up work ([boot]) runs behind it, so rules, notifications, the catalogue and the first read of the newest pages get going before the first real screen appears. [boot] is always waited for (the screens need the site rules). After it, the splash waits up to [waitForLatest] for the newest pages of every site, and it stays up for at least [minShow] so the animation can play.
class SplashGate extends StatefulWidget {
  final Future<void> Function() boot;
  final Widget child;

  // Tuning: how long the splash shows at least, and the longest it waits, after [boot], for the first read of the newest pages. Set [waitForLatest] to Duration.zero to skip that wait.
  final Duration minShow;
  final Duration waitForLatest;

  const SplashGate({
    super.key,
    required this.boot,
    required this.child,
    this.minShow = const Duration(milliseconds: 4600),
    this.waitForLatest = const Duration(milliseconds: 9000),
  });

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate> {
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final started = DateTime.now();

    // A failing step must never keep the app on the splash.
    try {
      await widget.boot();
    } catch (_) {}

    // Give the newest-pages read a little time, so Discover opens already up to date.
    if (widget.waitForLatest > Duration.zero &&
        !CatalogGrower.instance.latestReady.value) {
      try {
        await CatalogGrower.instance.firstLatest.timeout(widget.waitForLatest);
      } catch (_) {}
    }

    final shown = DateTime.now().difference(started);
    if (shown < widget.minShow) {
      await Future.delayed(widget.minShow - shown);
    }
    if (mounted) setState(() => _ready = true);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 450),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      child: _ready
          ? KeyedSubtree(key: const ValueKey('app'), child: widget.child)
          : const SplashScreen(key: ValueKey('splash')),
    );
  }
}

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

// Shows the splash animation whole (never cropped) on any screen shape. The strips left over on a screen with different proportions are filled with the colour the animation has at its own edges, read frame by frame, so they blend into it whether the background is plain, fading or tinted. The animation is also enlarged by a hair inside its own frame, which hides the thin light edge line some GIF exports carry.
class _SplashScreenState extends State<SplashScreen> {
  static const String _asset = 'assets/animations/splash.gif';

  // How much the animation is enlarged inside its frame (1.012 = 1.2%), enough to drop an edge line.
  static const double _trim = 1.012;

  // A tiny copy of the animation, only used to read its proportions and edge colour (a few KB per frame, not the full picture).
  static const ResizeImage _probe = ResizeImage(AssetImage(_asset), width: 32);

  late final ImageStreamListener _listener =
      ImageStreamListener(_onFrame, onError: _onError);
  ImageStream? _stream;

  Color _edge = Colors.black;
  double _aspect = 0; // width / height of the animation; 0 until the first frame
  bool _failed = false;
  bool _reading = false;

  @override
  void initState() {
    super.initState();
    _stream = _probe.resolve(ImageConfiguration.empty)..addListener(_listener);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  void _onError(Object error, StackTrace? stack) {
    if (mounted) setState(() => _failed = true);
  }

  Future<void> _onFrame(ImageInfo info, bool synchronousCall) async {
    if (_reading) return; // skip frames while one is still being read
    _reading = true;
    final frame = info.image.clone();
    try {
      final w = frame.width, h = frame.height;
      if (w < 4 || h < 4) return;
      final data = await frame.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null || !mounted) return;

      // The average of the four corners.
      var r = 0, g = 0, b = 0;
      for (final (x, y) in [(1, 1), (w - 2, 1), (1, h - 2), (w - 2, h - 2)]) {
        final i = (y * w + x) * 4;
        r += data.getUint8(i);
        g += data.getUint8(i + 1);
        b += data.getUint8(i + 2);
      }
      setState(() {
        _edge = Color.fromARGB(255, r ~/ 4, g ~/ 4, b ~/ 4);
        _aspect = w / h;
      });
    } finally {
      frame.dispose();
      _reading = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);

    // Decode no wider than the screen can show, and never wider than the GIF itself (a ResizeImage doesn't enlarge). The height follows from the GIF's own proportions, so any GIF shape works.
    final screenPx = (media.size.width * media.devicePixelRatio).round();
    final foreground = ResizeImage(
      const AssetImage(_asset),
      width: screenPx.clamp(1, 1080).toInt(),
    );

    final Widget content;
    if (_failed) {
      content = Center(
        child: Icon(Icons.auto_stories_rounded, size: 72, color: cs.primary),
      );
    } else if (_aspect == 0) {
      content = const SizedBox.shrink(); // the first frame is a moment away
    } else {
      content = Center(
        // A box with the animation's own proportions, as large as fits the screen.
        child: AspectRatio(
          aspectRatio: _aspect,
          child: ClipRect(
            child: Transform.scale(
              scale: _trim,
              child: Image(
                image: foreground,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              ),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: _edge,
      body: SizedBox.expand(child: content),
    );
  }
}