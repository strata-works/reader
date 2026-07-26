import 'dart:typed_data';

import 'package:vector_math/vector_math_64.dart';

/// The tour's solid geometry — walls, floors, roofs — as a triangle soup with
/// a bounding-volume hierarchy over it, queried for line-of-sight.
///
/// Backed by the occluder sidecar that tool/materialize_tour_assets.py writes
/// alongside the walkmap: every non-sky, non-cut-out triangle above a minimum
/// area. Same byte format as [Walkmap]: `u32 triCount` (LE), then
/// `triCount * 9` LE f32 — three xyz vertices per triangle.
///
/// The hotspot overlay uses this to answer "can the camera actually see this
/// anchor", so a marker for something behind the Parthenon stays hidden
/// instead of floating over the wall in front of it.
class Occluders {
  final Float64List _tris; // 9 doubles per triangle

  // Flat BVH over triangle indices. Each node occupies one slot in _nodeMin /
  // _nodeMax (6 doubles) plus one in _nodeMeta (3 ints):
  //   [left, right, start]  interior: left/right child slots, start = -1
  //   [start, count, -2]    leaf: range into _order
  final Float64List _nodeBounds; // 6 per node: minx,miny,minz,maxx,maxy,maxz
  final Int32List _nodeMeta; // 3 per node
  final Int32List _order; // triangle indices, permuted by the build
  final int _nodeCount;

  Occluders._(
    this._tris,
    this._nodeBounds,
    this._nodeMeta,
    this._order,
    this._nodeCount,
  );

  /// Builds from a flat `[ax,ay,az, bx,by,bz, cx,cy,cz, ...]` list.
  factory Occluders.fromTriangles(List<double> flatXyz) {
    assert(flatXyz.length % 9 == 0);
    final tris = Float64List.fromList(flatXyz);
    final count = tris.length ~/ 9;
    if (count == 0) {
      return Occluders._(tris, Float64List(0), Int32List(0), Int32List(0), 0);
    }
    return _BvhBuilder(tris, count).build();
  }

  factory Occluders.fromBytes(ByteData bytes) {
    final count = bytes.getUint32(0, Endian.little);
    final flat = List<double>.generate(
      count * 9,
      (i) => bytes.getFloat32(4 + i * 4, Endian.little),
    );
    return Occluders.fromTriangles(flat);
  }

  int get triangleCount => _tris.length ~/ 9;

  /// Whether the open segment [from] -> [to] reaches [to] without crossing
  /// solid geometry.
  ///
  /// Both endpoints are nudged inward by [epsilon] along the segment so that
  /// an anchor sitting exactly on the surface it labels (which is the norm —
  /// the authored anchors hug walls and plinths) does not occlude itself.
  bool hasLineOfSight(Vector3 from, Vector3 to, {double epsilon = 0.05}) {
    if (_nodeCount == 0) return true;
    final delta = to - from;
    final distance = delta.length;
    if (distance <= 2 * epsilon) return true;
    final dir = delta / distance;
    final start = from + dir * epsilon;
    final maxT = distance - 2 * epsilon;
    return !_anyHit(start, dir, maxT);
  }

  bool _anyHit(Vector3 origin, Vector3 dir, double maxT) {
    // Precomputed inverse direction for the slab test; infinities are fine and
    // behave correctly for axis-parallel rays.
    final invX = 1.0 / dir.x, invY = 1.0 / dir.y, invZ = 1.0 / dir.z;
    final stack = <int>[0];
    while (stack.isNotEmpty) {
      final node = stack.removeLast();
      if (!_slabHit(node, origin, invX, invY, invZ, maxT)) continue;
      final meta = node * 3;
      if (_nodeMeta[meta + 2] == -2) {
        final start = _nodeMeta[meta], count = _nodeMeta[meta + 1];
        for (var i = start; i < start + count; i++) {
          if (_triangleHit(_order[i], origin, dir, maxT)) return true;
        }
      } else {
        stack.add(_nodeMeta[meta]);
        stack.add(_nodeMeta[meta + 1]);
      }
    }
    return false;
  }

  bool _slabHit(
    int node,
    Vector3 o,
    double invX,
    double invY,
    double invZ,
    double maxT,
  ) {
    final b = node * 6;
    var t0 = 0.0, t1 = maxT;

    var lo = (_nodeBounds[b] - o.x) * invX;
    var hi = (_nodeBounds[b + 3] - o.x) * invX;
    if (lo > hi) {
      final tmp = lo;
      lo = hi;
      hi = tmp;
    }
    if (lo > t0) t0 = lo;
    if (hi < t1) t1 = hi;
    if (t0 > t1) return false;

    lo = (_nodeBounds[b + 1] - o.y) * invY;
    hi = (_nodeBounds[b + 4] - o.y) * invY;
    if (lo > hi) {
      final tmp = lo;
      lo = hi;
      hi = tmp;
    }
    if (lo > t0) t0 = lo;
    if (hi < t1) t1 = hi;
    if (t0 > t1) return false;

    lo = (_nodeBounds[b + 2] - o.z) * invZ;
    hi = (_nodeBounds[b + 5] - o.z) * invZ;
    if (lo > hi) {
      final tmp = lo;
      lo = hi;
      hi = tmp;
    }
    if (lo > t0) t0 = lo;
    if (hi < t1) t1 = hi;
    return t0 <= t1;
  }

  /// Möller–Trumbore, double-sided (Encarta's walls are single-sided shells,
  /// so back faces have to block too).
  bool _triangleHit(int tri, Vector3 o, Vector3 d, double maxT) {
    final t = tri * 9;
    final e1x = _tris[t + 3] - _tris[t];
    final e1y = _tris[t + 4] - _tris[t + 1];
    final e1z = _tris[t + 5] - _tris[t + 2];
    final e2x = _tris[t + 6] - _tris[t];
    final e2y = _tris[t + 7] - _tris[t + 1];
    final e2z = _tris[t + 8] - _tris[t + 2];

    final px = d.y * e2z - d.z * e2y;
    final py = d.z * e2x - d.x * e2z;
    final pz = d.x * e2y - d.y * e2x;
    final det = e1x * px + e1y * py + e1z * pz;
    if (det.abs() < 1e-12) return false;

    final inv = 1.0 / det;
    final sx = o.x - _tris[t];
    final sy = o.y - _tris[t + 1];
    final sz = o.z - _tris[t + 2];
    final u = (sx * px + sy * py + sz * pz) * inv;
    if (u < 0.0 || u > 1.0) return false;

    final qx = sy * e1z - sz * e1y;
    final qy = sz * e1x - sx * e1z;
    final qz = sx * e1y - sy * e1x;
    final v = (d.x * qx + d.y * qy + d.z * qz) * inv;
    if (v < 0.0 || u + v > 1.0) return false;

    final hit = (e2x * qx + e2y * qy + e2z * qz) * inv;
    return hit > 0.0 && hit < maxT;
  }
}

/// Median-split BVH build. Kept private to this file: [Occluders] is the only
/// consumer and the layout is an implementation detail.
class _BvhBuilder {
  static const int _maxLeafSize = 8;

  final Float64List tris;
  final int count;
  late final Int32List order;
  late final Float64List centroids; // 3 per triangle
  final List<double> bounds = []; // 6 per node
  final List<int> meta = []; // 3 per node

  _BvhBuilder(this.tris, this.count) {
    order = Int32List(count);
    centroids = Float64List(count * 3);
    for (var i = 0; i < count; i++) {
      order[i] = i;
      final t = i * 9;
      centroids[i * 3] = (tris[t] + tris[t + 3] + tris[t + 6]) / 3.0;
      centroids[i * 3 + 1] = (tris[t + 1] + tris[t + 4] + tris[t + 7]) / 3.0;
      centroids[i * 3 + 2] = (tris[t + 2] + tris[t + 5] + tris[t + 8]) / 3.0;
    }
  }

  Occluders build() {
    _build(0, count);
    return Occluders._(
      tris,
      Float64List.fromList(bounds),
      Int32List.fromList(meta),
      order,
      meta.length ~/ 3,
    );
  }

  /// Builds the node covering `order[start, start+len)` and returns its slot.
  int _build(int start, int len) {
    final slot = meta.length ~/ 3;
    final b = _boundsOf(start, len);
    bounds.addAll(b);
    meta.addAll([0, 0, 0]);

    if (len <= _maxLeafSize) {
      meta[slot * 3] = start;
      meta[slot * 3 + 1] = len;
      meta[slot * 3 + 2] = -2; // leaf marker
      return slot;
    }

    // Split along the widest axis of the centroid spread, at the median.
    var axis = 0;
    var widest = b[3] - b[0];
    if (b[4] - b[1] > widest) {
      widest = b[4] - b[1];
      axis = 1;
    }
    if (b[5] - b[2] > widest) axis = 2;

    final slice = order.sublist(start, start + len)
      ..sort((p, q) => centroids[p * 3 + axis].compareTo(centroids[q * 3 + axis]));
    order.setRange(start, start + len, slice);

    final mid = len ~/ 2;
    final left = _build(start, mid);
    final right = _build(start + mid, len - mid);
    meta[slot * 3] = left;
    meta[slot * 3 + 1] = right;
    meta[slot * 3 + 2] = -1; // interior marker
    return slot;
  }

  List<double> _boundsOf(int start, int len) {
    var minX = double.infinity, minY = double.infinity, minZ = double.infinity;
    var maxX = -double.infinity,
        maxY = -double.infinity,
        maxZ = -double.infinity;
    for (var i = start; i < start + len; i++) {
      final t = order[i] * 9;
      for (var v = 0; v < 3; v++) {
        final x = tris[t + v * 3], y = tris[t + v * 3 + 1], z = tris[t + v * 3 + 2];
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (z < minZ) minZ = z;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
        if (z > maxZ) maxZ = z;
      }
    }
    return [minX, minY, minZ, maxX, maxY, maxZ];
  }
}
