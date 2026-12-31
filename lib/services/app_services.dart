import 'discovery.dart';
import 'native_bridge.dart';
import 'notices.dart';
import 'session.dart';
import 'store.dart';
import 'update_service.dart';

class AppServices {
  final AppStore store;
  final NativeBridge native;
  final DiscoveryService discovery;
  final SessionManager session;
  final UpdateService update;
  final NoticeService notices;

  AppServices._(this.store, this.native, this.discovery, this.session,
      this.update, this.notices);

  factory AppServices.create() {
    final store = AppStore();
    final native = NativeBridge();
    final discovery = DiscoveryService(store);
    final session = SessionManager(store, native);
    final update = UpdateService(store, native);
    final notices = NoticeService(store);
    return AppServices._(store, native, discovery, session, update, notices);
  }
}
