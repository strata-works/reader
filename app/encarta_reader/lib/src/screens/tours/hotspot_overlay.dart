import 'package:encarta_3dtours/encarta_3dtours.dart';
import 'package:flutter/material.dart';
import 'package:vector_math/vector_math_64.dart' show Vector2;

/// How far a hotspot can be from the eye and still show a marker, in world
/// units. The whole site is only ~16 x 29 units across, so this reaches
/// comfortably across it while dropping markers you could not read anyway.
const double kHotspotMaxDistance = 34.0;

/// Markers nearer than this stay at full size; beyond it they shrink toward
/// [_kMinMarkerScale] so distance reads visually.
const double kHotspotNearDistance = 6.0;

const double _kMinMarkerScale = 0.55;
const double _kMarkerSize = 28.0;

/// Minimum screen-space gap between two markers. When two land closer than
/// this the farther one is dropped, so a row of anchors receding down the
/// site reads as a couple of markers rather than a pile of overlapping coins.
const double kHotspotDeclutterRadius = 26.0;

/// A hotspot that survived culling, with everything needed to lay it out.
class _PlacedHotspot {
  final Hotspot hotspot;
  final Vector2 screen;
  final double distance;
  const _PlacedHotspot(this.hotspot, this.screen, this.distance);
}

/// Renderer-agnostic tappable overlay that projects each [Hotspot]'s 3-D
/// anchor to screen space via [camera] and lays a marker over it. Meant to
/// sit in a [Stack] above the 3-D [TourView] (Task 7).
///
/// Projection alone is not enough to look right. Three further rules, all
/// applied here so they stay testable without a live GL frame:
///
///  * **Occlusion** — [occluders] raycasts eye->anchor, so a hotspot behind
///    the Parthenon does not float over the wall in front of it.
///  * **Chrome clipping** — markers are confined to [visibleRect], the part
///    of the viewport not covered by the header and stops panel. The 3-D
///    scene renders full-bleed behind translucent chrome, so without this
///    markers appear (and stay tappable) underneath the panel.
///  * **Distance falloff + declutter** — far markers shrink and fade, and a
///    marker is dropped when a nearer one already occupies that spot.
class HotspotOverlay extends StatelessWidget {
  final List<Hotspot> hotspots;
  final TourCamera camera;
  final Size viewport;
  final void Function(Hotspot) onTap;

  /// The sub-rect of [viewport] that is actually showing unobstructed 3-D.
  /// Defaults to the whole viewport.
  final Rect? visibleRect;

  /// Solid geometry for line-of-sight tests. Null disables occlusion culling
  /// (e.g. the sidecar is missing, or in widget tests).
  final Occluders? occluders;

  const HotspotOverlay({
    super.key,
    required this.hotspots,
    required this.camera,
    required this.viewport,
    required this.onTap,
    this.visibleRect,
    this.occluders,
  });

  @override
  Widget build(BuildContext context) {
    final bounds = visibleRect ?? (Offset.zero & viewport);
    final viewProj =
        camera.viewProjectionMatrix(viewport.width / viewport.height);
    final eye = camera.eyePosition();
    final solids = occluders;

    final placed = <_PlacedHotspot>[];
    for (final h in hotspots) {
      final s =
          projectToScreen(h.anchor, viewProj, viewport.width, viewport.height);
      if (s == null) continue; // behind the camera
      if (!bounds.contains(Offset(s.x, s.y))) continue;

      final distance = (h.anchor - eye).length;
      if (distance > kHotspotMaxDistance) continue;
      if (solids != null && !solids.hasLineOfSight(eye, h.anchor)) continue;

      placed.add(_PlacedHotspot(h, s, distance));
    }

    // Nearest first, so declutter always keeps the closest of a cluster.
    placed.sort((a, b) => a.distance.compareTo(b.distance));

    final kept = <_PlacedHotspot>[];
    for (final p in placed) {
      var crowded = false;
      for (final k in kept) {
        final dx = p.screen.x - k.screen.x, dy = p.screen.y - k.screen.y;
        if (dx * dx + dy * dy <
            kHotspotDeclutterRadius * kHotspotDeclutterRadius) {
          crowded = true;
          break;
        }
      }
      if (!crowded) kept.add(p);
    }

    // Paint far markers first so nearer ones win the overlap.
    final markers = <Widget>[];
    for (final p in kept.reversed) {
      final size = _kMarkerSize * _scaleFor(p.distance);
      markers.add(Positioned(
        left: p.screen.x - size / 2,
        top: p.screen.y - size / 2,
        child: GestureDetector(
          key: ValueKey('hotspot-${p.hotspot.id}'),
          onTap: () => onTap(p.hotspot),
          child: _Marker(size: size, opacity: _opacityFor(p.distance)),
        ),
      ));
    }
    return Stack(children: markers);
  }

  static double _scaleFor(double distance) {
    if (distance <= kHotspotNearDistance) return 1.0;
    final t = ((distance - kHotspotNearDistance) /
            (kHotspotMaxDistance - kHotspotNearDistance))
        .clamp(0.0, 1.0);
    return 1.0 - (1.0 - _kMinMarkerScale) * t;
  }

  static double _opacityFor(double distance) {
    // Only the far third of the range fades, so mid-distance markers stay
    // fully legible.
    const fadeStart = kHotspotMaxDistance * 0.66;
    if (distance <= fadeStart) return 1.0;
    final t = ((distance - fadeStart) / (kHotspotMaxDistance - fadeStart))
        .clamp(0.0, 1.0);
    return 1.0 - 0.55 * t;
  }
}

class _Marker extends StatelessWidget {
  final double size;
  final double opacity;

  const _Marker({required this.size, required this.opacity});

  @override
  Widget build(BuildContext context) => Opacity(
        opacity: opacity,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: Colors.amber.withValues(alpha: 0.85),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.black54, width: 1.5),
          ),
          child: Icon(
            Icons.info_outline,
            size: size * 0.57,
            color: Colors.black87,
          ),
        ),
      );
}
