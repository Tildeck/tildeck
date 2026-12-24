import 'package:flutter/material.dart';

import 'app.dart';
import 'ui/about_settings.dart';

void main(List<String> arguments) {
  registerBundledLicences();
  runApp(TildeckApp(link: arguments.firstOrNull));
}
