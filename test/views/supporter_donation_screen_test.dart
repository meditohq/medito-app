import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medito/l10n/app_localizations.dart';
import 'package:medito/models/device_info/device_and_app_info_model.dart';
import 'package:medito/models/stripe/payment_config_model.dart';
import 'package:medito/models/stripe/payment_intent_model.dart';
import 'package:medito/models/stripe/payment_method_model.dart';
import 'package:medito/models/stripe/paywall_config_model.dart';
import 'package:medito/providers/device_and_app_info/device_and_app_info_provider.dart';
import 'package:medito/providers/shared_preference/shared_preference_provider.dart';
import 'package:medito/providers/stripe/payment_service_provider.dart';
import 'package:medito/providers/stripe/payment_ui_controller.dart';
import 'package:medito/repositories/auth/auth_repository.dart';
import 'package:medito/views/donation/supporter_donation_screen.dart';
import 'package:medito/views/donation/native_donation_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:medito/models/stripe/payment_error_model.dart';
import 'package:medito/views/donation/webview_donation_screen.dart';
import 'package:medito/constants/strings/shared_preference_constants.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';
import '../helpers/fake_webview_platform.dart';
import 'dart:convert';

const _campaignMetadata = {
  'utm_campaign': 'support_medito_june_copy_v1',
  'announcement_donation_native': 'B',
  'announcement_tap_id': '268fd802-4a43-4fd8-86cb-992718915752',
};

class _Auth implements AuthRepository {
  @override
  User get currentUser => User(id: 'test-user', email: 'donor@example.invalid');
  @override
  String getUserEmail() => 'donor@example.invalid';
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

PaywallConfigModel config({bool yearly = true}) => PaywallConfigModel(
  email: 'donor@example.invalid',
  currencyCode: 'eur',
  pricing: const PaymentPricing(
    monthly: [900],
    yearly: [9900],
    oneTime: [200],
    currency: 'eur',
    country: 'NL',
    suggested: SuggestedPricing(monthly: 900, yearly: 9900, oneTime: 200),
  ),
  experiment: PaywallExperiment(
    id: 'existing_ladder_test',
    variant: 'B',
    config: {
      // These raw USD numbers must never be used as localized amounts.
      'monthly': [100],
      if (yearly) 'yearly': [1200],
      'sources': {
        'announcement': {
          'monthly': [700],
          if (yearly) 'yearly': [7700],
        },
        'onboarding': {
          'monthly': [300],
        },
      },
    },
  ),
);

class _Service extends MockPaymentServiceImpl {
  Map<String, String?>? request;
  @override
  Future<PaywallConfigModel> getPaywallConfig({
    String? currency,
    String? country,
    String? userId,
    String? email,
    String? source,
  }) async {
    request = {
      'currency': currency,
      'country': country,
      'user_id': userId,
      'email': email,
      'source': source,
    };
    return config();
  }
}

class _CapturePaymentUI extends PaymentUIController {
  final requests = <Map<String, Object?>>[];
  PaymentResult result = const PaymentResult.cancelled();
  @override
  void build() {}

  @override
  Future<PaymentResult> initiateMonthlySubscription({
    required BuildContext context,
    required int amount,
    required String currency,
    required PaymentMethodType paymentMethod,
    String? paywallId,
    String? userId,
    String? userEmail,
    String? paywallSource,
    String? variantId,
    String? experimentId,
    VoidCallback? onSuccess,
    bool showSuccessFeedback = true,
    Map<String, String> campaignMetadata = const {},
  }) async {
    requests.add({
      'frequency': 'monthly',
      'amount': amount,
      'currency': currency,
      'source': paywallSource,
      'experiment_id': experimentId,
      'variant': variantId,
      'campaign': campaignMetadata,
    });
    return result;
  }

  @override
  Future<PaymentResult> initiateYearlySubscription({
    required BuildContext context,
    required int amount,
    required String currency,
    required PaymentMethodType paymentMethod,
    String? paywallId,
    String? userId,
    String? userEmail,
    String? paywallSource,
    String? variantId,
    String? experimentId,
    VoidCallback? onSuccess,
    bool showSuccessFeedback = true,
    Map<String, String> campaignMetadata = const {},
  }) async {
    requests.add({
      'frequency': 'yearly',
      'amount': amount,
      'currency': currency,
      'source': paywallSource,
      'experiment_id': experimentId,
      'variant': variantId,
      'campaign': campaignMetadata,
    });
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeCheckoutWebViewPlatform web;
  setUp(() {
    web = FakeCheckoutWebViewPlatform();
    WebViewPlatform.instance = web;
  });
  test(
    'fetches announcement config with the same identity and currency',
    () async {
      final service = _Service();
      final container = ProviderContainer(
        overrides: [
          paymentServiceProvider.overrideWithValue(service),
          authRepositorySyncProvider.overrideWithValue(_Auth()),
          deviceAndAppInfoProvider.overrideWith(
            (ref) async => const DeviceAndAppInfoModel(
              model: '',
              os: '',
              platform: '',
              buildNumber: '',
              appVersion: '',
              languageCode: 'en',
              currencyName: 'EUR',
              currency: 'eur',
              country: 'NL',
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final result = await container.read(
        supporterPaywallConfigProvider.future,
      );
      expect(result.experiment!.id, 'existing_ladder_test');
      expect(service.request, {
        'currency': 'eur',
        'country': 'NL',
        'user_id': 'test-user',
        'email': 'donor@example.invalid',
        'source': 'announcement',
      });
    },
  );

  Future<void> pump(
    WidgetTester tester, {
    required PaywallConfigModel value,
    required _CapturePaymentUI payments,
    bool setupFailure = false,
    bool Function()? setupFailureWhen,
    bool configFailure = false,
    bool noMethods = false,
    bool methodsUnavailable = false,
    String? webSource,
    Duration paymentConfigDelay = Duration.zero,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          supporterPaywallConfigProvider.overrideWith((ref) async {
            if (configFailure) throw StateError('Config unavailable');
            return value;
          }),
          paymentConfigProvider.overrideWith((ref) async {
            if (paymentConfigDelay != Duration.zero) {
              await Future<void>.delayed(paymentConfigDelay);
            }
            if (setupFailure || (setupFailureWhen?.call() ?? false)) {
              throw UnsupportedError('Native SDK unavailable');
            }
            return MockPaymentServiceImpl().getPaymentConfig();
          }),
          deviceAndAppInfoProvider.overrideWith(
            (ref) async => const DeviceAndAppInfoModel(
              model: '',
              os: '',
              platform: '',
              buildNumber: '',
              appVersion: '',
              languageCode: 'en',
              currencyName: 'EUR',
              currency: 'eur',
              country: 'NL',
            ),
          ),
          authRepositorySyncProvider.overrideWithValue(_Auth()),
          sharedPreferencesProvider.overrideWithValue(prefs),
          paymentUIControllerProvider.overrideWith(() => payments),
          availablePaymentMethodsProvider.overrideWith(
            (ref) async => noMethods
                ? []
                : [
                    PaymentMethod(
                      id: 'card',
                      type: PaymentMethodType.card,
                      displayName: 'Card',
                      isAvailable: !methodsUnavailable,
                    ),
                  ],
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: webSource == null
              ? const SupporterDonationScreen(
                  campaignMetadata: _campaignMetadata,
                )
              : WebViewDonationScreen(source: webSource),
        ),
      ),
    );
    if (paymentConfigDelay == Duration.zero) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  testWidgets('campaign hides one-time when general pricing includes it', (
    tester,
  ) async {
    await pump(
      tester,
      value: config().copyWith(experiment: null),
      payments: _CapturePaymentUI(),
    );
    expect(find.text('Monthly'), findsOneWidget);
    expect(find.text('Yearly'), findsOneWidget);
    expect(find.text('One-time'), findsNothing);
  });

  testWidgets(
    'slow native setup keeps the sheet across every donation entry point',
    (tester) async {
      for (final source in [
        'onboarding',
        'end_screen',
        'settings',
        'announcement',
        null,
      ]) {
        await pump(
          tester,
          value: config(),
          payments: _CapturePaymentUI(),
          webSource: source,
          paymentConfigDelay: const Duration(seconds: 12),
        );
        await tester.pump(const Duration(seconds: 9));
        if (source == null) {
          expect(find.byType(WebViewDonationScreen), findsNothing);
        } else {
          expect(web.controller.loaded, isNull);
        }
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        if (source == null) {
          expect(find.byType(NativeDonationPage), findsOneWidget);
        } else {
          expect(
            web.controller.loaded!.queryParameters['isInAppPaymentAvailable'],
            'true',
          );
        }
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets(
    'all webview sources offer browser checkout only for native availability failures',
    (tester) async {
      for (final source in [
        'onboarding',
        'end_screen',
        'settings',
        'announcement',
      ]) {
        for (final type in [
          null,
          PaymentErrorType.cardDeclined,
          PaymentErrorType.networkError,
          PaymentErrorType.genericError,
          PaymentErrorType.paymentMethodNotSupported,
          PaymentErrorType.applePayNotAvailable,
          PaymentErrorType.googlePayNotAvailable,
        ]) {
          final payments = _CapturePaymentUI();
          if (type != null) {
            payments.result = PaymentResult.failure(
              errorMessage: 'Test error',
              error: PaymentError(
                type: type,
                message: 'Test',
                userFriendlyMessage: 'Test',
              ),
            );
          }
          await pump(
            tester,
            value: config(),
            payments: payments,
            webSource: source,
          );
          final loaded = web.controller.loaded;
          web.controller.channel!.onMessageReceived(
            const JavaScriptMessage(
              message:
                  '{"type":"paywall_payment_request","amount":700,"frequency":"monthly"}',
            ),
          );
          await tester.pumpAndSettle();
          expect(payments.requests.length, 1);
          final fallback = [
            PaymentErrorType.paymentMethodNotSupported,
            PaymentErrorType.applePayNotAvailable,
            PaymentErrorType.googlePayNotAvailable,
          ].contains(type);
          expect(
            web.controller.loaded!.queryParameters['isInAppPaymentAvailable'],
            fallback ? 'false' : 'true',
          );
          expect(web.controller.loaded!.queryParameters['source'], source);
          if (!fallback) {
            expect(web.controller.loaded, loaded);
            expect(
              web.controller.scripts.join(),
              contains(
                type == null ? '"status":"cancelled"' : '"status":"error"',
              ),
            );
          }
          await tester.pumpWidget(const SizedBox());
        }
      }
    },
  );

  testWidgets(
    'every source falls back when SDK setup fails or no usable methods exist',
    (tester) async {
      for (final source in [
        'onboarding',
        'end_screen',
        'settings',
        'announcement',
      ]) {
        for (final reason in ['setup', 'empty', 'unavailable']) {
          final payments = _CapturePaymentUI();
          await pump(
            tester,
            value: config(),
            payments: payments,
            webSource: source,
            setupFailure: reason == 'setup',
            noMethods: reason == 'empty',
            methodsUnavailable: reason == 'unavailable',
          );
          expect(
            web.controller.loaded!.queryParameters['isInAppPaymentAvailable'],
            'false',
          );
          expect(web.controller.loaded!.queryParameters['source'], source);
          web.controller.channel!.onMessageReceived(
            const JavaScriptMessage(
              message:
                  '{"type":"paywall_payment_request","amount":700,"frequency":"monthly"}',
            ),
          );
          await tester.pumpAndSettle();
          expect(payments.requests, isEmpty);
          await tester.pumpWidget(const SizedBox());
        }
      }
    },
  );

  testWidgets('setup lost after loading falls back before any payment attempt', (
    tester,
  ) async {
    var unavailable = false;
    final payments = _CapturePaymentUI();
    await pump(
      tester,
      value: config(),
      payments: payments,
      webSource: 'settings',
      setupFailureWhen: () => unavailable,
    );
    expect(
      web.controller.loaded!.queryParameters['isInAppPaymentAvailable'],
      'true',
    );
    unavailable = true;
    ProviderScope.containerOf(
      tester.element(find.byType(WebViewDonationScreen)),
    ).invalidate(paymentConfigProvider);
    web.controller.channel!.onMessageReceived(
      const JavaScriptMessage(
        message:
            '{"type":"paywall_payment_request","amount":700,"frequency":"monthly"}',
      ),
    );
    await tester.pumpAndSettle();
    expect(
      web.controller.loaded!.queryParameters['isInAppPaymentAvailable'],
      'false',
    );
    expect(payments.requests, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'monthly/yearly use source-localized ladders and retain server experiment and campaign',
    (tester) async {
      final payments = _CapturePaymentUI();
      await pump(tester, value: config(), payments: payments);
      expect(find.text('One-time'), findsNothing);
      expect(find.text('Monthly'), findsOneWidget);
      expect(find.text('Yearly'), findsOneWidget);
      Future<void> pay() async {
        final button = find.byKey(donationPayButtonKey);
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      await pay();
      await tester.ensureVisible(find.text('Yearly'));
      await tester.tap(find.text('Yearly'));
      await tester.pumpAndSettle();
      await pay();
      expect(payments.requests.map((r) => r['amount']), [700, 7700]);
      expect(payments.requests.map((r) => r['frequency']), [
        'monthly',
        'yearly',
      ]);
      for (final request in payments.requests) {
        expect(request['currency'], 'eur');
        expect(request['source'], 'announcement');
        expect(request['experiment_id'], 'existing_ladder_test');
        expect(request['variant'], 'B');
        expect(request['campaign'], _campaignMetadata);
      }
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('does not add yearly when the server test excludes it', (
    tester,
  ) async {
    await pump(
      tester,
      value: config(yearly: false),
      payments: _CapturePaymentUI(),
    );
    expect(find.text('Yearly'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'web page keeps native sheet unless SDK setup or payment methods are unavailable',
    (tester) async {
      for (final reason in [
        'config',
        'setup',
        'disabled',
        'methods',
        'empty',
      ]) {
        final payments = _CapturePaymentUI();
        var value = config();
        if (reason == 'disabled') {
          value = value.copyWith(
            experiment: value.experiment!.copyWith(
              config: {'nativePaywall': false},
            ),
          );
        }
        if (reason == 'empty') {
          value = value.copyWith(
            pricing: value.pricing.copyWith(
              monthly: [],
              yearly: [],
              oneTime: [],
            ),
            experiment: null,
          );
        }
        await pump(
          tester,
          value: value,
          payments: payments,
          configFailure: reason == 'config',
          setupFailure: reason == 'setup',
          noMethods: reason == 'methods',
        );
        final screen = tester.widget<WebViewDonationScreen>(
          find.byType(WebViewDonationScreen),
        );
        expect(screen.useNativePaymentSheet, isTrue);
        expect(screen.showImmediateCloseButton, isTrue);
        expect(screen.campaignMetadata, _campaignMetadata);
        expect(
          web.controller.loaded!.queryParameters['isInAppPaymentAvailable'],
          ['setup', 'methods'].contains(reason) ? 'false' : 'true',
        );
        expect(
          web.controller.loaded!.queryParameters['source'],
          'announcement',
        );
        for (final entry in _campaignMetadata.entries) {
          expect(
            web.controller.loaded!.queryParameters,
            containsPair(entry.key, entry.value),
          );
        }
        expect(payments.requests, isEmpty);
        // The web page can still use the native sheet when it is available.
        web.controller.channel!.onMessageReceived(
          const JavaScriptMessage(
            message: '{"type":"paywall_payment_request","amount":700,"frequency":"monthly"}',
          ),
        );
        await tester.pumpAndSettle();
        expect(
          payments.requests.length,
          ['setup', 'methods'].contains(reason) ? 0 : 1,
        );
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets(
    'native SDK availability failure falls back; cancellation and declines stay native',
    (tester) async {
      for (final type in [
        null,
        PaymentErrorType.cardDeclined,
        PaymentErrorType.paymentMethodNotSupported,
      ]) {
        final payments = _CapturePaymentUI();
        if (type != null) {
          payments.result = PaymentResult.failure(
            errorMessage: 'Test error',
            error: PaymentError(
              type: type,
              message: 'Test',
              userFriendlyMessage: 'Test',
            ),
          );
        }
        await pump(tester, value: config(), payments: payments);
        final button = find.byKey(donationPayButtonKey);
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(
          find.byType(WebViewDonationScreen),
          type == PaymentErrorType.paymentMethodNotSupported
              ? findsOneWidget
              : findsNothing,
        );
        if (type == PaymentErrorType.paymentMethodNotSupported) {
          expect(
            tester
                .widget<WebViewDonationScreen>(
                  find.byType(WebViewDonationScreen),
                )
                .useNativePaymentSheet,
            isFalse,
          );
          expect(
            web.controller.loaded!.queryParameters['isInAppPaymentAvailable'],
            'false',
          );
        }
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets(
    'web page switches to browser only after a native availability failure',
    (tester) async {
      for (final type in [
        null,
        PaymentErrorType.cardDeclined,
        PaymentErrorType.paymentMethodNotSupported,
      ]) {
        final payments = _CapturePaymentUI();
        if (type != null) {
          payments.result = PaymentResult.failure(
            errorMessage: 'Test error',
            error: PaymentError(
              type: type,
              message: 'Test',
              userFriendlyMessage: 'Test',
            ),
          );
        }
        await pump(
          tester,
          value: config(),
          payments: payments,
          configFailure: true,
        );
        expect(
          web.controller.loaded!.queryParameters['isInAppPaymentAvailable'],
          'true',
        );
        web.controller.channel!.onMessageReceived(
          const JavaScriptMessage(
            message: '{"type":"paywall_payment_request","amount":700,"frequency":"monthly"}',
          ),
        );
        await tester.pumpAndSettle();
        expect(payments.requests.length, 1);
        expect(
          web.controller.loaded!.queryParameters['isInAppPaymentAvailable'],
          type == PaymentErrorType.paymentMethodNotSupported ? 'false' : 'true',
        );
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets(
    'only a succeeded browser payment on the checkout origin suppresses further asks',
    (tester) async {
      await pump(
        tester,
        value: config(),
        payments: _CapturePaymentUI(),
        setupFailure: true,
      );
      final prefs = await SharedPreferences.getInstance();
      void send(
        String status, {
        String intentId = 'pi_test',
        String frequency = 'yearly',
      }) => web.controller.channel!.onMessageReceived(
        JavaScriptMessage(
          message: jsonEncode({
            'type': 'web_payment_succeeded',
            'status': status,
            'payment_intent_id': intentId,
            'frequency': frequency,
            'amount': 1250,
            'currency': 'eur',
          }),
        ),
      );
      send('processing');
      await tester.pumpAndSettle();
      expect(
        prefs.containsKey(SharedPreferenceConstants.lastSuccessfulDonationAtMs),
        isFalse,
      );
      final loaded = web.controller.loaded;
      web.controller.loaded = Uri.parse('https://untrusted.example/paywall');
      send('succeeded');
      await tester.pumpAndSettle();
      expect(
        prefs.containsKey(SharedPreferenceConstants.lastSuccessfulDonationAtMs),
        isFalse,
      );
      web.controller.loaded = loaded;
      send('succeeded');
      await tester.pumpAndSettle();
      expect(
        prefs.containsKey(SharedPreferenceConstants.lastSuccessfulDonationAtMs),
        isTrue,
      );
      expect(
        prefs.getString(
          SharedPreferenceConstants.lastSuccessfulDonationFrequency,
        ),
        'yearly',
      );
      send('succeeded', frequency: 'monthly');
      await tester.pumpAndSettle();
      expect(
        prefs.getString(
          SharedPreferenceConstants.lastSuccessfulDonationFrequency,
        ),
        'yearly',
      );
      send('succeeded', intentId: 'pi_test2', frequency: 'monthly');
      await tester.pumpAndSettle();
      expect(
        prefs.getString(
          SharedPreferenceConstants.lastSuccessfulDonationFrequency,
        ),
        'monthly',
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  // Regression (2610.30.0): Android reports accessibleNavigation whenever any
  // service reads the accessibility tree, which drew an immediate X on the
  // onboarding paywall for ordinary users. The page's own X must stay the
  // only visible close; screen readers still get a semantics-only Close.
  testWidgets(
    'webview paywall draws no app close button even with accessibleNavigation',
    (tester) async {
      final semantics = tester.ensureSemantics();
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );

      await pump(
        tester,
        value: config(),
        payments: _CapturePaymentUI(),
        webSource: 'onboarding',
      );

      expect(find.byIcon(Icons.close), findsNothing);
      expect(find.byType(IconButton), findsNothing);
      expect(find.byType(CloseButton), findsNothing);
      expect(find.bySemanticsLabel('Close'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      semantics.dispose();
    },
  );
}
