// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use

import 'dart:async';
import 'dart:html' as html;

class BrowserConnectivityMonitor {
  BrowserConnectivityMonitor() {
    _onlineSubscription =
        html.window.onOnline.listen((_) => _changes.add(true));
    _offlineSubscription =
        html.window.onOffline.listen((_) => _changes.add(false));
  }

  final StreamController<bool> _changes = StreamController<bool>.broadcast();
  late final StreamSubscription<html.Event> _onlineSubscription;
  late final StreamSubscription<html.Event> _offlineSubscription;

  bool get isOnline => html.window.navigator.onLine ?? true;

  Stream<bool> get changes => _changes.stream;

  Future<void> dispose() async {
    await _onlineSubscription.cancel();
    await _offlineSubscription.cancel();
    await _changes.close();
  }
}
