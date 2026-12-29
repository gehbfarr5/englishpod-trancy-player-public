import 'dart:ui_web' as ui_web;

import 'package:flutter/scheduler.dart';

Future<void> Function()? get beforeFirstWebEntryPlay =>
    ui_web.browser.isSafari ? _paintEntry : null;

Future<void> _paintEntry() async {
  // WebKit can block painting when it activates the first audible stream.
  // The opening frame mounts the player. Let the first moving frame follow
  // it before requesting audio, outside the rendering callback.
  final scheduler = SchedulerBinding.instance;
  Future<void> submitEntry() async {
    await scheduler.endOfFrame;
    await Future<void>.delayed(Duration.zero);
    await scheduler.endOfFrame;
  }

  // Background tabs may stop producing frames. Bound both waits together.
  await submitEntry().timeout(const Duration(milliseconds: 80), onTimeout: () {});
  await Future<void>.delayed(Duration.zero);
}
