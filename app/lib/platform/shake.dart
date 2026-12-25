import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool get shakesSupported => defaultTargetPlatform == TargetPlatform.android;

final Stream<void> shakes = const EventChannel('tildeck/shake').receiveBroadcastStream();
