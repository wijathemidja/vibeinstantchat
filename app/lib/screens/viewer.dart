import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';

import '../look.dart';
import '../media.dart';
import '../theme.dart';
import 'nudity.dart';

/// Shows a photo or plays a video, straight from memory.
class MediaView extends StatefulWidget {
  const MediaView(this.kind, this.bytes, {super.key, required this.onReady, required this.onError});
  final MediaKind kind;
  final Uint8List bytes;

  /// Called with how long it lasts once something is visible. Zero for photos.
  final void Function(Duration length) onReady;
  final VoidCallback onError;
  @override
  State<MediaView> createState() => _MediaViewState();
}

class _MediaViewState extends State<MediaView> {
  ui.Image? _image;
  ({int texture, double width, double height, int turns})? _video;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      var length = Duration.zero;
      if (widget.kind == MediaKind.photo) {
        // Decoded by hand, because Flutter's own image widgets keep a cache.
        final buffer = await ui.ImmutableBuffer.fromUint8List(widget.bytes);
        final d = await ui.ImageDescriptor.encoded(buffer);
        // A tiny file can claim to be enormous and use up all memory.
        if (d.width > maxPhotoSide || d.height > maxPhotoSide) throw const FormatException();
        final codec = await d.instantiateCodec();
        final image = (await codec.getNextFrame()).image;
        codec.dispose();
        d.dispose();
        buffer.dispose();
        if (!mounted) return image.dispose();
        setState(() => _image = image);
      } else {
        final v = (await mediaChannel.invokeMapMethod<String, Object?>('play', widget.bytes))!;
        if (!mounted) return;
        setState(() => _video = (
              texture: v['texture']! as int,
              width: v['width']! as double,
              height: v['height']! as double,
              turns: v['quarterTurns']! as int,
            ));
        length = Duration(milliseconds: v['milliseconds']! as int);
      }
      widget.onReady(length);
    } on Object {
      if (mounted) widget.onError();
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    if (widget.kind == MediaKind.video) unawaited(mediaChannel.invokeMethod<void>('stop'));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = _video;
    return Center(
      child: _image != null
          ? RawImage(image: _image, fit: BoxFit.contain, width: double.infinity, height: double.infinity)
          : v != null
              ? RotatedBox(
                  quarterTurns: v.turns,
                  child: AspectRatio(aspectRatio: v.width / v.height, child: Texture(textureId: v.texture)))
              : const CupertinoActivityIndicator(color: CupertinoColors.white),
    );
  }
}

/// Says why a photo or video is not there.
class Withheld extends StatelessWidget {
  const Withheld(this.heading, this.detail, {super.key, this.ask});
  final String heading, detail;

  /// Someone to offer a choice about, the first time only.
  final Contact? ask;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, spacing: 10, children: [
          const Icon(CupertinoIcons.eye_slash, size: 52, color: CupertinoColors.white),
          Text(heading,
              textAlign: TextAlign.center,
              style: const TextStyle(color: CupertinoColors.white, fontSize: 22, fontWeight: FontWeight.w600)),
          Text(detail,
              textAlign: TextAlign.center,
              style: TextStyle(color: CupertinoColors.white.withValues(alpha: .7), fontSize: 16, height: 1.35)),
          if (ask case final person?) ...[
            const SizedBox(height: 14),
            Button('Keep Blocking', onTap: () => Navigator.of(context).pop()),
            CupertinoButton(
                onPressed: () => offerNudity(context, person, replace: true),
                child: const Text('Other Options', style: TextStyle(color: CupertinoColors.white))),
          ],
        ]),
      );
}

/// A photo or video from a chat. Whoever opened it wipes [bytes].
class MediaScreen extends StatefulWidget {
  const MediaScreen(this.kind, this.bytes,
      {super.key, this.allow = false, this.checked = false, this.onChecked, this.onRefused, this.ask});

  /// Whether nudity is let through.
  final bool allow;

  /// Whether it was checked before and found fine.
  final bool checked;
  final VoidCallback? onChecked;

  /// Called when it must not be shown, so that it can be wiped.
  final VoidCallback? onRefused;

  /// Called when something is blocked, for whom to offer a choice about.
  final Contact? Function()? ask;
  final MediaKind kind;
  final Uint8List bytes;
  @override
  State<MediaScreen> createState() => _MediaScreenState();
}

class _MediaScreenState extends State<MediaScreen> {
  bool _failed = false;

  /// Set when a video has ended.
  bool _over = false;
  int _plays = 0;
  Timer? _end;

  /// Null while checking. Nothing is shown before it is known.
  late Look? _look = widget.allow || widget.checked ? Look.fine : null;
  Contact? _ask;

  @override
  void initState() {
    super.initState();
    if (_look == null) unawaited(_check());
  }

  Future<void> _check() async {
    final look = await lookAt(widget.kind, widget.bytes);
    if (look == Look.blocked) widget.onRefused?.call();
    if (!mounted) return;
    if (look == Look.fine) widget.onChecked?.call();
    final ask = look == Look.blocked ? widget.ask?.call() : null;
    setState(() {
      _look = look;
      _ask = ask;
    });
  }

  void _ready(Duration length) {
    if (widget.kind == MediaKind.video) {
      _end = Timer(length, () => setState(() => _over = true));
    }
  }

  @override
  void dispose() {
    _end?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CupertinoPageScaffold(
        backgroundColor: CupertinoColors.black,
        child: Stack(fit: StackFit.expand, children: [
          if (_look == null)
            const Center(child: CupertinoActivityIndicator(color: CupertinoColors.white))
          else if (_look == Look.blocked)
            Withheld(
                '${widget.kind == MediaKind.photo ? 'Photo' : 'Video'} Blocked',
                'It seems to show nudity or sexual content, so it has been deleted. '
                    'This was checked on your phone, nobody was told, and it can be wrong.',
                ask: _ask)
          else if (_failed || _look == Look.failed)
            const Withheld('Not Shown', 'It could not be opened or checked.')
          else if (_over)
            Center(
              child: IconAction(CupertinoIcons.arrow_counterclockwise, 'Play again',
                  () => setState(() {
                        _over = false;
                        _plays++;
                      }),
                  color: CupertinoColors.white, size: 44),
            )
          else
            MediaView(widget.kind, widget.bytes,
                key: ValueKey(_plays), onReady: _ready, onError: () => setState(() => _failed = true)),
          SafeArea(
            child: Align(
              alignment: Alignment.topRight,
              child: CupertinoButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const DecoratedBox(
                  decoration: BoxDecoration(shape: BoxShape.circle, color: Color(0x80000000)),
                  child: SizedBox.square(
                    dimension: 40,
                    child: Icon(CupertinoIcons.xmark, semanticLabel: 'Close', size: 18, color: CupertinoColors.white),
                  ),
                ),
              ),
            ),
          ),
        ]),
      );
}
