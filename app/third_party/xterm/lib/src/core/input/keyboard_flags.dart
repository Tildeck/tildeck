/// The flags of the kitty keyboard protocol that the programs on one screen
/// asked for. A program puts its own on top and takes them off when it ends.
class KeyboardFlags {
  static const _most = 32;

  final _stack = <int>[];

  int get current => _stack.isEmpty ? 0 : _stack.last;

  void set(int flags) {
    if (_stack.isNotEmpty) _stack.removeLast();
    _stack.add(flags);
  }

  void push(int flags) {
    if (_stack.length == _most) _stack.removeAt(0);
    _stack.add(flags);
  }

  void pop(int count) => _stack.length = count < _stack.length ? _stack.length - count : 0;

  void clear() => _stack.clear();
}
