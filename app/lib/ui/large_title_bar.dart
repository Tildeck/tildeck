import 'package:flutter/material.dart';

import '../theme.dart';

const _titleHeight = 48.0;
const _lowScreen = 480.0;

AppBar largeTitleBar(BuildContext context, String title, {Widget? leading, List<Widget>? actions}) {
  final low = MediaQuery.sizeOf(context).height < _lowScreen;
  return AppBar(
    toolbarHeight: !low && leading == null && actions == null ? 12 : null,
    automaticallyImplyLeading: false,
    leading: leading,
    title: low ? Text(title) : null,
    actions: actions,
    bottom: low
        ? null
        : PreferredSize(
            preferredSize: const Size.fromHeight(_titleHeight),
            child: Container(
              height: _titleHeight,
              alignment: AlignmentDirectional.centerStart,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: context.colors.ink, fontSize: 32, height: 1.2, fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ),
  );
}
