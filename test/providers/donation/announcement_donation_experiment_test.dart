import 'package:flutter_test/flutter_test.dart';
import 'package:medito/constants/strings/shared_preference_constants.dart';
import 'package:medito/providers/donation/announcement_donation_experiment.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const variantKey = SharedPreferenceConstants.announcementDonationVariant;
  const consentKey = SharedPreferenceConstants.analyticsFirebaseEnabled;

  test('everyone gets the webview; a stored native tag is kept', () async {
    SharedPreferences.setMockInitialValues({});
    var prefs = await SharedPreferences.getInstance();
    expect(AnnouncementDonationExperiment.resolveVariant(prefs), 'A');
    expect(AnnouncementDonationExperiment.peek(prefs), 'A');

    SharedPreferences.setMockInitialValues({variantKey: 'B'});
    prefs = await SharedPreferences.getInstance();
    expect(AnnouncementDonationExperiment.resolveVariant(prefs), 'A');
    expect(AnnouncementDonationExperiment.peek(prefs), 'B');
  });

  test('each eligible tap has a new ID and keeps the assigned arm', () async {
    SharedPreferences.setMockInitialValues({variantKey: 'B', consentKey: true});
    final prefs = await SharedPreferences.getInstance();

    final first = AnnouncementDonationExperiment.checkoutMetadata(prefs);
    final second = AnnouncementDonationExperiment.checkoutMetadata(prefs);

    expect(first['announcement_donation_native'], 'B');
    expect(second['announcement_donation_native'], 'B');
    expect(
      first['announcement_tap_id'],
      matches(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      ),
    );
    expect(second['announcement_tap_id'], isNot(first['announcement_tap_id']));
    expect(AnnouncementDonationExperiment.paymentMetadata(prefs), {
      'announcement_donation_native': 'B',
    });
  });

  test('opted-out checkout has an arm but no analytics tap ID', () async {
    SharedPreferences.setMockInitialValues({
      variantKey: 'A',
      consentKey: false,
    });
    final prefs = await SharedPreferences.getInstance();

    expect(AnnouncementDonationExperiment.checkoutMetadata(prefs), {
      'announcement_donation_native': 'A',
    });
  });
}
