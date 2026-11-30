import 'dart:async';

import 'package:medito/constants/constants.dart';
import 'package:medito/constants/strings/analytics_event_constants.dart';
import 'package:medito/exceptions/app_error.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Why the splash screen fell back to "offline mode".
///
/// The fallback fires for much more than a missing connection (a slow or
/// blocked route tripping the watchdog, a server error, a failed sign-in),
/// and none of it was visible in analytics or to support. This is the one
/// description of a failure, shared by the analytics event, Crashlytics and
/// the Debug info screen.
class StartupFailure {
  StartupFailure({
    required this.path,
    required this.step,
    required Object error,
    required this.elapsed,
    DateTime? at,
  }) : errorKind = kindOf(error),
       errorType = error.runtimeType.toString(),
       detail = _detailOf(error),
       at = at ?? DateTime.now().toUtc();

  /// Which fallback fired: [pathServicesInit], [pathAuthCheck] or
  /// [pathAnonymousSignIn].
  final String path;

  /// The startup step in progress when it failed (see the step constants).
  final String step;

  /// Low-cardinality failure class, e.g. 'watchdog_timeout',
  /// 'network_tlsHandshake', 'timeout', 'server', 'unauthorized'.
  final String errorKind;
  final String errorType;
  final String detail;
  final Duration elapsed;
  final DateTime at;

  static const pathServicesInit = 'services_init';
  static const pathAuthCheck = 'auth_check';
  static const pathAnonymousSignIn = 'anonymous_sign_in';

  static const stepAuthInit = 'auth_init';
  static const stepAttribution = 'attribution';
  static const stepDeviceInfo = 'device_info';
  static const stepHeaders = 'headers_push_token';
  static const stepFetchUser = 'fetch_user';
  static const stepRootProviders = 'root_providers';
  static const stepAnonymousSignIn = 'anonymous_sign_in';

  /// The splash watchdog raises a bare [TimeoutException]; an HTTP request
  /// that ran out its own timeout arrives as a [TimeoutError] ('timeout').
  /// Keeping them apart separates "startup as a whole was too slow" from
  /// "one request got no answer".
  static String kindOf(Object error) => error is TimeoutException
      ? 'watchdog_timeout'
      : analyticsErrorKind(error);

  static String _detailOf(Object error) {
    final text = error is NetworkConnectionError
        ? error.detail
        : error.toString();
    return text.length <= 300 ? text : '${text.substring(0, 300)}…';
  }

  /// Parameters for [AnalyticsEventConstants.offlineModeEntered]. [detail] is
  /// left out: it is free text and can carry host names.
  Map<String, Object> get analyticsParams => {
    AnalyticsEventConstants.paramStartupPath: path,
    AnalyticsEventConstants.paramStartupStep: step,
    AnalyticsEventConstants.paramErrorKind: errorKind,
    AnalyticsEventConstants.paramErrorType: errorType,
    AnalyticsEventConstants.paramElapsedMs: elapsed.inMilliseconds,
  };

  /// Multi-line text for the Debug info screen.
  String describe() =>
      '• ${at.toIso8601String()}\n'
      '  path: $path, step: $step\n'
      '  kind: $errorKind ($errorType), after ${elapsed.inMilliseconds} ms\n'
      '  $detail';

  Future<void> save(SharedPreferences prefs) =>
      prefs.setString(SharedPreferenceConstants.lastStartupFailure, describe());

  /// The last recorded failure, or '' if startup has never fallen back.
  static String read(SharedPreferences prefs) =>
      prefs.getString(SharedPreferenceConstants.lastStartupFailure) ?? '';
}
