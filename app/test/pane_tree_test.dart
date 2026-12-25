import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/terminal/pane_tree.dart';

void main() {
  Object? shape(PaneNode<String>? node) => node?.toJson((pane) => pane.codeUnitAt(0) - 'a'.codeUnitAt(0));
  Map<String, Object> split(String axis, List<Object> panes, List<double> shares) => {
    'axis': axis,
    'panes': panes,
    'shares': shares,
  };

  test('a pane is split on the side it is dropped on, and only that pane gives room', () {
    final two = const PaneLeaf('a').withBeside('a', PaneSide.end, 'b');
    expect(shape(two), split('row', [0, 1], [0.5, 0.5]));
    expect(shape(two.withBeside('b', PaneSide.start, 'c')), split('row', [0, 2, 1], [0.5, 0.25, 0.25]));
    expect(
      shape(two.withBeside('b', PaneSide.below, 'c')),
      split(
        'row',
        [
          0,
          split('column', [1, 2], [0.5, 0.5]),
        ],
        [0.5, 0.5],
      ),
    );
    expect(
      shape(two.withBeside('a', PaneSide.above, 'c')),
      split(
        'row',
        [
          split('column', [2, 0], [0.5, 0.5]),
          1,
        ],
        [0.5, 0.5],
      ),
    );
  });

  test('a pane that leaves gives its room to its neighbours, and an empty split goes away', () {
    final tree = const PaneLeaf(
      'a',
    ).withBeside('a', PaneSide.end, 'b').withBeside('b', PaneSide.below, 'c').withBeside('c', PaneSide.end, 'd');
    expect(tree.panes, ['a', 'b', 'c', 'd']);
    expect(
      shape(tree.without('b')),
      split('row', [0, 2, 3], [0.5, 0.25, 0.25]),
      reason: 'a row inside a row becomes one row of the same sizes',
    );
    expect(shape(tree.without('b')!.without('c')!.without('d')), 0);
    expect(const PaneLeaf('a').without('a'), isNull);
  });

  test('an added pane shares the largest one, and a pane grows and shrinks between limits', () {
    final three = const PaneLeaf('a').withAdded('b').withAdded('c');
    expect(three.panes, ['a', 'c', 'b']);
    expect(three.withAdded('d').panes.toSet(), {'a', 'b', 'c', 'd'});

    final two = const PaneLeaf('a').withBeside('a', PaneSide.end, 'b') as PaneSplit<String>;
    expect(two.grow('b', 0.1), isTrue);
    expect(two.shares.last, closeTo(0.6, 1e-9));
    for (var i = 0; i < 20; i++) {
      two.grow('b', 0.1);
    }
    expect(two.shares.first, closeTo(0.1, 1e-9));
    expect(two.grow('x', 0.1), isFalse);
  });

  test('the neighbour of a pane is the one that shares most of that side, and never one further away', () {
    final panes = const PaneLeaf('a')
        .withBeside('a', PaneSide.end, 'b')
        .withBeside('b', PaneSide.below, 'c')
        .withBeside('c', PaneSide.below, 'd')
        .withBeside('d', PaneSide.end, 'e');
    for (final (from, side, to) in [
      ('a', PaneSide.end, 'b'),
      ('a', PaneSide.start, null),
      ('b', PaneSide.start, 'a'),
      ('b', PaneSide.below, 'c'),
      ('c', PaneSide.above, 'b'),
      ('d', PaneSide.start, 'a'),
      ('e', PaneSide.start, 'd'),
      ('e', PaneSide.above, 'c'),
      ('e', PaneSide.below, null),
    ]) {
      expect(panes.neighbour(from, side), to, reason: '$from ${side.name}');
    }
  });

  test('a new group is a near square', () {
    expect(shape(PaneNode.grid(['a'])), 0);
    expect(shape(PaneNode.grid(['a', 'b'])), split('row', [0, 1], [0.5, 0.5]));
    expect(
      shape(PaneNode.grid(['a', 'b', 'c'])),
      split(
        'column',
        [
          split('row', [0, 1], [0.5, 0.5]),
          2,
        ],
        [0.5, 0.5],
      ),
    );
  });

  test('no pane is narrower than the usual least, or than an even part when there is no room for that', () {
    var row = const PaneLeaf('a').withBeside('a', PaneSide.end, 'b');
    List<double> sizes(PaneNode<String> node, double room) => (node as PaneSplit<String>).sizes(room, usual: 240);
    expect(sizes(row, 1000), [500, 500]);
    row = row.withBeside('b', PaneSide.end, 'c').withBeside('c', PaneSide.end, 'd');
    expect(sizes(row, 2400), [1200, 600, 300, 300]);
    expect(sizes(row, 1200), [480, 240, 240, 240]);
    expect(sizes(row, 800), [200, 200, 200, 200]);

    final nested = const PaneLeaf('a')
        .withBeside('a', PaneSide.end, 'b')
        .withBeside('b', PaneSide.end, 'c')
        .withBeside('c', PaneSide.below, 'd')
        .withBeside('d', PaneSide.end, 'e')
        .withBeside('e', PaneSide.end, 'f');
    expect(sizes(nested, 1560), [560, 280, 720]);
  });

  test('the narrowest pane is stored too', () {
    PaneNode<int> tree = const PaneLeaf(0);
    for (var i = 1; i < PaneNode.most; i++) {
      tree = tree.withBeside(i - 1, PaneSide.end, i);
    }
    expect(PaneNode.fromJson(tree.toJson((pane) => pane))?.panes, tree.panes);
  });

  test('a stored layout is read back, and a broken one is refused', () {
    final stored = split(
      'column',
      [
        0,
        split('row', [1, 2], [0.3, 0.7]),
      ],
      [0.25, 0.75],
    );
    expect(PaneNode.fromJson(stored)!.toJson((pane) => pane), stored);
    for (final broken in [
      null,
      'row',
      {'axis': 'row'},
      split('row', [0], [0.5, 0.5]),
      split('row', [0, 1], [0.5, 0]),
      {
        'axis': 'row',
        'panes': [0, 'x'],
        'shares': [1, 1],
      },
    ]) {
      expect(PaneNode.fromJson(broken), isNull, reason: '$broken');
    }
  });
}
