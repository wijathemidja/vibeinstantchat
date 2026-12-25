import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';

import '../look.dart';
import '../media.dart';
import '../theme.dart';
import 'viewer.dart';

typedef Captured = ({MediaKind kind, Uint8List bytes});

/// Takes a photo or a video of up to ten seconds, never saved to the library.
/// Returns a [Captured], whose bytes the caller has to wipe.
class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key, required this.video, this.allow = false, this.ask});

  /// Whether nudity is let through.
  final bool allow;

  /// Called when something is blocked, for whom to offer a choice about.
  final Contact? Function()? ask;

  /// Whether videos are offered.
  final bool video;
  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> {
  CameraController? _camera;
  MediaKind _kind = MediaKind.photo;
  CameraLensDirection _side = CameraLensDirection.back;
  String? _error;
  bool _busy = true, _recording = false;
  Captured? _taken;

  /// Null while [_taken] is being checked.
  Look? _look;
  Contact? _ask;
  Timer? _stop;
  int _job = 0;

  /// Kept until vibeinstantchat is closed, so it does not come back by itself.
  static FlashMode _flash = FlashMode.off;

  /// Null where there is no flash to use.
  FlashMode? get _light => _side == CameraLensDirection.front || !_canFlash
      ? null
      : _kind == MediaKind.photo
          ? _flash
          // A video needs a steady light, and only when asked for.
          : _flash == FlashMode.always
              ? FlashMode.torch
              : FlashMode.off;
  bool _canFlash = true;
  double _zoom = 1, _minZoom = 1, _maxZoom = 1, _zoomBefore = 1;
  bool _zooming = false;

  @override
  void initState() {
    super.initState();
    unawaited(prepareLook());
    unawaited(_start());
  }

  /// "medium" is 480p on Android but far less on iPhones.
  ResolutionPreset get _size =>
      _kind == MediaKind.video && Platform.isAndroid ? ResolutionPreset.medium : ResolutionPreset.high;

  Future<void> _start() async {
    final job = ++_job, old = _camera;
    setState(() {
      _busy = true;
      _camera = null;
      _error = null;
    });
    await old?.dispose();
    CameraController? c;
    try {
      final all = await availableCameras();
      if (all.isEmpty) throw CameraException('none', null);
      c = CameraController(
          all.firstWhere((x) => x.lensDirection == _side, orElse: () => all.first), _size,
          // Asks for the microphone only when making a video.
          enableAudio: _kind == MediaKind.video,
          fps: 30,
          videoBitrate: 1200000,
          audioBitrate: 64000);
      await c.initialize();
      if (!mounted || job != _job) return await c.dispose();
      if (_kind == MediaKind.video) await c.prepareForVideoRecording();
      _zoom = 1;
      try {
        _minZoom = await c.getMinZoomLevel();
        // Further than this is only a blur.
        _maxZoom = min(8, await c.getMaxZoomLevel());
      } on CameraException {
        _minZoom = _maxZoom = 1;
      }
      _canFlash = true;
      await _setLight(c);
      if (!mounted || job != _job) return await c.dispose();
      setState(() {
        _camera = c;
        _busy = false;
      });
    } on CameraException catch (e) {
      await c?.dispose();
      if (!mounted || job != _job) return;
      setState(() => _error = e.code.contains('Access') || e.code.contains('ermission')
          ? 'Allow vibeinstantchat to use the camera${_kind == MediaKind.video ? ' and microphone' : ''} in your phone\'s settings.'
          : 'The camera is not available.');
    }
  }

  Future<void> _setLight(CameraController c) async {
    try {
      await c.setFlashMode(_light ?? FlashMode.off);
    } on CameraException {
      _canFlash = false;
    }
  }

  Future<void> _nextFlash() async {
    final c = _camera;
    if (c == null) return;
    _flash = switch (_flash) {
      FlashMode.always => FlashMode.off,
      FlashMode.off when _kind == MediaKind.photo => FlashMode.auto,
      _ => FlashMode.always,
    };
    await _setLight(c);
    if (mounted) setState(() {});
  }

  /// Skips steps the camera is too slow for, but always ends on the last one.
  Future<void> _setZoom(double to) async {
    final c = _camera;
    setState(() => _zoom = to.clamp(_minZoom, _maxZoom));
    if (c == null || _zooming) return;
    _zooming = true;
    try {
      for (double? sent; sent != _zoom && identical(c, _camera);) {
        sent = _zoom;
        await c.setZoomLevel(sent);
      }
    } on CameraException {
      // Stays where it was.
    }
    _zooming = false;
  }

  Widget _round(Widget child, String label, VoidCallback onTap) => CupertinoButton(
      padding: EdgeInsets.zero,
      minimumSize: const Size.square(44),
      onPressed: onTap,
      child: Semantics(
        label: label,
        excludeSemantics: true,
        child: Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0x80000000)),
          child: child,
        ),
      ));

  Widget _preview(CameraController c) {
    final zoom = _zoom.toStringAsFixed(1).replaceFirst('.0', '');
    return Center(
      child: GestureDetector(
        onScaleStart: (_) => _zoomBefore = _zoom,
        onScaleUpdate: (d) {
          if (d.pointerCount > 1) unawaited(_setZoom(_zoomBefore * d.scale));
        },
        child: Stack(alignment: Alignment.bottomCenter, children: [
          CameraPreview(c),
          if (_light case final light?)
            Positioned(
              top: 8,
              right: 8,
              child: _round(
                  Icon(
                      switch (light) {
                        FlashMode.off => CupertinoIcons.bolt_slash_fill,
                        FlashMode.auto => CupertinoIcons.bolt_badge_a_fill,
                        _ => CupertinoIcons.bolt_fill,
                      },
                      size: 20,
                      color: light == FlashMode.off ? CupertinoColors.white : CupertinoColors.systemYellow),
                  switch (light) {
                    FlashMode.off => 'Flash off',
                    FlashMode.auto => 'Flash automatic',
                    _ => 'Flash on',
                  },
                  () => unawaited(_nextFlash())),
            ),
          if (_maxZoom > 1)
            Positioned(
              bottom: 8,
              child: _round(
                  Text('$zoom×',
                      style: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600, color: CupertinoColors.white)),
                  'Zoom $zoom times',
                  // Pinching goes anywhere in between.
                  () => unawaited(_setZoom(
                      const [1.0, 2.0, 4.0].where((z) => z > _zoom + .05 && z <= _maxZoom).firstOrNull ?? 1))),
            ),
        ]),
      ),
    );
  }

  Future<void> _shoot() async {
    final c = _camera;
    if (c == null || _busy) return;
    if (_kind == MediaKind.video && !_recording) {
      setState(() => _busy = true);
      try {
        await c.startVideoRecording();
        _recording = true;
        _stop = Timer(maxVideoTime, () => unawaited(_shoot()));
      } on CameraException {
        _error = 'That did not work. Try again.';
      }
      if (mounted) setState(() => _busy = false);
      return;
    }
    _stop?.cancel();
    setState(() => _busy = true);
    Uint8List? bytes;
    try {
      if (_kind == MediaKind.video) {
        _recording = false;
        bytes = await takeFile((await c.stopVideoRecording()).path);
      } else {
        final raw = await takeFile((await c.takePicture()).path);
        final small = await mediaChannel.invokeMethod<Uint8List>('photo', raw);
        // What a channel returns is read-only. Our own copy can be wiped.
        bytes = small == null ? null : Uint8List.fromList(small);
        raw.fillRange(0, raw.length, 0);
      }
    } on Object {
      bytes = null;
    }
    if (!mounted) {
      bytes?.fillRange(0, bytes.length, 0);
      return;
    }
    setState(() {
      _busy = false;
      _error = bytes == null ? 'That did not work. Try again.' : null;
      _taken = bytes == null ? null : (kind: _kind, bytes: bytes);
      _look = null;
      _ask = null;
    });
    if (bytes != null) unawaited(_check(_kind, bytes));
    // Nothing should keep watching behind the preview.
    if (bytes != null) {
      _camera = null;
      _job++;
      await c.dispose();
    }
  }

  Future<void> _check(MediaKind kind, Uint8List bytes) async {
    final look = widget.allow ? Look.fine : await lookAt(kind, bytes);
    if (!mounted || !identical(_taken?.bytes, bytes)) return;
    if (look != Look.fine) bytes.fillRange(0, bytes.length, 0);
    final ask = look == Look.blocked ? widget.ask?.call() : null;
    setState(() {
      _look = look;
      _ask = ask;
    });
  }

  void _retake() {
    final b = _taken?.bytes;
    b?.fillRange(0, b.length, 0);
    _taken = null;
    unawaited(_start());
  }

  void _send() {
    if (_look != Look.fine) return;
    final t = _taken;
    _taken = null; // Now the caller's.
    Navigator.of(context).pop(t);
  }

  @override
  void dispose() {
    _job++;
    _stop?.cancel();
    final b = _taken?.bytes;
    b?.fillRange(0, b.length, 0);
    unawaited(() async {
      await _camera?.dispose();
      await sweepCamera();
    }());
    super.dispose();
  }

  Widget _text(String label, VoidCallback? onTap, {bool strong = false}) => CupertinoButton(
      onPressed: onTap,
      child: Text(label,
          style: TextStyle(
              fontSize: 17,
              fontWeight: strong ? FontWeight.w600 : null,
              color: CupertinoColors.white.withValues(alpha: onTap == null ? .4 : 1))));

  @override
  Widget build(BuildContext context) {
    final t = _taken, c = _camera;
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.black,
      child: SafeArea(
        child: Column(children: [
          Expanded(
            child: t != null && _look == Look.blocked
                ? Withheld(
                    '${t.kind == MediaKind.photo ? 'Photo' : 'Video'} Blocked',
                    'It seems to show nudity or sexual content, so it has been deleted. '
                        'This was checked on your phone, nobody was told, and it can be wrong.',
                    ask: _ask)
                : t != null && _look == Look.failed
                ? const Withheld('Not Checked', 'It could not be checked, so it cannot be sent. Try again.')
                : t != null
                ? MediaView(t.kind, t.bytes,
                    key: ObjectKey(t.bytes),
                    onReady: (_) {},
                    onError: () => setState(() {
                          _error = 'That did not work. Try again.';
                          _retake();
                        }))
                : c != null
                    ? _preview(c)
                    : Center(
                        child: _error == null
                            ? const CupertinoActivityIndicator(color: CupertinoColors.white)
                            : Padding(
                                padding: const EdgeInsets.all(32),
                                child: Text(_error!,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(color: CupertinoColors.white, fontSize: 17)))),
          ),
          if (t != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                _text('Retake', _retake),
                Text(
                    switch (_look) {
                      null => 'Checking…',
                      Look.fine => 'Ready to send',
                      _ => '',
                    },
                    style: small(context).copyWith(color: CupertinoColors.white.withValues(alpha: .6))),
                _text('Send', _look == Look.fine ? _send : null, strong: true),
              ]),
            )
          else ...[
            if (_error != null && c != null)
              Text(_error!, style: small(context).copyWith(color: CupertinoColors.white)),
            const SizedBox(height: 14),
            if (widget.video)
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                for (final k in MediaKind.values)
                  CupertinoButton(
                      minimumSize: const Size(72, 32),
                      padding: EdgeInsets.zero,
                      onPressed: _recording || _kind == k
                          ? null
                          : () {
                              _kind = k;
                              unawaited(_start());
                            },
                      child: Text(k == MediaKind.photo ? 'Photo' : 'Video',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: _kind == k
                                  ? CupertinoColors.systemYellow
                                  : CupertinoColors.white.withValues(alpha: _recording ? .3 : 1)))),
              ]),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 10, 8, 18),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                SizedBox(width: 90, child: _text('Cancel', () => Navigator.of(context).pop())),
                CupertinoButton(
                    padding: EdgeInsets.zero,
                    onPressed: _busy ? null : _shoot,
                    child: Semantics(
                      button: true,
                      label: _recording ? 'Stop' : 'Take',
                      child: Container(
                        width: 74,
                        height: 74,
                        padding: EdgeInsets.all(_recording ? 20 : 5),
                        decoration: BoxDecoration(
                            shape: BoxShape.circle, border: Border.all(width: 4, color: CupertinoColors.white)),
                        child: DecoratedBox(
                            decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(_recording ? 6 : 32),
                                color: _kind == MediaKind.video ? CupertinoColors.systemRed : CupertinoColors.white)),
                      ),
                    )),
                SizedBox(
                    width: 90,
                    child: IconAction(
                        CupertinoIcons.camera_rotate,
                        'Switch camera',
                        _recording || c == null
                            ? null
                            : () {
                                _side = _side == CameraLensDirection.back
                                    ? CameraLensDirection.front
                                    : CameraLensDirection.back;
                                unawaited(_start());
                              },
                        color: CupertinoColors.white,
                        size: 28)),
              ]),
            ),
          ],
        ]),
      ),
    );
  }
}
