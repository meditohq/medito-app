// cursor_rule.analyticsstrings.mdc
// Put all analytics event string constants in this file. Add a comment for each event describing the context in which it is used, so that in the future AI and maintainers can accurately translate or update them.

// This file contains all analytics event string constants used for Firebase Analytics, Meta App Events, and other analytics platforms.
// Add a comment for each event describing the context in which it is used, so future AI and maintainers can accurately translate or update them.

class AnalyticsEventConstants {
  // General events
  /// Event name for Firebase Analytics when a product is clicked in the shop section
  static const String productClicked = 'product_clicked';

  /// Event name for when the user changes the order of home screen widgets in CustomiseHomeLayoutScreen.
  /// Only sent when the order actually differs from the one the screen opened with.
  static const String homeWidgetOrderChanged = 'home_widget_order_changed';

  /// Comma-joined section names in their new order, e.g. `upNext,shortcuts,carousel,quote,products`.
  /// Firebase only accepts string/number parameter values; a List is dropped (Android drops the whole event).
  static const String paramHomeWidgetOrder = 'order';

  /// Name of the section now at the top of the home screen (the one the hero lays over its image).
  static const String paramHomeWidgetFirst = 'first';

  /// Description for the analytics event when the user changes the order of home screen widgets in CustomiseHomeLayoutScreen
  static const String homeWidgetOrderChangedDesc =
      'User changed the order of home screen widgets';

  // App lifecycle events
  /// Event logged once when the app is first opened
  static const String appFirstOpen = 'app_first_open';

  /// Event logged on a cold start, or a resume after 30+ min in the
  /// background (GA4's session timeout). Carries [paramLaunchType] and
  /// [paramNetworkType]; the baseline for network_type on session starts.
  static const String appOpen = 'app_open';

  /// How the app was opened for [appOpen]: 'cold' | 'resume'.
  static const String paramLaunchType = 'launch_type';

  // Payment and donation events
  /// Event logged when a one-time donation is successfully completed
  static const String donationOnetime = 'donation_onetime';

  /// Event logged when a monthly subscription donation is successfully completed
  static const String donationMonthly = 'donation_monthly';

  /// Event logged when a yearly subscription donation is successfully completed
  static const String donationYearly = 'donation_yearly';

  /// Event logged when a donation is initiated from the paywall (used by Meta)
  static const String paywallDonation = 'paywall_donation';

  /// Event logged for lifetime/one-time donations (used by Meta)
  static const String oneTimeDonation = 'onetime_donation';

  /// Event logged for monthly subscription donations (used by Meta)
  static const String monthlyDonation = 'monthly_donation';

  /// Event logged for yearly subscription donations (used by Meta)
  static const String yearlyDonation = 'yearly_donation';

  /// Event logged when the paywall is presented to the user
  static const String paywallPresented = 'paywall_presented';

  /// Event logged when paywall is dismissed without completing a payment
  static const String paywallDismissedNoPayment =
      'paywall_dismissed_no_payment';

  /// Fired just before the wallet/card sheet opens. The checkout denominator:
  /// sheets = success + failed + cancelled + silent abandonment.
  static const String paymentSheetPresented = 'payment_sheet_presented';

  /// Event logged when a payment fails
  static const String paymentFailed = 'payment_failed';

  /// After a successful donation: where the donor's email came from. One per
  /// donation on the surfaces that can pay without an address on the page.
  static const String donationEmailOutcome = 'donation_email_outcome';

  /// Event logged when a payment is cancelled by the user
  static const String paymentCancelled = 'payment_cancelled';

  // Onboarding events
  /// Event logged when user taps signup on onboarding splashscreen
  static const String onboardingSplashscreenSignupTap =
      'onboarding_splashscreen_signup_tap';

  /// Event logged when user taps continue on onboarding splashscreen
  static const String onboardingSplashscreenContinueTap =
      'onboarding_splashscreen_continue_tap';

  /// Event logged when user completes signup during onboarding
  static const String onboardingSignupCompleted = 'onboarding_signup_completed';

  /// Event logged when user sets a reminder during onboarding
  static const String onboardingReminderSetTap = 'onboarding_reminder_set_tap';

  /// Event logged when user skips reminder setup during onboarding
  static const String onboardingReminderSkipTap =
      'onboarding_reminder_skip_tap';

  /// Event logged when user confirms reminder setup during onboarding
  static const String onboardingReminderConfirmTap =
      'onboarding_reminder_confirm_tap';

  /// Event logged when user cancels reminder setup during onboarding
  static const String onboardingReminderCancelTap =
      'onboarding_reminder_cancel_tap';

  /// Event logged when the onboarding donation step first becomes visible —
  /// the true top of the onboarding donation funnel.
  ///
  /// Without it the earliest measurable event was [onboardingDonateNowTap]
  /// (webview arm) or the paywall itself, so the ask's own impression count had
  /// to be proxied by [onboardingQuestionFlowCompleted]. Since
  /// `onboarding_native_pay` the intro always renders and every arm has the
  /// same intro-tap step; [paramWouldBeVariant] records which page the CTA
  /// opens ('native' / 'webview'), and `experiment_name` / `variant_id` carry
  /// the arm (A = webview, B = native).
  static const String onboardingDonationScreenShown =
      'onboarding_donation_screen_shown';

  /// Native onboarding arm fell back to the webview (`reason`: `setup` when
  /// config/payment methods weren't ready in time, `payment_method_unavailable`
  /// when the sheet reported no usable method). The user stays in arm B.
  static const String onboardingNativePayFallback =
      'onboarding_native_pay_fallback';

  /// Event logged when user taps donate now during onboarding
  static const String onboardingDonateNowTap = 'onboarding_donate_now_tap';

  /// Event logged when user skips donation during onboarding
  static const String onboardingDonationSkipTap =
      'onboarding_donation_skip_tap';

  /// Event logged when user completes onboarding flow
  static const String onboardingCompleted = 'onboarding_completed';

  /// Fired once per install when onboarding assigns the user to an experiment
  /// arm. Carries paramExperimentName + paramVariantId so the test is queryable
  /// with the same BigQuery convention as the paywall experiments.
  static const String onboardingExperimentExposure =
      'onboarding_experiment_exposure';

  /// Parameter on onboardingReminderSetTap: which time-of-day chip the user
  /// picked — 'morning', 'evening', 'night', or 'custom'. (Chips shipped to
  /// everyone after the onboarding_reminder_time_chips A/B concluded 2026-08-25.)
  static const String paramReminderSlot = 'reminder_slot';

  /// Event logged when the pre-permission soft-ask is shown on the onboarding
  /// reminder screen, and when the user declines it. This is where the
  /// irreversible damage happens: every iOS denial recorded at this step is
  /// permanently_denied, so the system prompt never returns and no later
  /// surface can recover the user. A decline here leaves them askable.
  /// Continues to the system prompt = shown - declined.
  static const String onboardingReminderPrimerShown =
      'onboarding_reminder_primer_shown';
  static const String onboardingReminderPrimerDeclined =
      'onboarding_reminder_primer_declined';

  /// Event logged when the user taps the "Pick my own time" chip, BEFORE the
  /// time picker opens. Only a successful pick used to fire an event, so
  /// opening the picker and backing out left no trace; pairs with
  /// [onboardingReminderCustomCancel] to measure that drop-off.
  static const String onboardingReminderCustomTap =
      'onboarding_reminder_custom_tap';

  /// Event logged when the user dismisses the custom time picker without
  /// choosing a time. See [onboardingReminderCustomTap].
  static const String onboardingReminderCustomCancel =
      'onboarding_reminder_custom_cancel';

  /// Parameters on onboardingReminderSetTap carrying the hour (0-23) and
  /// minute the reminder series was actually anchored to, for both arms — so
  /// the control arm's implicit "same time tomorrow" default is comparable
  /// with a deliberate pick. [paramReminderSlot] only names the chip, which
  /// says nothing about what time the Custom pickers chose. Two ints rather
  /// than a formatted string keeps GA4 cardinality low.
  static const String paramReminderHour = 'reminder_hour';
  static const String paramReminderMinute = 'reminder_minute';

  /// Event logged on the user's very first interactive tap after completing
  /// onboarding. Fires exactly once per install.
  /// Parameter: paramTarget — describes what they tapped (e.g. 'up_next',
  /// 'shortcut', 'carousel', 'tab_explore', 'tab_settings', 'stats', 'product')
  static const String firstActionAfterOnboarding =
      'first_action_after_onboarding';

  /// Parameter for what the user tapped in firstActionAfterOnboarding
  static const String paramTarget = 'target';

  /// Event logged when user grants tracking permission during onboarding
  static const String onboardingTrackingPermissionGranted =
      'onboarding_tracking_permission_granted';

  /// Event logged when user denies tracking permission during onboarding
  static const String onboardingTrackingPermissionDenied =
      'onboarding_tracking_permission_denied';

  /// Event logged when user grants notifications permission during onboarding.
  /// Name is abbreviated ("notif" not "notifications") to stay within Firebase
  /// Analytics' 40-character event-name limit — the longer form was silently
  /// dropped and produced zero events in BigQuery.
  static const String onboardingNotificationsPermissionGranted =
      'onboarding_notif_permission_granted';

  /// Event logged when user denies notifications permission during onboarding.
  /// See note on [onboardingNotificationsPermissionGranted].
  static const String onboardingNotificationsPermissionDenied =
      'onboarding_notif_permission_denied';

  /// Impression event for the onboarding notifications screen copy A/B test.
  /// Logged once per screen render with a `variant` parameter ('a' or 'b').
  static const String onboardingNotificationsPreviewShown =
      'onboarding_notifications_preview_shown';

  // Feedback events
  /// Event logged when user submits post-meditation feedback
  static const String postMeditationFeedback = 'post_meditation_feedback';

  /// Rate option available on an eligible Settings visit, once per screen
  /// instance. This is availability, not a viewport impression or a rating.
  static const String settingsRateAvailable = 'settings_rate_available';

  /// User chose the Settings store link; does not imply a submitted rating.
  static const String settingsRateTap = 'settings_rate_tap';

  // Audio session events
  /// Event logged when an audio session is completed and stats are updated
  static const String audioSessionCompleted = 'audio_session_completed';

  /// Event logged once when playback of a track actually begins. Provides the
  /// denominator for completion rate. Same params as [audioSessionCompleted].
  static const String audioSessionStarted = 'audio_session_started';

  /// Event logged when a session finished on the Apple Watch is recorded on
  /// the phone. Kept separate from [audioSessionCompleted] so watch sessions
  /// (which never log [audioSessionStarted]) don't skew phone completion rate.
  static const String watchSessionCompleted = 'watch_session_completed';

  /// Event logged once when a started session ends WITHOUT completing
  /// (close, switch track, navigate-away-while-paused, background-while-paused,
  /// or replayed on next launch after a force-quit). Carries
  /// [paramPercentCompleted] and [paramElapsedSeconds] for drop-off analysis.
  /// See docs/ANALYTICS_SESSION_EVENTS.md for exact fire conditions.
  static const String audioSessionAbandoned = 'audio_session_abandoned';

  /// Parameter name for audio file ID
  static const String paramAudioFileId = 'audioFileId';

  /// Parameter name for audio file guide/narrator
  static const String paramAudioFileGuide = 'audioFileGuide';

  /// Parameter name for audio file duration in milliseconds
  static const String paramAudioFileDuration = 'audioFileDuration';

  /// Parameter for how far into the track the user got when abandoning,
  /// as an integer percent rounded to the nearest 10 and clamped to 0..90.
  static const String paramPercentCompleted = 'percent_completed';

  /// Parameter for elapsed playback time in whole seconds when abandoning.
  static const String paramElapsedSeconds = 'elapsed_seconds';

  /// Connection type when a session starts: wifi | mobile | ethernet | none |
  /// other | unknown. A permission-free proxy for "at home" (we never read
  /// the SSID, which would need location permission).
  static const String paramNetworkType = 'network_type';

  // Error and token events
  /// Event logged when unexpected logout occurs due to missing refresh token
  static const String unexpectedLogoutRefreshTokenMissing =
      'unexpected_logout_refresh_token_missing';

  /// Event logged when secure storage has persistent failures
  static const String secureStoragePersistentFailure =
      'secure_storage_persistent_failure';

  /// Event logged when token backup storage is attempted.
  /// No longer sent since Sep 2026 (was pure volume); kept for old builds' data.
  static const String tokenBackupStorageAttempt =
      'token_backup_storage_attempt';

  /// Event logged with result of token backup storage attempt.
  /// Since Sep 2026 only 'failure' is sent; older builds also sent 'success'.
  static const String tokenBackupStorageResult = 'token_backup_storage_result';

  /// Event logged when token is retrieved from backup storage
  static const String tokenRetrievedFromBackup = 'token_retrieved_from_backup';

  /// Event logged when token backup is attempted after an error
  static const String tokenBackupAfterErrorAttempt =
      'token_backup_after_error_attempt';

  /// Event logged with result of token backup after error attempt
  static const String tokenBackupAfterErrorResult =
      'token_backup_after_error_result';

  /// Event logged when refresh token retrieval fails
  static const String refreshTokenRetrievalFailed =
      'refresh_token_retrieval_failed';

  /// Event logged when refresh token read error occurs in SharedPreferences.
  /// Name is abbreviated to stay within Firebase Analytics' 40-character limit.
  static const String refreshTokenReadErrorSharedPreferences =
      'refresh_token_read_err_shared_prefs';

  /// Event logged when refresh token read error occurs in SecureStorage
  static const String refreshTokenReadErrorSecureStorage =
      'refresh_token_read_error_secure_storage';

  /// Event logged when email address save fails
  static const String emailAddressSaveFailed = 'email_address_save_failed';

  /// Event logged when email address save fails (second attempt)
  static const String emailAddressSaveFailed2 = 'email_address_save_failed2';

  /// Event logged when auth token storage fails
  static const String authTokenStorageFailed = 'auth_token_storage_failed';

  // Paywall source constants
  /// Paywall source identifier for onboarding flow
  static const String paywallSourceOnboarding = 'onboarding';

  /// Paywall source identifier for settings screen
  static const String paywallSourceSettings = 'settings';

  /// Paywall source identifier for end screen
  static const String paywallSourceEndScreen = 'end_screen';

  /// Paywall source identifier for announcement
  static const String paywallSourceAnnouncement = 'announcement';

  /// Fired once per session the first time a server-driven home announcement
  /// renders, so we can count impressions per announcement and segment by
  /// [paramLaunchSource] (did they see it after a deep link, a push, a daily
  /// reminder, a cold start, or a resume).
  static const String announcementImpression = 'announcement_impression';

  /// Fired when the user taps Dismiss on a home announcement.
  static const String announcementDismissed = 'announcement_dismissed';

  /// Fired when the user taps the CTA on a home announcement. The paywall
  /// source for donation CTAs is already [paywallSourceAnnouncement]; this
  /// event covers non-donation CTAs too and carries [paramLaunchSource].
  static const String announcementCtaTapped = 'announcement_cta_tapped';

  /// The server's announcement id (admin-dashboard record).
  static const String paramAnnouncementId = 'announcement_id';

  /// The announcement's CTA type as sent by the server (e.g. 'donation',
  /// 'route', 'url'). 'none' when there is no CTA.
  static const String paramAnnouncementCtaType = 'announcement_cta_type';

  /// The reason the app most recently foregrounded or routed before this
  /// event: cold | resume | deep_link | push | smart_reminder. Written by
  /// [LaunchSourceTracker]. "Latest wins" within a session.
  static const String paramLaunchSource = 'launch_source';

  // Analytics parameter names
  /// Parameter name for donation/payment amount
  static const String paramAmount = 'amount';

  /// Parameter name for donation currency
  static const String paramDonationCurrency = 'donation_currency';

  /// Parameter name for paywall identifier
  static const String paramPaywallId = 'paywall_id';

  /// Parameter name for Medito user identifier
  static const String paramMeditoUserId = 'medito_user_id';

  /// Parameter name for paywall source
  static const String paramPaywallSource = 'paywall_source';

  /// Parameter name for payment intent identifier
  static const String paramPaymentIntentId = 'payment_intent_id';

  /// Our own slug for a failure. Expect a lot of 'generic_error' — the
  /// Stripe-native params below are what actually identify a cause.
  static const String paramFailureReason = 'failure_reason';

  /// Stripe FailureCode: "Failed" | "Canceled" | "Timeout" | "Unknown".
  static const String paramStripeCode = 'stripe_code';

  /// Stripe's API-level error code.
  static const String paramStripeErrorCode = 'stripe_error_code';

  /// Stripe's decline_code, e.g. "insufficient_funds".
  static const String paramDeclineCode = 'decline_code';

  /// Stripe's error type, e.g. "card_error".
  static const String paramStripeErrorType = 'stripe_error_type';

  /// 'apple_pay' | 'google_pay' | 'card'. Only iOS with a wallet gets the
  /// one-tap confirm; everything else falls through to the full PaymentSheet.
  static const String paramPaymentMethod = 'payment_method';

  /// 'known' (sent with the payment) | 'sheet' (Stripe had it after the
  /// payment sheet) | 'prompt' (typed afterwards) | 'prompt_skipped' |
  /// 'prompt_not_saved' | 'check_failed' (could not ask the donate API).
  /// The last three leave the Stripe Customer without an address unless the
  /// webhook backfill finds one.
  static const String paramEmailSource = 'email_source';

  /// 'one_time' | 'monthly' | 'yearly'.
  static const String paramPaymentFrequency = 'payment_frequency';

  /// Parameter name for donation page A/B test variant
  static const String paramVariantId = 'variant_id';

  /// Parameter name for an experiment's human-readable name/slug (e.g.
  /// "onboarding_first_meditation"). Matches the BigQuery convention used to
  /// segment experiments alongside [paramVariantId].
  static const String paramExperimentName = 'experiment_name';

  /// Parameter name for the active experiment slug/ID (e.g. "donate3"). This
  /// is the stable identifier and matches what's attached to Stripe payment
  /// metadata under the same key. Source: JS bridge `experiment_id` field.
  static const String paramExperimentId = 'experiment_id';

  /// Event logged once when the donation/paywall page is viewed in the in-app webview
  static const String donationPageViewed = 'donation_page_viewed';

  /// Event logged when the in-app paywall webview begins loading. Paired with
  /// [paywallWebviewLoadFinished] / [paywallWebviewLoadFailed] so the funnel
  /// between paywall_presented and donation_page_viewed can be split into
  /// "loaded successfully but bounced" vs "never loaded".
  static const String paywallWebviewLoadStarted =
      'paywall_webview_load_started';

  /// Event logged when the in-app paywall webview finishes loading. Includes
  /// a `duration_ms` parameter measured from load start.
  static const String paywallWebviewLoadFinished =
      'paywall_webview_load_finished';

  /// Event logged when the in-app paywall webview fails to load (main-frame
  /// error or load timeout). Includes `duration_ms` and `reason`.
  static const String paywallWebviewLoadFailed = 'paywall_webview_load_failed';

  /// Event logged when the paywall config does not arrive before the onboarding
  /// donation screen's wait expires, so the user is served the webview arm
  /// regardless of the arm the server would have assigned. Without this event
  /// those users are indistinguishable from genuine variant-A traffic, and
  /// because the trigger is a slow config fetch they skew slow-network — which
  /// biases conversion, not just arm volume. Includes `duration_ms` (the wait
  /// that elapsed) and `paywall_source`.
  static const String paywallConfigTimeout = 'paywall_config_timeout';

  /// Event logged when the paywall config arrives *after* the screen already
  /// fell back to the webview arm. Carries `would_be_variant` — the arm the
  /// config actually specified — which is what makes the native_paywall
  /// denominator correctable: it reports how many fallback users the server
  /// had assigned to the native arm. Also includes `paywall_source`.
  static const String paywallConfigLateArrival = 'paywall_config_late_arrival';

  /// Parameter carrying the arm a late-arriving paywall config specified, for
  /// users already committed to the webview fallback ('native' or 'webview').
  static const String paramWouldBeVariant = 'would_be_variant';

  /// Parameter for elapsed load time in milliseconds (paywall webview events)
  static const String paramDurationMs = 'duration_ms';

  /// Parameter for the reason a paywall webview load failed
  /// ('timeout' or 'main_frame_error').
  static const String paramReason = 'reason';

  /// Parameter name for revenue (used by Meta)
  static const String paramRevenue = 'revenue';

  /// Parameter name for currency: ISO code, upper case on the GA4 donation
  /// events (also used by Meta)
  static const String paramCurrency = 'currency';

  /// GA4's standard monetary value, in major units (10.0 for $10). Google Ads
  /// reads value + currency when GA4 events are imported as conversions.
  static const String paramValue = 'value';

  // Up Next widget events
  /// Event logged when user taps the Up Next widget to start a session
  static const String upNextTapped = 'up_next_tapped';

  /// Event logged when user swipes to skip the Up Next session
  static const String upNextSkipped = 'up_next_skipped';

  /// User opened the Up Next pack from the card's swipe menu.
  static const String upNextPackOpened = 'up_next_pack_opened';

  /// The pinned pack is finished and the completed state was shown.
  /// Once per pack per install; before Sep 2026 it fired on every Home mount.
  static const String upNextPackCompleted = 'up_next_pack_completed';

  /// The completed-state CTA was accepted and the next pack pinned.
  static const String upNextNextPackPinned = 'up_next_next_pack_pinned';

  /// The user finished the last pack on the path (or the megapack).
  /// Once per pack per install; before Sep 2026 it fired on every Home mount.
  static const String upNextPathCompleted = 'up_next_path_completed';

  /// The Up Next card was on screen. Fires once each time the card is built
  /// (a Home mount, or the card moving on to a new session), so it counts Home
  /// visits with the card visible, not distinct users — read it as distinct
  /// users per day. It is the denominator [upNextTapped] never had.
  /// Params: [paramUpNextState] ('session' | 'completed'), [paramUpNextStyle],
  /// [paramSessionId] (session state only), plus the usual pack params.
  static const String upNextShown = 'up_next_shown';

  /// How the card is presented: 'card' (its own row) or 'hero' (laid over the
  /// Home image). Also added to the other up_next_* events.
  static const String paramUpNextStyle = 'style';

  /// What the card showed: 'session' (next track to play) or 'completed'
  /// (the pinned pack is finished).
  static const String paramUpNextState = 'state';

  /// Parameter name for the session/track ID in up next events. On the
  /// Start/Continue button it is the track that button plays, the same id
  /// [upNextTapped] reports, so the two join on it.
  static const String paramSessionId = 'session_id';

  /// Parameter name for the pack ID in up next events
  static const String paramPackId = 'pack_id';

  /// The pack pinned by the completed-state CTA.
  static const String paramNextPackId = 'next_pack_id';

  /// Path position being moved into.
  static const String paramNextPackSequencePosition =
      'next_pack_sequence_position';

  /// 1-based position on the path, or 'none' when off it.
  static const String paramPackSequencePosition = 'pack_sequence_position';

  /// Whether the completed state had a next pack to offer.
  static const String paramHasNextPack = 'has_next_pack';

  /// 'megapack' | 'sequence' | 'custom' — which Up Next cohort the user is in.
  static const String paramUpNextMode = 'up_next_mode';

  /// 1-based index of the session within its pack.
  static const String paramSessionIndexInPack = 'session_index_in_pack';

  static const String paramPackTotalSessions = 'pack_total_sessions';

  /// On audioSessionStarted: the screen the session was started from, one of
  /// the `SessionOrigin` values ('home_up_next', 'pack_button',
  /// 'pack_track_row', 'search', … or 'other'). [paramPackId] rides along
  /// when the track was reached through a pack.
  static const String paramStartSource = 'start_source';

  // Your Path (Up Next) pack selection from the pack screen
  /// The user set a pack as Your Path via the pack screen button.
  /// Params: [paramPackId], [paramPreviousPackId].
  static const String packPinned = 'pack_pinned';

  /// The user removed the pack from Your Path via the pack screen sheet.
  /// Params: [paramPackId].
  static const String packUnpinned = 'pack_unpinned';

  /// The pack screen's Start/Continue play button was tapped — every tap, not
  /// just the ones that change Home (that is [packPinned], which stays silent
  /// when the pack is already pinned and so hid the common Continue case).
  /// Params: [paramPackId], [paramSessionId] (the track it plays),
  /// [paramButtonLabel], [paramAlreadyPinned], [paramSessionIndexInPack],
  /// [paramPackTotalSessions], [paramPackSequencePosition], [paramUpNextMode].
  static const String packPathButtonTapped = 'pack_path_button_tapped';

  /// 'start' (nothing finished yet) or 'continue'.
  static const String paramButtonLabel = 'label';

  /// 'true' when the pack was already what Home continues.
  static const String paramAlreadyPinned = 'already_pinned';

  /// Pack that was Your Path before this one replaced it.
  static const String paramPreviousPackId = 'previous_pack_id';

  // Home-screen widget events (iOS + Android)
  /// Event logged when the user taps a home-screen widget. Detected via the
  /// `source=home_widget` query param on the deep link the widget fires.
  static const String homeWidgetTapped = 'home_widget_tapped';

  /// Event logged when the user successfully pins a widget from in-app
  /// (Android only — iOS doesn't expose a programmatic pin API).
  static const String homeWidgetPinRequested = 'home_widget_pin_requested';

  /// Event logged when the iOS "how to add a widget" sheet is opened from
  /// Settings (iOS has no pin API, so this stands in for the Android pin).
  static const String homeWidgetInstructionsShown =
      'home_widget_instructions_shown';

  /// Parameter naming the widget kind: `up_next`, `streak`, `consistency`,
  /// or the Lock Screen's `lock_streak` / `lock_consistency`.
  static const String paramWidgetType = 'widget_type';

  /// Parameter for where the tapped widget sits (iOS): `home_screen`,
  /// `standby` or `lock_screen`. Absent on Android and older builds.
  static const String paramWidgetPlacement = 'placement';

  /// Sentinel value for the `source` deep-link query param that identifies
  /// the link as coming from a home-screen widget tap.
  static const String widgetDeepLinkSource = 'home_widget';

  // Onboarding question/result events
  /// Event logged when the new onboarding question flow is started
  static const String onboardingQuestionFlowStarted =
      'onboarding_question_flow_started';

  /// Event logged when the user answers the experience level question
  /// Parameter: paramAnswer ('never_tried', 'a_little', 'regular_practice')
  static const String onboardingExperienceAnswered =
      'onboarding_experience_answered';

  /// Parameter for the selected answer in onboarding question events
  static const String paramAnswer = 'answer';

  /// GA4 user property holding the onboarding experience answer
  /// ('never_tried', 'a_little', 'regular_practice'). Set once when the user
  /// answers, so all downstream events — including the first-meditation A/B
  /// test — can be segmented by experience level in BigQuery.
  static const String userPropExperienceLevel = 'experience_level';

  /// GA4 user properties sizing the audience for a watch app: whether the
  /// phone has a paired Apple Watch / Wear OS watch set up, and whether the
  /// Medito watch app is on it ('true' / 'false'). Set on every Home launch.
  static const String userPropHasPairedWatch = 'has_paired_watch';
  static const String userPropWatchAppInstalled = 'watch_app_installed';

  /// Settings "Medito on your watch" row (shown when a watch is paired but the
  /// Medito watch app isn't on it). Tapped when the row is opened; `opened`
  /// says whether the watch's store / the Watch app could be opened.
  static const String watchInstallPromptTapped = 'watch_install_prompt_tapped';

  /// GA4 user property listing the home-screen widget kinds the user has
  /// placed, sorted and comma-joined ('consistency,up_next'), or 'none'.
  /// 'lock' is the iOS Lock Screen widget.
  /// Set on every Home launch so passive (never-tapped) widgets are visible.
  static const String userPropHomeWidgets = 'home_widgets';

  /// GA4 user property for the Zen Mode setting ('on' / 'off'). Set on every
  /// launch and whenever the user toggles it, so adoption can be read from
  /// BigQuery and other metrics segmented by it.
  static const String userPropZenMode = 'zen_mode';

  /// GA4 user property for whether daily reminders can actually reach the
  /// user: 'on' (enabled and notification permission granted), 'blocked'
  /// (enabled in the app but permission off in system settings), or 'off'.
  /// Set on every launch and foreground, and when the user toggles reminders.
  static const String userPropRemindersOn = 'reminders_on';

  /// GA4 user property for the OS notification permission on its own,
  /// whatever the reminder setting: 'granted', 'provisional' (iOS quiet
  /// delivery) or 'denied' (refused, or never asked). Set together with
  /// [userPropRemindersOn]: every launch, foreground and reminder toggle.
  static const String userPropNotifPermission = 'notif_permission';

  /// Logged once per iOS install with Apple's AdServices answer for whether
  /// the install came from an Apple Ads campaign. Params: attributed
  /// ('true' / 'false'); when attributed also campaign_id, ad_group_id,
  /// keyword_id, claim_type ('Click' / 'Impression'), conversion_type
  /// ('Download' / 'Redownload'), country_or_region. Attributed installs also
  /// get utm_source 'apple-search' / utm_medium 'asa' (unless a deep link
  /// already set UTMs), which flow into GA4 user properties and Stripe
  /// metadata like deep-link UTMs do.
  static const String appleAdsAttribution = 'apple_ads_attribution';

  /// Event logged when the new onboarding question flow is completed
  /// Parameter: paramResultState — 'state_a', 'state_b', or 'state_c'
  static const String onboardingQuestionFlowCompleted =
      'onboarding_question_flow_completed';

  /// Parameter for the result state shown on the onboarding result screen
  static const String paramResultState = 'result_state';

  /// Event logged when the end-screen donation card first becomes visible in
  /// its ASK state (the amount/CTA card, not the post-donation thank-you).
  ///
  /// This is the denominator the end-screen donation funnel never had: the card
  /// renders on every end screen unless snoozed, but [donationPageViewed] only
  /// fires once the user taps through and the webview loads, so tap-through was
  /// previously unmeasurable and had to be proxied by `audio_session_completed`
  /// (which over-counts — one user sees the card many times).
  /// Parameter: [paramPaywallSource] (always 'end_screen').
  static const String endScreenDonationCardShown =
      'end_screen_donation_card_shown';

  /// Event logged when the end-screen donation card renders in its snoozed
  /// thank-you state instead of the ask. Keeps [endScreenDonationCardShown] a clean
  /// ask-impression count while still accounting for every render, so
  /// suppression volume is visible rather than silently missing.
  static const String endScreenDonationCardSuppressed =
      'end_screen_donation_card_suppressed';

  /// Event logged when the end-screen donation card fails to load its CMS
  /// content (an impression that could never convert). Analogous to
  /// [paywallWebviewLoadFailed] one step earlier in the funnel.
  static const String endScreenDonationCardLoadFailed =
      'end_screen_donation_card_load_failed';

  /// Event logged when the user taps a donate CTA on the end-screen donation
  /// card, BEFORE any navigation or webview load. Pairs with
  /// [donationPageViewed] to split "tapped but the paywall never rendered"
  /// from "saw the paywall and bounced".
  /// Parameters: [paramPaywallSource], [paramButtonIndex], [paramCardState].
  static const String endScreenDonationCardDonateTap =
      'end_screen_donation_card_donate_tap';

  /// Event logged when the user snoozes the donation ask for 30 days from the
  /// card's info dialog ("Hide for now").
  static const String endScreenDonationCardSnoozed =
      'end_screen_donation_card_snoozed';

  /// Event logged when the user opens the "?" info dialog on the donation card.
  static const String endScreenDonationCardInfoOpened =
      'end_screen_donation_card_info_opened';

  /// Event logged when a finished session's end screen is rebuilt on launch
  /// because the app was killed before it could open (session ended with the
  /// screen off). The end screen's own events follow as usual.
  static const String endScreenRestored = 'end_screen_restored';

  /// Parameter naming which donate CTA was tapped when the CMS supplies more
  /// than one button (0-based).
  static const String paramButtonIndex = 'button_index';

  /// Parameter on [endScreenDonationCardShown] in the `end_screen_inline_pay`
  /// experiment: 'true' when variant B actually rendered the inline chips +
  /// pay button, 'false' when it fell back to the control CTA (paywall config
  /// unavailable or no monthly ladder). Lets the readout separate "B as
  /// designed" from "B degraded to A".
  static const String paramInlineRendered = 'inline_rendered';

  /// `end_screen_milestone_refresh` A/B, on the end-screen donation card
  /// events: this install's arm ('A' normal card, 'B' personal-stat card on
  /// milestone sessions). Its own key because `variant_id` on these events
  /// still belongs to `end_screen_inline_pay`.
  static const String paramMilestoneRefresh = 'milestone_refresh';

  /// Which milestone this end screen's session crossed ('sessions' or
  /// 'streak'), logged in BOTH arms so milestone showings compare like with
  /// like. Absent on ordinary showings.
  static const String paramMilestoneKind = 'milestone_kind';

  /// The threshold crossed, e.g. 25 sessions or a 30-day streak.
  static const String paramMilestoneValue = 'milestone_value';

  /// paywall_id for the inline end-screen pay flow (variant B), so its
  /// donation_* / payment_failed events are distinguishable from the webview
  /// ('paywall_webview') and onboarding native page ('paywall_native').
  static const String paywallIdEndScreenInline = 'paywall_end_screen_inline';

  /// Logged when the splash screen gives up on startup and shows the
  /// "offline mode" message. That fallback fires on more than a missing
  /// connection (slow or blocked routes tripping the watchdog, server
  /// errors, failed sign-in), so this carries [paramStartupPath],
  /// [paramStartupStep], [paramErrorKind], [paramErrorType] and
  /// [paramElapsedMs]. Read it by country: a regional block shows up as one
  /// country with a high rate of timeout / network_* kinds.
  static const String offlineModeEntered = 'offline_mode_entered';

  /// On [offlineModeEntered]: which fallback fired ('services_init',
  /// 'auth_check', 'anonymous_sign_in').
  static const String paramStartupPath = 'startup_path';

  /// On [offlineModeEntered]: the startup step in progress when it failed
  /// ('auth_init', 'headers_push_token', 'fetch_user', ...).
  static const String paramStartupStep = 'startup_step';

  /// On [offlineModeEntered]: the Dart type of the error.
  static const String paramErrorType = 'error_type';

  /// On [offlineModeEntered]: milliseconds from the start of the auth check
  /// to the failure.
  static const String paramElapsedMs = 'elapsed_ms';

  /// Parameter on [endScreenDonationCardLoadFailed]: the failure class, e.g.
  /// 'network_offline', 'network_hostLookup', 'timeout', 'server',
  /// 'unauthorized'. Added because the Android resume-time failure (Sep 2026)
  /// could not be diagnosed from the bare event.
  static const String paramErrorKind = 'error_kind';

  /// Parameter distinguishing the donation card's render state: 'ask' (first
  /// or repeat ask) vs 'thanks' (post-donation "Donate again").
  static const String paramCardState = 'card_state';

  /// On [endScreenDonationCardSuppressed]:
  /// why the ask is suppressed — 'donor' (this install completed a donation)
  /// or 'hidden' ("Hide for now" from the info dialog, no donation on
  /// record). Without it, repeat-donation rates among real donors were
  /// diluted by snoozers (Sep 2026 read: 1,414 thanked users, mixed).
  static const String paramSnoozeReason = 'snooze_reason';

  /// Event logged when the end-screen daily-reminders card first becomes
  /// visible to the user (i.e. shouldShowReminderPromptProvider is true).
  static const String endScreenReminderPromptShown =
      'end_screen_reminder_prompt_shown';

  /// Event logged when the user taps "Not now" on the end-screen reminders card
  /// (7-day snooze).
  static const String endScreenReminderPromptSnoozed =
      'end_screen_reminder_prompt_snoozed';

  /// Event logged when the user taps the ✕ button on the end-screen reminders
  /// card (permanent dismiss).
  static const String endScreenReminderPromptDismissed =
      'end_screen_reminder_prompt_dismissed';

  /// Event logged when the end-screen "save your progress" account-conversion
  /// card first becomes visible (shouldShowAccountPromptProvider is true).
  static const String endScreenAccountPromptShown =
      'end_screen_account_prompt_shown';

  /// Event logged when the user taps the primary CTA on the account-conversion
  /// card, opening the sign-in sheet. Pair with [onboardingSignupCompleted]
  /// carrying [paramSource] = [sourceEndScreen] to measure conversion.
  static const String endScreenAccountPromptTapped =
      'end_screen_account_prompt_tapped';

  /// Logged once the user turns usage stats back on from the end-screen
  /// re-consent card (iOS users opted out by the old ATT path). Params:
  /// [paramSource], [paramImpression]. Nothing is logged for impressions or
  /// "Keep them off": analytics is off for these users and stays off.
  static const String analyticsReconsentAccepted =
      'analytics_reconsent_accepted';

  /// Which showing of a capped ask was answered (1-based).
  static const String paramImpression = 'impression';

  /// Event logged when the user taps "Turn on reminders", the time-choice
  /// sheet (or the custom time picker it leads to) opens, and they close it
  /// without picking a time. Before this the card scheduled "same time
  /// tomorrow" silently; now the sheet is a step the funnel can lose people at.
  /// Continues = shown - dismissed. Successful picks arrive as
  /// [notificationsEnabled] with [paramReminderSlot], same as Settings.
  static const String endScreenReminderSheetShown =
      'end_screen_reminder_sheet_shown';
  static const String endScreenReminderSheetDismissed =
      'end_screen_reminder_sheet_dismissed';

  /// Event logged when the user taps "Turn on daily reminders" but the OS
  /// permission dialog returns denied.
  static const String endScreenReminderOsDenied =
      'end_screen_reminder_os_denied';

  /// Event logged when the pre-permission soft-ask is shown, and when the user
  /// declines it. A decline never raises the system dialog, so these users
  /// remain askable on a later session — unlike a system-level denial, which
  /// is permanent on iOS. Continues to the system prompt = shown - declined.
  static const String endScreenReminderPrimerShown =
      'end_screen_reminder_primer_shown';
  static const String endScreenReminderPrimerDeclined =
      'end_screen_reminder_primer_declined';

  /// The "permission is permanently denied, go to the phone's settings" flow,
  /// shared by onboarding, the end-screen card and the settings tile — the
  /// [paramSource] param says which. Sending someone to settings used to be a
  /// one-way trip with no follow-up, so none of it was measurable:
  /// [notificationSettingsPromptShown] is the ask, [notificationSettingsOpened]
  /// is them going, and [notificationPermissionRecovered] is the payoff — a
  /// user who came back with permission granted and had their reminder set up
  /// for them rather than having to tap the control a second time.
  static const String notificationSettingsPromptShown =
      'notification_settings_prompt_shown';
  static const String notificationSettingsOpened =
      'notification_settings_opened';
  static const String notificationPermissionRecovered =
      'notification_permission_recovered';

  /// Event logged when permission was granted but scheduling the reminder
  /// series then threw. Without it this failure was silent in both the UI and
  /// analytics: the user appears to have enabled reminders and never gets one.
  static const String endScreenReminderEnableFailed =
      'end_screen_reminder_enable_failed';

  /// Event logged when the user enables daily reminders/notifications.
  /// Parameter: paramSource ('end_screen', 'settings')
  static const String notificationsEnabled = 'notifications_enabled';

  /// Event logged when the user disables daily reminders/notifications.
  /// Parameter: paramSource ('settings')
  static const String notificationsDisabled = 'notifications_disabled';

  /// Event logged when a notification is TAPPED. Nothing in the app logged
  /// this before, and the daily-reminder series shipped a bare ISO date string
  /// as its payload, which `json.decode` rejected — so the tap was swallowed,
  /// never navigated and never measured. Every question about whether the
  /// reminders work has had to be answered by inference instead.
  ///
  /// Params: [paramSource] ('smart_reminder' (legacy value, kept for analytics continuity) | 'push'), plus
  /// [paramNotificationDay] for the reminder series so open rate can be read
  /// per day of the sequence (the series escalates its copy by day).
  static const String notificationOpened = 'notification_opened';

  /// Which day of the daily-reminder series was tapped (1-15, or 30).
  static const String paramNotificationDay = 'notification_day';

  /// Source value for a tap on a locally-scheduled daily reminder. The
  /// string is unchanged from the old "smart reminders" name so historical
  /// BigQuery rows stay comparable.
  static const String sourceLocalReminder = 'smart_reminder';

  /// Source value for a tap on a remote push (FCM campaign).
  static const String sourcePush = 'push';

  /// Parameter name for the source screen that triggered a notifications_enabled
  /// or notifications_disabled event
  static const String paramSource = 'source';

  /// Source value for notifications enabled from the end screen
  static const String sourceEndScreen = 'end_screen';

  /// Source value for notifications enabled from the settings screen
  static const String sourceSettings = 'settings';

  /// Source value for account creation started from the onboarding splash.
  static const String sourceSplash = 'splash';

  /// Source value for account creation reached via a magic-link / deep link.
  static const String sourceDeeplink = 'deeplink';

  // "Silence phone during meditation" (Android Do Not Disturb) setting.
  /// The user picked On or Off in the settings sheet and the value actually
  /// changed. Params: [paramEnabled] ('true' | 'false'), [paramSource]
  /// ('settings').
  static const String dndSettingChanged = 'dnd_setting_changed';

  /// The user chose On without Android's Do Not Disturb access, so the
  /// explanation dialog offering the system page was shown. Param:
  /// [paramSource] ('settings').
  static const String dndAccessPromptShown = 'dnd_access_prompt_shown';

  /// The user accepted that dialog and the system access page was opened.
  static const String dndAccessSettingsOpened = 'dnd_access_settings_opened';

  /// The user came back from the system page with access granted (the
  /// setting was then turned on for them) or without it.
  static const String dndAccessGranted = 'dnd_access_granted';
  static const String dndAccessDenied = 'dnd_access_denied';

  /// Parameter: new value of a boolean setting, as 'true' / 'false'.
  static const String paramEnabled = 'enabled';

  // Shortcut events
  /// Event logged when the user taps a shortcut chip on the home screen.
  /// Parameters: paramShortcutId, paramShortcutTitle, paramShortcutType
  static const String shortcutTapped = 'shortcut_tapped';

  /// Parameter name for the shortcut id in shortcut_tapped events
  static const String paramShortcutId = 'shortcut_id';

  /// Parameter name for the shortcut human-readable title
  static const String paramShortcutTitle = 'shortcut_title';

  /// Parameter name for the shortcut destination type (e.g. pack, track, link)
  static const String paramShortcutType = 'shortcut_type';

  /// The user tapped a card in the home Featured row. Until this existed the
  /// row's only signal was first_action_after_onboarding (target 'carousel'),
  /// so its ongoing use could not be compared with the shortcuts'.
  /// Parameters: paramCarouselItemId, paramCarouselItemTitle,
  /// paramCarouselItemType, paramCarouselPosition.
  static const String carouselItemTapped = 'carousel_item_tapped';

  static const String paramCarouselItemId = 'carousel_item_id';
  static const String paramCarouselItemTitle = 'carousel_item_title';

  /// Destination type of the card (e.g. pack, track, link).
  static const String paramCarouselItemType = 'carousel_item_type';

  /// 1-based position of the card in the row.
  static const String paramCarouselPosition = 'carousel_position';

  /// The user moved to a different main tab. screen_view cannot answer "who
  /// opens Explore": every tab is built at launch, so Home, Explore and
  /// Settings all log a screen_view for nearly every user. Also fires when
  /// the back button returns to Home from another tab.
  /// Parameters: paramTab, paramFromTab ('home', 'explore', 'search',
  /// 'settings').
  static const String tabSelected = 'tab_selected';

  static const String paramTab = 'tab';
  static const String paramFromTab = 'from_tab';

  /// The user started a session from the home Timer screen. The session
  /// itself then logs audio_session_started/completed/abandoned with an
  /// audioFileId of `timer-<mode>-<ms>`. Parameters: timer_mode
  /// (countdown/stopwatch), duration_minutes (0 for stopwatch), sound_id.
  static const String timerStarted = 'timer_started';
  static const String paramTimerMode = 'timer_mode';
  static const String paramDurationMinutes = 'duration_minutes';
  static const String paramSoundId = 'sound_id';
  static const String paramSessionBells = 'session_bells';

  /// How the countdown length on [timerStarted] was set: preset (a chip),
  /// wheel (scrolled), remembered (last session's, untouched) or default
  /// (first visit, untouched). Absent for a stopwatch.
  static const String paramLengthSource = 'length_source';

  /// The Timer screen opened. Parameter: source — shortcut (home tile),
  /// offline (Home's no-connection screen), history (a timer row in History)
  /// or deeplink (anything else that routes to the timer).
  static const String timerOpened = 'timer_opened';
  static const String sourceShortcut = 'shortcut';
  static const String sourceOffline = 'offline';
  static const String sourceHistory = 'history';

  /// Guide reported on the audio_session_* events of a Timer session.
  static const String timerGuide = 'timer';

  /// User switches session bells on/off in the sound sheet. Parameters:
  /// enabled (1/0), is_timer (1/0).
  static const String sessionBellsToggled = 'session_bells_toggled';

  /// The user tapped End session in a timer. Parameters: timer_mode,
  /// elapsed_seconds ([paramElapsedSeconds]), recorded (1 if it was long
  /// enough to save, else 0).
  static const String timerEnded = 'timer_ended';
  static const String paramRecorded = 'recorded';

  /// The user opened a tag's track list (TagView).
  /// Parameters: 'tag_id', 'tag_group'.
  static const String tagOpened = 'tag_opened';

  // Search events
  /// One search the user committed to: they opened a result, submitted, cleared
  /// the field, or stopped typing for 3s (see SearchQueryLogger). Before Oct
  /// 2026 it fired on every 500ms pause, so older data is full of half-typed
  /// words. Parameters: paramSearchTerm (trimmed, lowercased, '[redacted]' if it
  /// looked like an email or phone number), paramSearchTermLength,
  /// paramHasResults ('true'/'false'; absent if results were still loading).
  static const String searchPerformed = 'search_performed';

  /// A committed search with zero packs and zero tracks, i.e. a
  /// content/discovery gap. Sent alongside [searchPerformed] with the same
  /// term. Parameters: paramSearchTerm.
  static const String searchNoResults = 'search_no_results';

  /// Whether a committed search found anything: 'true' or 'false'.
  static const String paramHasResults = 'has_results';

  /// The query text the user searched for.
  static const String paramSearchTerm = 'search_term';

  /// The length of the query text (useful for spotting abandoned partial
  /// searches independent of the term itself).
  static const String paramSearchTermLength = 'search_term_length';

  // Favourite events. Defined long before they were wired up: nothing logged
  // them until Oct 2026, so there is no favourites history in BigQuery before
  // that release.
  /// User added a track to favourites from the track screen.
  /// Parameter: [paramTrackId].
  static const String trackFavourited = 'track_favourited';

  /// User removed a track from favourites on the track screen.
  /// Parameter: [paramTrackId].
  static const String trackUnfavourited = 'track_unfavourited';

  /// User added a pack to favourites from the pack screen.
  /// Parameter: [paramPackId].
  static const String packFavourited = 'pack_favourited';

  /// User removed a pack from favourites on the pack screen.
  /// Parameter: [paramPackId].
  static const String packUnfavourited = 'pack_unfavourited';

  /// User started downloading all sessions in a pack.
  /// Parameter: [paramPackId].
  static const String packBatchDownloadStarted = 'pack_batch_download_started';

  /// Batch download of all sessions in a pack completed.
  /// Parameter: [paramPackId].
  static const String packBatchDownloadCompleted =
      'pack_batch_download_completed';

  /// Batch download of sessions in a pack was cancelled.
  /// Parameter: [paramPackId].
  static const String packBatchDownloadCancelled =
      'pack_batch_download_cancelled';

  /// User deleted all downloaded sessions of a pack.
  /// Parameter: [paramPackId].
  static const String packBatchDownloadsDeleted =
      'pack_batch_downloads_deleted';

  /// Track id (not the audio file id) on the favourite events.
  static const String paramTrackId = 'track_id';

  // Quote share events
  /// Event logged when the user opens the quote share screen by tapping the
  /// daily quote widget on the home screen.
  /// Parameters: paramQuoteId, paramQuoteAuthor
  static const String quoteShareOpened = 'quote_share_opened';

  /// Event logged when the user actually triggers the OS share sheet from the
  /// quote share screen.
  /// Parameters: paramQuoteId, paramQuoteAuthor, paramQuoteSharePalette
  static const String quoteShared = 'quote_shared';

  /// Parameter name for the daily quote's id.
  static const String paramQuoteId = 'quote_id';

  /// Parameter name for the daily quote's author.
  static const String paramQuoteAuthor = 'quote_author';

  /// Parameter name for the background palette selected on the quote share
  /// screen (e.g. 'Midnight', 'Cream'). Lets us see which backgrounds people
  /// actually pick.
  static const String paramQuoteSharePalette = 'palette';

  // Player and background sound options.
  /// User chooses a playback speed. Parameter: speed (multiplier).
  static const String playerSpeedChanged = 'player_speed_changed';

  /// User changes repeat mode. Parameter: repeat_mode (none, once, infinite).
  static const String playerRepeatChanged = 'player_repeat_changed';

  /// User requests a download from the player; does not imply success. Parameters: track_id, file_id.
  static const String playerDownloadTapped = 'player_download_tapped';

  /// User confirms deleting a player download. Parameters: track_id, file_id.
  static const String playerDownloadDeleteConfirmed =
      'player_download_delete_confirmed';

  /// User opens the background sound screen from the player.
  static const String playerBackgroundSoundsOpened =
      'player_background_sounds_opened';

  /// User taps background sounds on a track that disables them. Parameter: track_id.
  static const String playerBackgroundSoundsUnavailable =
      'player_background_sounds_unavailable';

  /// User taps a background sound, including None; does not imply playback success. Parameters: sound_id, sound_title.
  static const String backgroundSoundSelected = 'background_sound_selected';

  /// User retries a failed background sound. Parameters: sound_id, sound_title.
  static const String backgroundSoundRetryTapped =
      'background_sound_retry_tapped';

  /// User finishes a background volume slider gesture. Parameter: volume (0–100).
  static const String backgroundSoundVolumeChanged =
      'background_sound_volume_changed';

  // Native shop (Fourthwall Storefront API). `source` says where the user
  // came from: home_header, home_card, settings, deeplink, shop_grid,
  // bag_add_on.

  /// Shop grid opened. Params: source.
  static const String shopViewed = 'shop_viewed';

  /// Native product page opened. Params: product_slug, source, and — when the
  /// caller already had the product (grid, Home tile, bag add-on) —
  /// product_name, value (lowest variant price) and currency.
  static const String shopProductViewed = 'shop_product_viewed';

  /// "Add to bag" tapped on a product page. Params: product_slug,
  /// variant_id, quantity, value, currency.
  static const String shopAddToBag = 'shop_add_to_bag';

  /// "Checkout" tapped in the bag; opens Fourthwall's hosted checkout.
  /// Params: line_items (lines), quantity (units), value, currency.
  static const String shopCheckoutStarted = 'shop_checkout_started';

  /// The bag sheet opened. Without it "added but never opened the bag" was
  /// indistinguishable from "opened the bag and left".
  /// Params: source (where the bag button was tapped: shop_grid, product_page,
  /// home_card), line_items (lines), quantity (units), value, currency.
  static const String shopBagViewed = 'shop_bag_viewed';

  /// A line was taken out of the bag (minus at quantity 1).
  /// Params: product_slug, variant_id, quantity (units removed).
  static const String shopBagItemRemoved = 'shop_bag_item_removed';

  /// A bag line's quantity was changed with the stepper, not removed.
  /// Params: product_slug, variant_id, from, to.
  static const String shopBagQuantityChanged = 'shop_bag_quantity_changed';

  /// The bag's "we sent you to checkout" card rendered — the user is back in
  /// the app after a checkout trip. Fires once per time the bag is opened in
  /// that state, so it can repeat until the bag is cleared. Hosted checkout
  /// gives no completion signal; this and [shopBagCleared] are the proxy.
  /// Params: line_items, quantity, value, currency.
  static const String shopCheckoutReturned = 'shop_checkout_returned';

  /// The bag was emptied in one go. Params: reason ('checkout_return'),
  /// line_items, quantity, value, currency.
  static const String shopBagCleared = 'shop_bag_cleared';

  /// A shop screen showed its load-failure view (an impression that could never
  /// convert). Params: surface ('grid' | 'product'), error_kind (same labels as
  /// the donation card), product_slug on the product surface.
  static const String shopLoadFailed = 'shop_load_failed';

  /// A collection chip was tapped on the shop grid (not the one already
  /// selected). Params: collection (slug).
  static const String shopCollectionSelected = 'shop_collection_selected';

  static const String sourceHomeHeader = 'home_header';
  static const String sourceProductPage = 'product_page';
  static const String sourceHomeCard = 'home_card';
  static const String sourceShopGrid = 'shop_grid';
  static const String sourceBagAddOn = 'bag_add_on';

  // Retired events. Nothing in this codebase sends these any more, but they
  // still arrive in BigQuery from older installed builds, so they are listed
  // here (not as constants) to explain them when they turn up in a query.
  //
  // - onboarding_attribution_answered, onboarding_intent_answered: questions
  //   removed from onboarding 2026-05-18 (a1f254fc).
  // - your_path_explainer_shown / _dismissed: Your Path strip, removed
  //   2026-09-16 (7a2cd300). "shown" re-fired on every Home build for anyone
  //   who never tapped "Got it", so it was never a reach metric.
  // - media_permission_banner_shown: 2606.x builds only.
  // - screen_view_with_params: 26.4.x-26.5.x builds only.
  // - audio_started, fcmSave, connectivity_error, user_initialization_*:
  //   3.x builds only.
  // - token_backup_storage_attempt (and result='success'): no longer sent
  //   since Sep 2026; see [tokenBackupStorageResult].
}
