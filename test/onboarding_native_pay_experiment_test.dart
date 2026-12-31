import 'package:flutter_test/flutter_test.dart';
import 'package:medito/constants/strings/shared_preference_constants.dart';
import 'package:medito/providers/onboarding/onboarding_native_pay_experiment.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef Exp = OnboardingNativePayExperiment;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('new installs get the native page and are stored as native', () async {
    final prefs = await SharedPreferences.getInstance();
    expect(Exp.assignedVariant(prefs), isNull);
    expect(Exp.paymentMetadata(prefs), isEmpty);

    expect(Exp.resolveVariant(prefs), Exp.variantNative);
    expect(Exp.assignedVariant(prefs), Exp.variantNative);
    expect(Exp.paymentMetadata(prefs), {'onboarding_native_pay': 'B'});
  });

  test('former webview installs get native but keep their arm tag', () async {
    SharedPreferences.setMockInitialValues({
      SharedPreferenceConstants.onboardingNativePayVariant: Exp.variantWebview,
    });
    final prefs = await SharedPreferences.getInstance();

    expect(Exp.resolveVariant(prefs), Exp.variantNative);
    expect(Exp.assignedVariant(prefs), Exp.variantWebview);
    expect(Exp.paymentMetadata(prefs), {'onboarding_native_pay': 'A'});
  });

  test('ignores and replaces junk stored values', () async {
    SharedPreferences.setMockInitialValues({
      SharedPreferenceConstants.onboardingNativePayVariant: 'native',
    });
    final prefs = await SharedPreferences.getInstance();
    expect(Exp.assignedVariant(prefs), isNull);
    expect(Exp.paymentMetadata(prefs), isEmpty);

    expect(Exp.resolveVariant(prefs), Exp.variantNative);
    expect(Exp.assignedVariant(prefs), Exp.variantNative);
  });
}
