import '../core/models.dart';
import '../core/util.dart';
import 'crossings.dart';
import 'routing.dart';

/// Where the app's road data comes from (repository pattern): road routes, the roads through a list of points,
/// and the road-distance table between places.
///
/// The app state only talks to [Roads], never to a routing service directly, so the service behind it (OSRM, TomTom,
/// a self-hosted server, saved offline roads) can be changed in one place, and tests can use made-up roads
/// (see [FakeRoads]) instead of the internet.
abstract class Roads {
  /// The roads to choose from between [from] and [to] (through [stops]), best first. [tm]: 'car' or 'motorcycle'.
  Future<List<RouteAlt>> routes(Pt from, Pt to, List<Pt> stops, {String tm = 'car'});

  /// The road leg between each pair of neighbouring points (null where none was found).
  Future<List<Leg?>> legs(String mode, List<LL> pts, {bool nocache = false});

  /// Road km between every pair of points (null where there is no road).
  Future<List<List<double?>>> matrix(List<LL> pts);

  /// From [src] to each of [pts]: [metres, seconds] (null where there is no road).
  Future<List<List<double?>>> table(LL src, List<LL> pts);

  /// The road from [a] to [b] for [mode].
  Future<Leg> leg(LL a, LL b, String mode);
}

/// The real roads: OSRM (free), with TomTom live traffic when it is set up (see [Routing]).
/// Road crossings the map does not have, learned from driving, shorten the routes (see [Crossings]).
class LiveRoads implements Roads {
  const LiveRoads();
  @override
  Future<List<RouteAlt>> routes(Pt from, Pt to, List<Pt> stops, {String tm = 'car'}) =>
      _routes(from, to, stops, tm);

  Future<List<RouteAlt>> _routes(Pt from, Pt to, List<Pt> stops, String tm) async {
    final l = await Future.wait([
      Routing.altRoutes(from, to, stops, tm: tm),
      // other drivers' crossings around the start, fetched meanwhile (never waited for longer than the 3 s)
      Crossings.i.refresh(from.ll).timeout(const Duration(seconds: 3), onTimeout: () {}).then((_) => <RouteAlt>[]),
    ]);
    // a route may now be the shortest / fastest one: put them in order again
    return Routing.rank(Crossings.i.applyAll(l.first));
  }

  @override
  Future<List<Leg?>> legs(String mode, List<LL> pts, {bool nocache = false}) =>
      Routing.routeLegs(mode, pts, nocache: nocache).then((l) => mode == 'foot' ? l : [for (final x in l) x == null ? null : Crossings.i.apply(x)]);
  @override
  Future<List<List<double?>>> matrix(List<LL> pts) => Routing.matrix(pts);
  @override
  Future<List<List<double?>>> table(LL src, List<LL> pts) => Routing.table(src, pts);
  @override
  Future<Leg> leg(LL a, LL b, String mode) =>
      Routing.legRoute(a, b, mode).then((l) => mode == 'foot' ? l : Crossings.i.apply(l));
}

/// Made-up roads for tests: straight lines, road km = straight km × [wind].
class FakeRoads implements Roads {
  final double wind;
  int calls = 0;
  FakeRoads({this.wind = 1.3});

  double _km(LL a, LL b) => havLL(a, b) * wind;

  @override
  Future<List<RouteAlt>> routes(Pt from, Pt to, List<Pt> stops, {String tm = 'car'}) async => [];

  @override
  Future<List<Leg?>> legs(String mode, List<LL> pts, {bool nocache = false}) async {
    calls++;
    return [for (var i = 0; i + 1 < pts.length; i++) Leg([pts[i], pts[i + 1]], _km(pts[i], pts[i + 1]), _km(pts[i], pts[i + 1]) / 40 * 60, [])];
  }

  @override
  Future<List<List<double?>>> matrix(List<LL> pts) async {
    calls++;
    return [
      for (final a in pts) [for (final b in pts) _km(a, b)]
    ];
  }

  @override
  Future<List<List<double?>>> table(LL src, List<LL> pts) async {
    calls++;
    return [
      for (final p in pts) [_km(src, p) * 1000, _km(src, p) / 40 * 3600]
    ];
  }

  @override
  Future<Leg> leg(LL a, LL b, String mode) async => (await legs(mode, [a, b])).first!;
}
