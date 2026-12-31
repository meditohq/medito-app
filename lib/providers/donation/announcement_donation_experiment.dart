import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'package:medito/constants/strings/shared_preference_constants.dart';

/// Client-side A/B test: when the Home-screen announcement's CTA is a
/// donation, does opening the native fullscreen donate page (which falls
/// back to webview on config failure) beat the shipped webview donate page?
///
/// Context: the server-driven Home announcement is the only donation surface
/// that reaches every opener (unlike the dormant SupporterAppealCard, which
/// is gated to 30-day-active users with a server assignment). Over the last
/// five months `paywall_source=announcement` recorded 712 charges from 703
/// unique donors — a small but steady surface worth optimising.
///
/// The end-screen `end_screen_inline_pay` test (CONCLUDED 2026-10-14) showed
/// a 3.1× lift from going native — but that was *inline amount chips* on the
/// end-screen card, not a fullscreen page. The closer analogue here is the
/// onboarding `native_paywall` test, which was closer to neutral. Expect a
/// modest effect; the point is measuring, not forecasting.
///
/// - [variantWebview] ("A"): the shipped behaviour — tap → `WebViewDonationScreen`.
/// - [variantNative] ("B"): tap → `SupporterDonationScreen` → `NativeDonationPage`
///   (fullscreen, with a webview fallback if the native payment config fails
///   to resolve, so the funnel stays intact either way).
///
/// Sticky per-install so the same person gets the same experience across
/// every announcement the admin publishes while the test runs.
///
/// CONCLUDED 2026-12-31 (product decision, early read): kept the webview. It
/// had 55 collected donors from 552 tappers vs 49 from 594 for native, and
/// slightly more cash per tapper. The difference is not significant (p = 0.43);
/// native simply showed no gain here. Every announcement now opens the
/// webview. Installs already stored as [variantNative] keep that value so their
/// gifts stay attributed to the arm they were randomised into; new installs are
/// stored as [variantWebview].
class AnnouncementDonationExperiment {
  AnnouncementDonationExperiment._();

  static const String experimentName = 'announcement_donation_native';

  static const String variantWebview = 'A';
  static const String variantNative = 'B';

  /// The page to open. Since the test concluded this is always
  /// [variantWebview]; a missing or invalid stored value is set to it, a stored
  /// [variantNative] is left alone for payment attribution.
  static String resolveVariant(SharedPreferences prefs) {
    if (peek(prefs) == null) {
      prefs.setString(
        SharedPreferenceConstants.announcementDonationVariant,
        variantWebview,
      );
    }
    return variantWebview;
  }

  /// Read-only accessor — does not assign. Returns null if no arm is stored
  /// yet, so impression-time params don't force an assignment on users who
  /// never see a donation CTA.
  static String? peek(SharedPreferences prefs) {
    final v = prefs.getString(
      SharedPreferenceConstants.announcementDonationVariant,
    );
    return (v == variantWebview || v == variantNative) ? v : null;
  }

  /// Stripe metadata / paywall URL key. Follows the `end_screen_inline_pay`
  /// convention so BigQuery can slice `paywall_source=announcement` by arm.
  static const paymentMetadataKey = experimentName;

  /// A per-tap correlation ID shared by GA and Stripe when analytics is enabled.
  static const tapIdMetadataKey = 'announcement_tap_id';

  /// Tag the checkout with the stored arm and attribute this specific one to
  /// its tap, even if the user's account changes before payment.
  static Map<String, String> checkoutMetadata(SharedPreferences prefs) {
    resolveVariant(prefs);
    final analyticsEnabled =
        prefs.getBool(SharedPreferenceConstants.analyticsFirebaseEnabled) ??
        true;
    return {
      ...paymentMetadata(prefs),
      if (analyticsEnabled) tapIdMetadataKey: const Uuid().v4(),
    };
  }

  /// `{announcement_donation_native: A|B}` once assigned, else empty.
  /// Never assigns — call `resolveVariant` at CTA tap time if a value is
  /// required.
  static Map<String, String> paymentMetadata(SharedPreferences prefs) {
    final v = peek(prefs);
    return v == null ? const {} : {paymentMetadataKey: v};
  }
}
