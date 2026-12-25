import '../ssh/file_browser.dart';

class CopiedFiles {
  const CopiedFiles(this.from, this.entries);

  final FilesSide from;
  final List<RemoteEntry> entries;

  bool get stillOpen => !from.browser.disposed;
}
