import 'dart:ui_web' as ui_web;

import 'package:flutter/scheduler.dart';

Future<void> Function()? get beforeFirstWebEntryPlay =>
    ui_web.browser.isSafari ? _paintEntry : null;

Future<void> _paintEntry() async {
  // In WebKit, activating the first audible stream can block the browser
  // before its next animation callback. Let the entry frame commit first.
  // A background tab may stop producing frames altogether.
  await SchedulerBinding.instance.endOfFrame.timeout(
    const Duration(milliseconds: 80),
    onTimeout: () {},
  );
  await Future<void>.delayed(Duration.zero);
}
