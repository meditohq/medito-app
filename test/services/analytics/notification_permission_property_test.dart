import 'package:flutter_test/flutter_test.dart';
import 'package:medito/services/analytics/firebase_analytics_service.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  group('notif_permission user property value', () {
    test('granted', () {
      expect(
        FirebaseAnalyticsService.notificationPermissionValue(
          PermissionStatus.granted,
        ),
        'granted',
      );
    });

    test('iOS provisional is reported on its own', () {
      expect(
        FirebaseAnalyticsService.notificationPermissionValue(
          PermissionStatus.provisional,
        ),
        'provisional',
      );
    });

    test('every other status is denied', () {
      for (final status in [
        PermissionStatus.denied,
        PermissionStatus.permanentlyDenied,
        PermissionStatus.restricted,
        PermissionStatus.limited,
      ]) {
        expect(
          FirebaseAnalyticsService.notificationPermissionValue(status),
          'denied',
          reason: status.name,
        );
      }
    });
  });
}
