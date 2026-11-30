import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:medito/constants/constants.dart';
import 'package:medito/exceptions/app_error.dart';
import 'package:medito/utils/startup_failure_log.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  StartupFailure failure(Object error, {String step = 'fetch_user'}) =>
      StartupFailure(
        path: StartupFailure.pathServicesInit,
        step: step,
        error: error,
        elapsed: const Duration(milliseconds: 20000),
        at: DateTime.utc(2026, 11, 29, 17, 54),
      );

  test('watchdog timeout is kept apart from an HTTP request timeout', () {
    expect(
      failure(TimeoutException('Future not completed')).errorKind,
      'watchdog_timeout',
    );
    expect(failure(const TimeoutError()).errorKind, 'timeout');
  });

  test('TLS handshake failure is classified as a network failure', () {
    final error = NetworkConnectionError.fromTlsException(
      const HandshakeException('Connection terminated during handshake'),
    );
    expect(error.kind, NetworkFailureKind.tlsHandshake);
    expect(error.detail, contains('HandshakeException'));
    expect(failure(error).errorKind, 'network_tlsHandshake');
  });

  test('analytics params carry step and kind but not the free-text detail', () {
    final f = failure(
      NetworkConnectionError.fromSocketException(
        const SocketException("Failed host lookup: 'api.medito.app'"),
      ),
      step: StartupFailure.stepHeaders,
    );
    expect(f.analyticsParams, {
      'startup_path': 'services_init',
      'startup_step': 'headers_push_token',
      'error_kind': 'network_hostLookup',
      'error_type': 'NetworkConnectionError',
      'elapsed_ms': 20000,
    });
    expect(f.analyticsParams.values, isNot(contains(contains('medito.app'))));
  });

  test('long error text is truncated', () {
    expect(failure(Exception('x' * 1000)).detail.length, 301);
  });

  test('save then read round-trips into Debug info text', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    expect(StartupFailure.read(prefs), '');

    await failure(const ServerError()).save(prefs);

    final text = StartupFailure.read(prefs);
    expect(prefs.getString(SharedPreferenceConstants.lastStartupFailure), text);
    expect(text, contains('2026-11-29T17:54:00.000Z'));
    expect(text, contains('path: services_init, step: fetch_user'));
    expect(text, contains('kind: server (ServerError), after 20000 ms'));
  });
}
