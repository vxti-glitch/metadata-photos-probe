// Dart · drive_main.dart · Simulator-only launch target.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'driven.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const lab = MethodChannel('editor.qa.disposable.v1');
  String failure = 'Setup';
  try {
    for (int attempt = 0; attempt < 40; ++attempt) {
      try {
        final config = await lab
            .invokeListMethod<String>('setup')
            .timeout(const Duration(seconds: 75));
        if (config == null || config.length != 2) break;
        failure = 'Driver';
        await driveDisposableApp(config.first, config.last);
        return;
      } on MissingPluginException {
        if (failure != 'Setup') rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 175));
      }
    }
  } on TimeoutException {
    failure = '$failure timed out';
  } on PlatformException {
    failure = '$failure channel error';
  } catch (_) {
    failure = '$failure exception';
  }
  runApp(Center(child: Text(failure, textDirection: TextDirection.ltr)));
}
