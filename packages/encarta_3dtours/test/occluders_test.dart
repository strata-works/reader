import 'dart:typed_data';

import 'package:encarta_3dtours/encarta_3dtours.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math_64.dart';

/// A 2x2 quad in the XY plane at z = 0, spanning x,y in [-1, 1].
List<double> _wallAtZ(double z) => [
      -1, -1, z, 1, -1, z, 1, 1, z, //
      -1, -1, z, 1, 1, z, -1, 1, z,
    ];

void main() {
  group('Occluders', () {
    test('an empty set never blocks', () {
      final o = Occluders.fromTriangles([]);
      expect(o.triangleCount, 0);
      expect(
        o.hasLineOfSight(Vector3(0, 0, -5), Vector3(0, 0, 5)),
        isTrue,
      );
    });

    test('a wall between the endpoints blocks the segment', () {
      final o = Occluders.fromTriangles(_wallAtZ(0));
      expect(
        o.hasLineOfSight(Vector3(0, 0, -5), Vector3(0, 0, 5)),
        isFalse,
      );
    });

    test('a segment that stops short of the wall is clear', () {
      final o = Occluders.fromTriangles(_wallAtZ(0));
      expect(
        o.hasLineOfSight(Vector3(0, 0, -5), Vector3(0, 0, -1)),
        isTrue,
      );
    });

    test('a segment passing beside the wall is clear', () {
      final o = Occluders.fromTriangles(_wallAtZ(0));
      expect(
        o.hasLineOfSight(Vector3(5, 0, -5), Vector3(5, 0, 5)),
        isTrue,
      );
    });

    test('back faces block too (walls are single-sided shells)', () {
      final o = Occluders.fromTriangles(_wallAtZ(0));
      expect(
        o.hasLineOfSight(Vector3(0, 0, 5), Vector3(0, 0, -5)),
        isFalse,
      );
    });

    test('an anchor sitting on the surface it labels is not self-occluded', () {
      final o = Occluders.fromTriangles(_wallAtZ(0));
      // Target exactly on the wall plane, viewed head-on.
      expect(
        o.hasLineOfSight(Vector3(0, 0, -5), Vector3(0, 0, 0)),
        isTrue,
      );
    });

    test('the BVH agrees with brute force over many triangles', () {
      // A grid of small walls at varying depths, enough to force a deep tree.
      final tris = <double>[];
      for (var i = 0; i < 200; i++) {
        final z = i * 0.5;
        tris.addAll([
          -0.2, -0.2, z, 0.2, -0.2, z, 0.2, 0.2, z, //
        ]);
      }
      final o = Occluders.fromTriangles(tris);
      expect(o.triangleCount, 200);
      // Straight down the axis through every wall: blocked.
      expect(
        o.hasLineOfSight(Vector3(0, 0, -1), Vector3(0, 0, 120)),
        isFalse,
      );
      // Parallel but offset clear of all of them.
      expect(
        o.hasLineOfSight(Vector3(3, 3, -1), Vector3(3, 3, 120)),
        isTrue,
      );
    });

    test('fromBytes round-trips the sidecar format', () {
      final tris = _wallAtZ(0);
      final bytes = ByteData(4 + tris.length * 4)
        ..setUint32(0, tris.length ~/ 9, Endian.little);
      for (var i = 0; i < tris.length; i++) {
        bytes.setFloat32(4 + i * 4, tris[i], Endian.little);
      }
      final o = Occluders.fromBytes(bytes);
      expect(o.triangleCount, 2);
      expect(o.hasLineOfSight(Vector3(0, 0, -5), Vector3(0, 0, 5)), isFalse);
    });
  });
}
