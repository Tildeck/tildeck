enum SortBy { name, size, modified, kind }

class FolderView {
  const FolderView({this.showHidden = false, this.sortBy = SortBy.name, this.reversed = false});

  final bool showHidden;
  final SortBy sortBy;
  final bool reversed;

  FolderView copyWith({bool? showHidden, SortBy? sortBy, bool? reversed}) => FolderView(
    showHidden: showHidden ?? this.showHidden,
    sortBy: sortBy ?? this.sortBy,
    reversed: reversed ?? this.reversed,
  );

  @override
  bool operator ==(Object other) =>
      other is FolderView && other.showHidden == showHidden && other.sortBy == sortBy && other.reversed == reversed;

  @override
  int get hashCode => Object.hash(showHidden, sortBy, reversed);
}
