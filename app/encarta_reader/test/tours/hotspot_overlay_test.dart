import 'package:encarta_reader/src/screens/tours/hotspot_overlay.dart';
import 'package:encarta_3dtours/encarta_3dtours.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math_64.dart';

const _viewport = Size(800, 600);

Hotspot _hotspot(String id, Vector3 anchor) =>
    Hotspot(id: id, text: id, anchor: anchor, angle: 0, icon: 6);

Future<void> _pump(
  WidgetTester tester, {
  required List<Hotspot> hotspots,
  required TourCamera camera,
  Rect? visibleRect,
  Occluders? occluders,
  void Function(Hotspot)? onTap,
}) =>
    tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: _viewport.width,
          height: _viewport.height,
          child: HotspotOverlay(
            hotspots: hotspots,
            camera: camera,
            viewport: _viewport,
            visibleRect: visibleRect,
            occluders: occluders,
            onTap: onTap ?? (_) {},
          ),
        ),
      ),
    ));

void main() {
  testWidgets('tapping a projected marker fires onTap with the hotspot',
      (tester) async {
    Hotspot? tapped;
    await _pump(
      tester,
      hotspots: [_hotspot('_H26', Vector3.zero())],
      camera: OrbitCamera(target: Vector3.zero(), distance: 5),
      onTap: (h) => tapped = h,
    );
    await tester.tap(find.byKey(const ValueKey('hotspot-_H26')));
    expect(tapped?.id, '_H26');
  });

  testWidgets('a hotspot behind solid geometry is culled', (tester) async {
    // Camera at z = -5 looking at the origin; the hotspot sits at z = +2 with
    // a wall across the origin between the two.
    final camera = OrbitCamera(
      target: Vector3.zero(),
      distance: 5,
      azimuth: 0, // eye ends up at +z; anchor placed beyond the wall from it
    );
    final eye = camera.eyePosition();
    final behind = Vector3(0, 0, -2.0);
    // Sanity: the anchor really is on the far side of the wall plane (z = 0).
    expect(eye.z.sign, isNot(behind.z.sign));

    final wall = Occluders.fromTriangles([
      -3, -3, 0, 3, -3, 0, 3, 3, 0, //
      -3, -3, 0, 3, 3, 0, -3, 3, 0,
    ]);

    await _pump(
      tester,
      hotspots: [_hotspot('_BEHIND', behind)],
      camera: camera,
      occluders: wall,
    );
    expect(find.byKey(const ValueKey('hotspot-_BEHIND')), findsNothing);

    // Same scene with no occluders: the marker is placed.
    await _pump(
      tester,
      hotspots: [_hotspot('_BEHIND', behind)],
      camera: camera,
    );
    expect(find.byKey(const ValueKey('hotspot-_BEHIND')), findsOneWidget);
  });

  testWidgets('markers outside visibleRect are dropped', (tester) async {
    final camera = OrbitCamera(target: Vector3.zero(), distance: 5);
    // Projects to the centre of an 800x600 viewport (400, 300).
    final hotspots = [_hotspot('_CENTRE', Vector3.zero())];

    // A visible rect that excludes the right half still contains (400, 300)?
    // No — Rect.contains is exclusive on the right edge, so clip harder.
    await _pump(
      tester,
      hotspots: hotspots,
      camera: camera,
      visibleRect: const Rect.fromLTRB(0, 0, 200, 600),
    );
    expect(find.byKey(const ValueKey('hotspot-_CENTRE')), findsNothing);

    await _pump(
      tester,
      hotspots: hotspots,
      camera: camera,
      visibleRect: const Rect.fromLTRB(0, 0, 800, 600),
    );
    expect(find.byKey(const ValueKey('hotspot-_CENTRE')), findsOneWidget);
  });

  testWidgets('overlapping markers declutter, keeping the nearest',
      (tester) async {
    final camera = OrbitCamera(target: Vector3.zero(), distance: 5);
    // Three anchors along the view axis project to nearly the same pixel; only
    // the one closest to the eye should survive.
    final eye = camera.eyePosition();
    final dir = (Vector3.zero() - eye).normalized();
    final near = eye + dir * 2.0;
    final mid = eye + dir * 3.0;
    final far = eye + dir * 4.0;

    await _pump(
      tester,
      hotspots: [
        _hotspot('_FAR', far),
        _hotspot('_MID', mid),
        _hotspot('_NEAR', near),
      ],
      camera: camera,
    );

    expect(find.byKey(const ValueKey('hotspot-_NEAR')), findsOneWidget);
    expect(find.byKey(const ValueKey('hotspot-_MID')), findsNothing);
    expect(find.byKey(const ValueKey('hotspot-_FAR')), findsNothing);
  });

  testWidgets('a hotspot beyond the max distance is dropped', (tester) async {
    final camera = OrbitCamera(
      target: Vector3.zero(),
      distance: kHotspotMaxDistance + 10,
    );
    await _pump(
      tester,
      hotspots: [_hotspot('_TOOFAR', Vector3.zero())],
      camera: camera,
    );
    expect(find.byKey(const ValueKey('hotspot-_TOOFAR')), findsNothing);
  });
}
