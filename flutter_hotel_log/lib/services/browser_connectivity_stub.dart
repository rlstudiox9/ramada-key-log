class BrowserConnectivityMonitor {
  bool get isOnline => true;

  Stream<bool> get changes => const Stream<bool>.empty();

  Future<void> dispose() async {}
}
