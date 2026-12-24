import 'package:tildeck/discovery/network_search.dart';

class FakeSearch extends NetworkSearch {
  FakeSearch(super.network);

  var _servers = const <FoundServer>[];
  var _names = const <String, String>{};

  @override
  List<FoundServer> get servers => _servers;

  @override
  String nameOf(FoundServer server) => _names[server.address] ?? '';

  @override
  Future<void> run() async {
    running = true;
    notifyListeners();
  }

  void find(List<FoundServer> servers, {Map<String, String> names = const {}, required int done}) {
    _servers = servers;
    _names = names;
    this.done = done;
    if (done == total) {
      stop();
    } else {
      notifyListeners();
    }
  }
}
