/// Trip planning maths with no Flutter in it: the visiting order and the split into days.
/// Kept apart so it can run in a background isolate (see [planPathIso]) and be unit tested.
///
/// [D] is a square distance table: row/column 0 is where you start, 1..n are the places. It may be
/// asymmetric (road distances differ by direction), so every move below is costed in its own direction.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Places up to this many get the exact best order; more get a near-best one.
const exactMax = 13;

/// Total distance of the open path 0 → seq[0] → seq[1] → … (it does not come back).
double pathCost(List<List<double>> D, List<int> seq) {
  var c = 0.0, cur = 0;
  for (final k in seq) {
    c += D[cur][k];
    cur = k;
  }
  return c;
}

/// The best order: exact for few places, near-best for many.
List<int> planPath(List<List<double>> D) => D.length - 1 <= exactMax ? exactPath(D) : bestPath(D);

/// Entry point for `compute()` (runs in a background isolate).
List<int> planPathIso(List<List<double>> D) => planPath(D);

/// Shortest open path from node 0 through all others (exact, Held–Karp, O(2ⁿ·n²)). For up to [exactMax] places.
List<int> exactPath(List<List<double>> D) {
  final n = D.length - 1;
  if (n <= 0) return [];
  if (n == 1) return [1];
  final full = (1 << n) - 1;
  final dp = Float64List((full + 1) * n)..fillRange(0, (full + 1) * n, double.infinity);
  final par = Int8List((full + 1) * n)..fillRange(0, (full + 1) * n, -1);
  for (var j = 0; j < n; j++) {
    dp[(1 << j) * n + j] = D[0][j + 1];
  }
  for (var m = 1; m <= full; m++) {
    for (var j = 0; j < n; j++) {
      if ((m & (1 << j)) == 0) continue;
      final cur = dp[m * n + j];
      if (cur == double.infinity) continue;
      final row = D[j + 1];
      for (var k = 0; k < n; k++) {
        if ((m & (1 << k)) != 0) continue;
        final i = (m | (1 << k)) * n + k;
        final v = cur + row[k + 1];
        if (v < dp[i] - 1e-9) {
          dp[i] = v;
          par[i] = j;
        }
      }
    }
  }
  var bj = 0;
  for (var j = 1; j < n; j++) {
    if (dp[full * n + j] < dp[full * n + bj]) bj = j;
  }
  final out = <int>[];
  var m = full, j = bj;
  while (j >= 0) {
    out.add(j + 1);
    final pj = par[m * n + j];
    m &= ~(1 << j);
    j = pj;
  }
  return out.reversed.toList();
}

/// Greedy start: always the nearest place not yet visited.
List<int> nearestNeighbour(List<List<double>> D) {
  final n = D.length - 1;
  final left = List<bool>.filled(n + 1, true);
  final seq = <int>[];
  var cur = 0;
  for (var s = 0; s < n; s++) {
    var best = -1;
    for (var k = 1; k <= n; k++) {
      if (left[k] && (best < 0 || D[cur][k] < D[cur][best])) best = k;
    }
    left[best] = false;
    seq.add(best);
    cur = best;
  }
  return seq;
}

/// Near-best open path for many places: nearest-neighbour, then improved with 2-opt and Or-opt.
List<int> bestPath(List<List<double>> D) => improvePath(D, nearestNeighbour(D));

/// Improves [seq0] with 2-opt (reverse a stretch) and Or-opt (move a run of 1–3 places elsewhere) until no move
/// helps. Each move is priced from the few roads it changes (O(1)), not by adding up the whole path again.
List<int> improvePath(List<List<double>> D, List<int> seq0, {int maxPasses = 20}) {
  final s = List<int>.of(seq0);
  final n = s.length;
  if (n < 3) return s;
  // F[p]: path length from position 0 to p in this order; B[p]: the same stretch driven the other way round
  final F = Float64List(n), B = Float64List(n);
  void prefix() {
    for (var p = 1; p < n; p++) {
      F[p] = F[p - 1] + D[s[p - 1]][s[p]];
      B[p] = B[p - 1] + D[s[p]][s[p - 1]];
    }
  }

  int node(int p) => p < 0 ? 0 : s[p];
  prefix();
  var better = true, pass = 0;
  while (better && pass++ < maxPasses) {
    better = false;
    // 2-opt: reverse positions i..k
    for (var i = 0; i < n - 1; i++) {
      for (var k = i + 1; k < n; k++) {
        final a = node(i - 1), last = k == n - 1;
        final old = D[a][s[i]] + (F[k] - F[i]) + (last ? 0 : D[s[k]][s[k + 1]]);
        final now = D[a][s[k]] + (B[k] - B[i]) + (last ? 0 : D[s[i]][s[k + 1]]);
        if (now < old - 1e-6) {
          for (var x = i, y = k; x < y; x++, y--) {
            final t = s[x];
            s[x] = s[y];
            s[y] = t;
          }
          prefix();
          better = true;
        }
      }
    }
    // Or-opt: move the run at positions i..j to another place in the order
    for (var len = 1; len <= 3; len++) {
      for (var i = 0; i + len <= n; i++) {
        final j = i + len - 1;
        final a = node(i - 1), hasB = j + 1 < n, b = hasB ? s[j + 1] : -1;
        final gain = D[a][s[i]] + (hasB ? D[s[j]][b] - D[a][b] : 0.0);
        final rest = [...s.sublist(0, i), ...s.sublist(j + 1)];
        for (var at = 0; at <= rest.length; at++) {
          if (at == i) continue; // where it already is
          final l = at == 0 ? 0 : rest[at - 1], hasR = at < rest.length;
          final add = D[l][s[i]] + (hasR ? D[s[j]][rest[at]] - D[l][rest[at]] : 0.0);
          if (add - gain < -1e-6) {
            final run = s.sublist(i, j + 1);
            s.setAll(0, [...rest.sublist(0, at), ...run, ...rest.sublist(at)]);
            prefix();
            better = true;
            break;
          }
        }
      }
    }
  }
  return s;
}

/// Splits a route into [k] consecutive days so the busiest day is as light as possible (linear partition).
/// Returns the day index of every stop.
List<int> partitionDays(List<double> cost, int k) {
  final n = cost.length;
  final day = List<int>.filled(n, 0);
  if (n == 0 || k <= 1) return day;
  if (k >= n) {
    for (var i = 0; i < n; i++) {
      day[i] = i;
    }
    return day;
  }
  final pre = <double>[0];
  for (final c in cost) {
    pre.add(pre.last + c);
  }
  final m = List.generate(n + 1, (_) => List<double>.filled(k + 1, 0));
  final dd = List.generate(n + 1, (_) => List<int>.filled(k + 1, 0));
  for (var i = 1; i <= n; i++) {
    m[i][1] = pre[i];
  }
  for (var j = 2; j <= k; j++) {
    m[1][j] = pre[1];
  }
  for (var i = 2; i <= n; i++) {
    for (var j = 2; j <= k; j++) {
      var best = double.infinity;
      var bx = 1;
      for (var x = 1; x < i; x++) {
        final v = math.max(m[x][j - 1], pre[i] - pre[x]);
        if (v < best) {
          best = v;
          bx = x;
        }
      }
      m[i][j] = best;
      dd[i][j] = bx;
    }
  }
  var i = n, j = k;
  while (j > 0 && i > 0) {
    final x = (j == 1 || i == 1) ? 0 : dd[i][j];
    for (var q = x; q < i; q++) {
      day[q] = j - 1;
    }
    i = x;
    j--;
  }
  return day;
}
