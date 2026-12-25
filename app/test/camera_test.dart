import 'dart:async';
import 'dart:math';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibeinstantchat/screens/camera.dart';

/// A camera that writes down what it is told.
class _Camera extends CameraPlatform {
  final flash = <FlashMode>[], zoom = <double>[];
  bool noFlash = false;
  final _errors = StreamController<CameraErrorEvent>.broadcast();

  @override
  Future<List<CameraDescription>> availableCameras() async => const [
        CameraDescription(name: 'b', lensDirection: CameraLensDirection.back, sensorOrientation: 0),
        CameraDescription(name: 'f', lensDirection: CameraLensDirection.front, sensorOrientation: 0),
      ];
  @override
  Future<int> createCameraWithSettings(CameraDescription d, MediaSettings s) async => 1;
  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int id) =>
      Stream.value(const CameraInitializedEvent(1, 720, 1280, ExposureMode.auto, true, FocusMode.auto, true));
  @override
  Stream<CameraErrorEvent> onCameraError(int id) => _errors.stream; // Never closes, as on a phone.
  @override
  Stream<CameraClosingEvent> onCameraClosing(int id) => const Stream.empty();
  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() => const Stream.empty();
  @override
  Future<void> initializeCamera(int id, {ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown}) async {}
  @override
  Future<void> prepareForVideoRecording() async {}
  @override
  Future<void> dispose(int id) async {}
  @override
  Widget buildPreview(int id) => const ColoredBox(color: Color(0xFF335577));
  @override
  Future<void> setFlashMode(int id, FlashMode m) async {
    if (noFlash) throw PlatformException(code: 'setFlashModeFailed');
    flash.add(m);
  }

  @override
  Future<double> getMinZoomLevel(int id) async => 1;
  @override
  Future<double> getMaxZoomLevel(int id) async => 60;
  @override
  Future<void> setZoomLevel(int id, double z) async {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    zoom.add(z);
  }
}

void main() {
  late _Camera camera;
  setUp(() => CameraPlatform.instance = camera = _Camera());

  Finder button(String label) => find.bySemanticsLabel(label);
  Future<void> open(WidgetTester t) async {
    await t.pumpWidget(const CupertinoApp(home: CameraScreen(video: true)));
    await t.pump(const Duration(milliseconds: 100));
    await t.pump();
  }

  testWidgets('the flash starts off, and only lights a video when asked to', (t) async {
    await open(t);
    expect(camera.flash, [FlashMode.off]);
    await t.tap(button('Flash off'));
    await t.pump();
    expect(camera.flash.last, FlashMode.auto);

    await t.tap(find.text('Video'));
    await t.pump(const Duration(milliseconds: 100));
    await t.pump();
    expect(camera.flash.last, FlashMode.off);
    await t.tap(button('Flash off'));
    await t.pump();
    expect(camera.flash.last, FlashMode.torch);
    await t.tap(button('Flash on'));
    await t.pump();
    expect(camera.flash.last, FlashMode.off);

    await t.tap(find.bySemanticsLabel('Switch camera'));
    await t.pump(const Duration(milliseconds: 100));
    await t.pump();
    expect(button('Flash off'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a camera without a flash still works', (t) async {
    camera.noFlash = true;
    await open(t);
    expect(button('Flash off'), findsNothing);
    expect(button('Take'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('zoom by button and by pinching, within limits', (t) async {
    await open(t);
    for (final next in ['2', '4', '1']) {
      await t.tap(find.bySemanticsLabel(RegExp('^Zoom')));
      await t.pump(const Duration(milliseconds: 100));
      expect(button('Zoom $next times'), findsOneWidget);
      expect(camera.zoom.last, double.parse(next));
    }
    final middle = t.getCenter(find.byType(CameraScreen)) - const Offset(0, 100);
    final a = await t.startGesture(middle - const Offset(10, 0), pointer: 1);
    final b = await t.startGesture(middle + const Offset(10, 0), pointer: 2);
    for (var i = 0; i < 20; i++) {
      await a.moveBy(const Offset(-10, 0));
      await b.moveBy(const Offset(10, 0));
      await t.pump(const Duration(milliseconds: 5));
    }
    await a.up();
    await b.up();
    await t.pump(const Duration(milliseconds: 200));
    expect(camera.zoom.last, 8);
    expect(camera.zoom.reduce(max), 8);
    // Steps the camera had no time for were skipped.
    expect(camera.zoom.length, lessThan(15));
    await t.pumpWidget(const SizedBox());
  });
}
