import 'dart:math' show max, min, sqrt;

import 'package:flutter/painting.dart' show Axis, Rect;

enum PaneSide {
  start(Axis.horizontal, first: true),
  end(Axis.horizontal, first: false),
  above(Axis.vertical, first: true),
  below(Axis.vertical, first: false);

  const PaneSide(this.axis, {required this.first});

  final Axis axis;
  final bool first;
}

sealed class PaneNode<T extends Object> {
  const PaneNode();

  static const most = 16;

  static PaneNode<T> grid<T extends Object>(List<T> panes) {
    final columns = sqrt(panes.length).ceil();
    return _joined(Axis.vertical, [
      for (var at = 0; at < panes.length; at += columns)
        _joined(Axis.horizontal, [for (final pane in panes.skip(at).take(columns)) PaneLeaf(pane)]),
    ]);
  }

  static PaneNode<T> _joined<T extends Object>(Axis axis, List<PaneNode<T>> children, [List<double>? shares]) {
    if (children.length == 1) return children.single;
    final given = shares ?? List.filled(children.length, 1.0);
    final whole = given.reduce((sum, share) => sum + share);
    final parts = [
      for (final (i, child) in children.indexed)
        if (child is PaneSplit<T> && child.axis == axis)
          for (final (j, inner) in child.children.indexed) (inner, given[i] / whole * child.shares[j])
        else
          (child, given[i] / whole),
    ];
    return PaneSplit._(axis, [for (final (node, _) in parts) node], [for (final (_, share) in parts) share]);
  }

  static PaneNode<int>? fromJson(Object? json) {
    if (json is int) return PaneLeaf(json);
    if (json case {
      'axis': final String axis,
      'panes': final List<dynamic> panes,
      'shares': final List<dynamic> shares,
    } when panes.isNotEmpty && panes.length == shares.length && shares.every((s) => s is num && s > 0)) {
      final children = [for (final pane in panes) ?fromJson(pane)];
      if (children.length < panes.length) return null;
      return _joined(axis == 'column' ? Axis.vertical : Axis.horizontal, children, [
        for (final share in shares) (share as num).toDouble(),
      ]);
    }
    return null;
  }

  Object toJson(int Function(T pane) numberOf);

  int abreast(Axis axis);

  List<T> get panes;

  PaneNode<R>? mapped<R extends Object>(R? Function(T pane) convert);

  PaneNode<T>? without(T gone) => mapped((pane) => pane == gone ? null : pane);

  PaneNode<T> withBeside(T target, PaneSide side, T added);

  Map<T, Rect> _placesIn(Rect box);

  static const _usualWindow = Rect.fromLTWH(0, 0, 1.6, 1);

  PaneSide roomierSide(T pane) => _roomierSideOf(_placesIn(_usualWindow)[pane]!);

  static PaneSide _roomierSideOf(Rect place) => place.width >= place.height ? PaneSide.end : PaneSide.below;

  PaneNode<T> withAdded(T added) {
    final largest = _placesIn(
      _usualWindow,
    ).entries.reduce((best, next) => _area(next.value) > _area(best.value) + 1e-6 ? next : best);
    return withBeside(largest.key, _roomierSideOf(largest.value), added);
  }

  static double _area(Rect place) => place.width * place.height;

  bool grow(T pane, double by);

  T? neighbour(T from, PaneSide side) {
    final places = _placesIn(const Rect.fromLTWH(0, 0, 1, 1));
    final here = places.remove(from)!;
    final across = side.axis == Axis.horizontal;
    const rounding = 1e-6;
    double gap(Rect other) => switch (side) {
      PaneSide.start => here.left - other.right,
      PaneSide.end => other.left - here.right,
      PaneSide.above => here.top - other.bottom,
      PaneSide.below => other.top - here.bottom,
    };
    double shared(Rect other) {
      final both = here.intersect(
        across ? Rect.fromLTRB(0, other.top, 1, other.bottom) : Rect.fromLTRB(other.left, 0, other.right, 1),
      );
      return across ? both.height : both.width;
    }

    final beside = [
      for (final MapEntry(key: pane, value: place) in places.entries)
        if (gap(place).abs() < rounding && shared(place) > rounding) (pane, shared(place)),
    ];
    if (beside.isEmpty) return null;
    return beside.reduce((best, next) => next.$2 > best.$2 + rounding ? next : best).$1;
  }
}

final class PaneLeaf<T extends Object> extends PaneNode<T> {
  const PaneLeaf(this.pane);

  final T pane;

  @override
  Object toJson(int Function(T pane) numberOf) => numberOf(pane);

  @override
  int abreast(Axis axis) => 1;

  @override
  List<T> get panes => [pane];

  @override
  PaneNode<R>? mapped<R extends Object>(R? Function(T pane) convert) => switch (convert(pane)) {
    final converted? => PaneLeaf(converted),
    null => null,
  };

  @override
  PaneNode<T> withBeside(T target, PaneSide side, T added) => pane != target
      ? this
      : PaneNode._joined(side.axis, side.first ? [PaneLeaf(added), this] : [this, PaneLeaf(added)]);

  @override
  bool grow(T pane, double by) => pane == this.pane;

  @override
  Map<T, Rect> _placesIn(Rect box) => {pane: box};
}

final class PaneSplit<T extends Object> extends PaneNode<T> {
  const PaneSplit._(this.axis, this.children, this.shares);

  final Axis axis;
  final List<PaneNode<T>> children;
  final List<double> shares;

  @override
  Object toJson(int Function(T pane) numberOf) => {
    'axis': axis == Axis.vertical ? 'column' : 'row',
    'panes': [for (final child in children) child.toJson(numberOf)],
    'shares': shares,
  };

  @override
  int abreast(Axis axis) => children
      .map((child) => child.abreast(axis))
      .reduce((sum, next) => axis == this.axis ? sum + next : max(sum, next));

  List<double> leastSizes(double room, {required double usual}) {
    final least = min(usual, room / abreast(axis));
    return [for (final child in children) child.abreast(axis) * least];
  }

  List<double> sizes(double room, {required double usual}) {
    final least = leastSizes(room, usual: usual);
    final tooSmall = <int>{};
    while (true) {
      final left = tooSmall.fold(room, (left, i) => left - least[i]);
      final whole = shares.indexed.fold(0.0, (sum, share) => tooSmall.contains(share.$1) ? sum : sum + share.$2);
      final sizes = [for (final (i, share) in shares.indexed) tooSmall.contains(i) ? least[i] : left * share / whole];
      final found = [
        for (final (i, size) in sizes.indexed)
          if (size < least[i]) i,
      ];
      if (found.isEmpty) return sizes;
      tooSmall.addAll(found);
    }
  }

  @override
  List<T> get panes => [for (final child in children) ...child.panes];

  @override
  PaneNode<R>? mapped<R extends Object>(R? Function(T pane) convert) {
    final kept = [
      for (final (i, child) in children.indexed)
        if (child.mapped(convert) case final node?) (node, shares[i]),
    ];
    if (kept.isEmpty) return null;
    return PaneNode._joined(axis, [for (final (node, _) in kept) node], [for (final (_, share) in kept) share]);
  }

  @override
  PaneNode<T> withBeside(T target, PaneSide side, T added) =>
      PaneNode._joined(axis, [for (final child in children) child.withBeside(target, side, added)], shares);

  static const _smallestShare = 0.1;

  @override
  bool grow(T pane, double by) {
    final at = children.indexWhere((child) => child.grow(pane, by));
    if (at < 0) return false;
    final before = shares[at];
    final now = max(
      min(_smallestShare, before),
      min(before + by, max(1 - _smallestShare * (shares.length - 1), before)),
    );
    for (var i = 0; i < shares.length; i++) {
      shares[i] = i == at ? now : shares[i] * (1 - now) / (1 - before);
    }
    return true;
  }

  @override
  Map<T, Rect> _placesIn(Rect box) {
    final places = <T, Rect>{};
    var at = 0.0;
    for (final (i, child) in children.indexed) {
      final share = shares[i];
      places.addAll(
        child._placesIn(
          axis == Axis.horizontal
              ? Rect.fromLTWH(box.left + at * box.width, box.top, share * box.width, box.height)
              : Rect.fromLTWH(box.left, box.top + at * box.height, box.width, share * box.height),
        ),
      );
      at += share;
    }
    return places;
  }
}
