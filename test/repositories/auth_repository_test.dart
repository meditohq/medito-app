import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:medito/constants/constants.dart' hide AuthTokens;
import 'package:medito/exceptions/app_error.dart';
import 'package:medito/models/auth/auth_tokens.dart';
import 'package:medito/providers/donation/supporter_appeal_experiment.dart';
import 'package:medito/models/me/me_model.dart';
import 'package:medito/repositories/auth/auth_repository.dart';
import 'package:medito/repositories/me/me_repository.dart';
import 'package:medito/services/analytics/crashlytics_service.dart';
import 'package:medito/services/network/auth_api_service.dart';
import 'package:medito/services/network/http_api_service.dart';
import 'package:medito/services/secure_storage_service.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

// Mock dependencies
class MockAuthApiService extends Mock implements AuthApiService {}

class MockSecureStorageService extends Mock implements SecureStorageService {}

class MockHttpApiService extends Mock implements HttpApiService {}

class MockSharedPreferences extends Mock implements SharedPreferences {}

class MockUuid extends Mock implements Uuid {}

class MockMeRepository extends Mock implements MeRepository {}

class MockCrashlyticsService extends Mock implements CrashlyticsService {}

void main() {
  late AuthRepositoryImpl authRepository;
  late MockAuthApiService mockAuthApiService;
  late MockHttpApiService mockHttpApiService;
  late MockSecureStorageService mockSecureStorageService;
  late MockSharedPreferences mockPreferences;
  late MockUuid mockUuid;
  late MockCrashlyticsService mockCrashlyticsService;

  setUp(() {
    mockAuthApiService = MockAuthApiService();
    mockHttpApiService = MockHttpApiService();
    mockSecureStorageService = MockSecureStorageService();
    mockPreferences = MockSharedPreferences();
    mockUuid = MockUuid();
    mockCrashlyticsService = MockCrashlyticsService();

    // Mock getUserEmail to return null by default
    when(
      () => mockSecureStorageService.getUserEmail(),
    ).thenAnswer((_) async => null);

    authRepository = AuthRepositoryImpl(
      authService: mockAuthApiService,
      httpApiService: mockHttpApiService,
      secureStorage: mockSecureStorageService,
      preferences: mockPreferences,
      uuid: mockUuid,
      crashlyticsService: mockCrashlyticsService,
    );

    // Register fallback values for mocktail
    registerFallbackValue(Uri.parse('http://example.com'));
    registerFallbackValue(<String, String>{});

    when(() => mockUuid.v4()).thenReturn('test-uuid-value-1234');
    when(() => mockHttpApiService.clearLocalAuth()).thenAnswer((_) async {});
    when(() => mockPreferences.remove(any())).thenAnswer((_) async => true);
  });

  group('AuthRepositoryImpl', () {
    const clientId = 'test-client-id';
    const email = 'test@example.com';
    const refreshToken = 'test-refresh-token';

    test(
      'signInAnonymously calls API service and stores tokens on success',
      () async {
        // Setup
        final tokens = AuthTokens(
          accessToken: 'test-access',
          refreshToken: 'test-refresh',
          expiresIn: 900,
          clientId: clientId,
        );
        when(
          () => mockPreferences.getString(SharedPreferenceConstants.userId),
        ).thenReturn(clientId);
        when(
          () => mockAuthApiService.signIn(clientId: clientId),
        ).thenAnswer((_) async => tokens);
        when(
          () => mockHttpApiService.setAuthHeader(any()),
        ).thenAnswer((_) async {});
        when(
          () => mockPreferences.setString(any(), any()),
        ).thenAnswer((_) async => true);
        when(
          () => mockPreferences.setBool(any(), any()),
        ).thenAnswer((_) async => true);

        // Action
        await authRepository.signInAnonymously();

        // Verify
        verify(() => mockAuthApiService.signIn(clientId: clientId)).called(1);
        verify(
          () => mockHttpApiService.setAuthHeader(tokens.accessToken),
        ).called(1);
        verify(
          () => mockPreferences.setString(
            SharedPreferenceConstants.userId,
            tokens.clientId,
          ),
        ).called(1);
        verify(
          () => mockPreferences.setBool(
            SharedPreferenceConstants.isLoggedIn,
            true,
          ),
        ).called(1);
      },
    );

    test(
      'signInAnonymously rethrows EmailExistsError and keeps the client ID',
      () async {
        // Setup
        when(
          () => mockPreferences.getString(SharedPreferenceConstants.userId),
        ).thenReturn(clientId);
        when(
          () => mockAuthApiService.signIn(clientId: clientId),
        ).thenThrow(const EmailExistsError(email: email));
        when(
          () => mockPreferences.setString(any(), any()),
        ).thenAnswer((_) async => true);

        // Action + Assert
        await expectLater(
          authRepository.signInAnonymously(),
          throwsA(isA<EmailExistsError>()),
        );

        // Only the original client ID was tried; nothing was minted or stored
        verify(() => mockAuthApiService.signIn(clientId: clientId)).called(1);
        verifyNever(
          () => mockPreferences.setString(
            SharedPreferenceConstants.userId,
            any(),
          ),
        );
      },
    );

    test(
      'signInAnonymously rethrows other failures and does not mark the user '
      'logged in',
      () async {
        // Setup
        when(
          () => mockPreferences.getString(SharedPreferenceConstants.userId),
        ).thenReturn(clientId);
        when(
          () => mockAuthApiService.signIn(clientId: clientId),
        ).thenThrow(const TimeoutError());

        // Action + Assert
        await expectLater(
          authRepository.signInAnonymously(),
          throwsA(isA<TimeoutError>()),
        );

        // The splash must see the real failure; a swallowed one let startup
        // continue without a session and misreport the failure downstream.
        verifyNever(
          () => mockPreferences.setBool(
            SharedPreferenceConstants.isLoggedIn,
            true,
          ),
        );
      },
    );

    test(
      'requestOtp rethrows EmailMismatchError and keeps the client ID',
      () async {
        // Setup
        when(
          () => mockPreferences.getString(SharedPreferenceConstants.userId),
        ).thenReturn(clientId);
        when(
          () => mockAuthApiService.requestOtp(email, clientId),
        ).thenThrow(const EmailMismatchError());
        when(
          () => mockPreferences.setString(any(), any()),
        ).thenAnswer((_) async => true);

        // Action + Assert
        await expectLater(
          authRepository.requestOtp(email),
          throwsA(isA<EmailMismatchError>()),
        );
        verify(() => mockAuthApiService.requestOtp(email, clientId)).called(1);
        verifyNever(
          () => mockPreferences.setString(
            SharedPreferenceConstants.userId,
            any(),
          ),
        );
      },
    );

    test(
      'requestOtp completes successfully when service call succeeds',
      () async {
        // Setup
        when(
          () => mockAuthApiService.requestOtp(any(), any()),
        ).thenAnswer((_) async {});
        when(
          () => mockPreferences.getString(SharedPreferenceConstants.userId),
        ).thenReturn(clientId);

        // Action & Assert
        await expectLater(authRepository.requestOtp(email), completes);
        verify(() => mockAuthApiService.requestOtp(email, clientId)).called(1);
      },
    );

    test(
      'requestOtp throws RateLimitError when service throws RateLimitException',
      () async {
        // Setup
        const retrySeconds = 59;
        const exceptionMessage = 'Please wait 59 seconds';
        final serviceException = RateLimitError(
          tryAfterSeconds: retrySeconds,
          message: exceptionMessage,
        );
        when(
          () => mockAuthApiService.requestOtp(email, clientId),
        ).thenThrow(serviceException);
        when(
          () => mockPreferences.getString(SharedPreferenceConstants.userId),
        ).thenReturn(clientId);

        // Action & Assert
        expect(
          authRepository.requestOtp(email),
          throwsA(
            isA<RateLimitError>()
                .having((e) => e.message, 'message', exceptionMessage)
                .having(
                  (e) => e.tryAfterSeconds,
                  'tryAfterSeconds',
                  retrySeconds,
                ),
          ),
        );
        verify(() => mockAuthApiService.requestOtp(email, clientId)).called(1);
      },
    );

    test('requestOtp rethrows other errors from service', () async {
      // Setup
      final otherError = Exception('Some unexpected service error');
      when(
        () => mockAuthApiService.requestOtp(email, clientId),
      ).thenThrow(otherError);
      when(
        () => mockPreferences.getString(SharedPreferenceConstants.userId),
      ).thenReturn(clientId);

      // Action & Assert
      expect(
        () => authRepository.requestOtp(email),
        throwsA(equals(otherError)),
      );
      verify(() => mockAuthApiService.requestOtp(email, clientId)).called(1);
    });

    test('verifyOtp calls API service and stores tokens', () async {
      // Setup
      const otp = '123456';
      final tokens = AuthTokens(
        accessToken: 'test-access',
        refreshToken: 'test-refresh',
        expiresIn: 900,
        clientId: clientId,
        email: email,
      );

      when(
        () => mockAuthApiService.signIn(
          email: email,
          otp: otp,
          clientId: any(named: 'clientId'),
        ),
      ).thenAnswer((_) async => tokens);
      when(
        () => mockHttpApiService.setAuthHeader(any()),
      ).thenAnswer((_) async {});
      when(
        () => mockPreferences.getString(SharedPreferenceConstants.userId),
      ).thenReturn(clientId);
      when(
        () => mockPreferences.setString(any(), any()),
      ).thenAnswer((_) async => true);
      when(
        () => mockPreferences.setBool(any(), any()),
      ).thenAnswer((_) async => true);
      when(
        () => mockSecureStorageService.storeUserEmail(any()),
      ).thenAnswer((_) async {});

      // Action
      final result = await authRepository.verifyOtp(email, otp);

      // Verify
      expect(result, isTrue);
      verify(
        () => mockAuthApiService.signIn(
          email: email,
          otp: otp,
          clientId: clientId,
        ),
      ).called(1);
      verify(
        () => mockHttpApiService.setAuthHeader(tokens.accessToken),
      ).called(1);
      verify(
        () => mockPreferences.setString(
          SharedPreferenceConstants.userId,
          tokens.clientId,
        ),
      ).called(1);
      verify(
        () =>
            mockPreferences.setBool(SharedPreferenceConstants.isLoggedIn, true),
      ).called(1);
      verify(() => mockSecureStorageService.storeUserEmail(email)).called(1);
    });

    void stubSignOutState() {
      when(
        () => mockSecureStorageService.clearRefreshToken(),
      ).thenAnswer((_) async {});
      when(
        () => mockSecureStorageService.clearUserEmail(),
      ).thenAnswer((_) async {});
      when(
        () => mockPreferences.setBool(any(), any()),
      ).thenAnswer((_) async => true);
      when(() => mockHttpApiService.signOut(any())).thenAnswer((_) async {});
    }

    test('signOut clears local state, then ends the server session', () async {
      stubSignOutState();
      when(() => mockHttpApiService.accessToken).thenReturn('access-123');

      final result = await authRepository.signOut();

      expect(result, isTrue);
      verify(
        () => mockPreferences.remove(SupporterAppealExperiment.assignmentKey),
      ).called(1);
      verify(
        () => mockPreferences.remove(SupporterAppealExperiment.pendingOpenKey),
      ).called(1);
      verify(() => mockSecureStorageService.clearRefreshToken()).called(1);
      verify(() => mockSecureStorageService.clearUserEmail()).called(1);
      verify(
        () => mockPreferences.setBool(
          SharedPreferenceConstants.isLoggedIn,
          false,
        ),
      ).called(1);
      // The token is read before the reset clears the header, and the server
      // call carries it explicitly.
      verifyInOrder([
        () => mockHttpApiService.accessToken,
        () => mockHttpApiService.clearLocalAuth(),
        () => mockHttpApiService.signOut('access-123'),
      ]);
    });

    test('signOut skips the server call without an access token', () async {
      stubSignOutState();
      when(() => mockHttpApiService.accessToken).thenReturn(null);

      await authRepository.signOut();

      verify(() => mockHttpApiService.clearLocalAuth()).called(1);
      verifyNever(() => mockHttpApiService.signOut(any()));
    });

    test('a failing server sign out does not fail sign out', () async {
      stubSignOutState();
      when(() => mockHttpApiService.accessToken).thenReturn('access-123');
      when(
        () => mockHttpApiService.signOut(any()),
      ).thenAnswer((_) async => throw const SocketException('offline'));

      expect(await authRepository.signOut(), isTrue);
      await pumpEventQueue();
    });

    test('initiateUser creates client ID with expected format', () async {
      // Setup
      final dateStr = DateFormat('yyyyMMdd').format(DateTime.now());
      when(() => mockUuid.v6()).thenReturn('test-uuid-value-123');
      when(
        () => mockPreferences.getString(SharedPreferenceConstants.userId),
      ).thenReturn(null);
      when(
        () => mockPreferences.setString(any(), any()),
      ).thenAnswer((_) async => true);

      // Action
      await authRepository.initializeUser();

      // Verify
      final verifyPattern = verify(
        () => mockPreferences.setString(
          SharedPreferenceConstants.userId,
          captureAny(),
        ),
      );
      final capturedId = verifyPattern.captured.first as String;
      expect(capturedId, contains(dateStr));
      expect(capturedId, contains('test'));
    });

    test(
      'getToken refreshes token when internal token is null but refresh token exists',
      () async {
        // Setup: Assume internal token is null (initial state or after logout)
        // No need to call setTokensForTest(null) explicitly

        final newTokens = AuthTokens(
          accessToken: 'new-access',
          refreshToken: refreshToken,
          expiresIn: 900,
          clientId: clientId,
        );

        when(
          () => mockSecureStorageService.getRefreshToken(),
        ).thenAnswer((_) async => refreshToken);
        when(
          () => mockSecureStorageService.getUserEmail(),
        ).thenAnswer((_) async => null); // Explicitly mock here too
        when(
          () => mockAuthApiService.refreshToken(refreshToken),
        ).thenAnswer((_) async => newTokens);
        when(
          () => mockHttpApiService.setAuthHeader(any()),
        ).thenAnswer((_) async {});

        // Action
        final result = await authRepository.getToken();

        // Verify
        expect(result, equals(newTokens.accessToken));
        verify(() => mockSecureStorageService.getRefreshToken()).called(1);
        verify(() => mockSecureStorageService.getUserEmail()).called(1);
        verify(() => mockAuthApiService.refreshToken(refreshToken)).called(1);
        verify(
          () => mockHttpApiService.setAuthHeader(newTokens.accessToken),
        ).called(1);
      },
    );

    test(
      'getToken throws UnauthorizedError if no internal token and no refresh token',
      () async {
        // Setup: Assume internal token is null
        // No need to call setTokensForTest(null) explicitly
        when(
          () => mockSecureStorageService.getRefreshToken(),
        ).thenAnswer((_) async => null);

        // Action & Assert
        expect(
          () => authRepository.getToken(),
          throwsA(isA<UnauthorizedError>()),
        );

        // Verify
        verify(() => mockSecureStorageService.getRefreshToken()).called(1);
        verifyNever(() => mockAuthApiService.refreshToken(any()));
      },
    );

    test(
      'initializeUser when logged in with refresh token does not refresh immediately',
      () async {
        // Setup
        when(
          () => mockPreferences.getString(SharedPreferenceConstants.userId),
        ).thenReturn(clientId);
        when(
          () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
        ).thenReturn(true);
        when(
          () => mockSecureStorageService.getRefreshToken(),
        ).thenAnswer((_) async => refreshToken);
        when(
          () => mockSecureStorageService.getUserEmail(),
        ).thenAnswer((_) async => email);

        // Action
        await authRepository.initializeUser();

        // Verify
        expect(authRepository.currentUser, isNotNull);
        expect(authRepository.currentUser?.id, clientId);
        expect(authRepository.currentUser?.email, email);
        verifyNever(() => mockAuthApiService.refreshToken(any()));
        verifyNever(() => mockHttpApiService.setAuthHeader(any()));
      },
    );

    group('isLoggedIn method tests', () {
      test('isLoggedIn returns true when preference is set to true', () async {
        // Setup
        when(
          () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
        ).thenReturn(true);

        // Action
        final result = await authRepository.isLoggedIn();

        // Verify
        expect(result, isTrue);
        verify(
          () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
        ).called(1);
      });

      test(
        'isLoggedIn returns false when preference is set to false',
        () async {
          // Setup
          when(
            () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
          ).thenReturn(false);

          // Action
          final result = await authRepository.isLoggedIn();

          // Verify
          expect(result, isFalse);
          verify(
            () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
          ).called(1);
        },
      );

      test('isLoggedIn returns false when preference is not set', () async {
        // Setup
        when(
          () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
        ).thenReturn(null);

        // Action
        final result = await authRepository.isLoggedIn();

        // Verify
        expect(result, isFalse);
        verify(
          () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
        ).called(1);
      });
    });

    group('getToken retry mechanism tests', () {
      const accessToken = 'new-access-token';

      test('getToken retries on temporary network errors', () async {
        // Setup
        when(
          () => mockSecureStorageService.getRefreshToken(),
        ).thenAnswer((_) async => refreshToken);
        when(
          () => mockSecureStorageService.getUserEmail(),
        ).thenAnswer((_) async => null);

        // Setup the first two calls to fail with network error, third one succeeds
        var callCount = 0;
        when(() => mockAuthApiService.refreshToken(refreshToken)).thenAnswer((
          _,
        ) async {
          callCount++;
          if (callCount < 3) {
            // First two calls fail with network error
            throw const NetworkConnectionError();
          } else {
            // Third call succeeds
            return AuthTokens(
              accessToken: accessToken,
              refreshToken: refreshToken,
              expiresIn: 900,
              clientId: 'test-client-id',
            );
          }
        });

        when(
          () => mockHttpApiService.setAuthHeader(any()),
        ).thenAnswer((_) async {});

        // Action
        final result = await authRepository.getToken();

        // Verify
        expect(result, equals(accessToken));
        verify(() => mockAuthApiService.refreshToken(refreshToken)).called(3);
        verify(() => mockHttpApiService.setAuthHeader(accessToken)).called(1);
      });

      test('getToken retries on timeout errors', () async {
        // Setup
        when(
          () => mockSecureStorageService.getRefreshToken(),
        ).thenAnswer((_) async => refreshToken);
        when(
          () => mockSecureStorageService.getUserEmail(),
        ).thenAnswer((_) async => null);

        // Setup the first call to fail with timeout, second one succeeds
        var callCount = 0;
        when(() => mockAuthApiService.refreshToken(refreshToken)).thenAnswer((
          _,
        ) async {
          callCount++;
          if (callCount < 2) {
            // First call fails with timeout
            throw const TimeoutError();
          } else {
            // Second call succeeds
            return AuthTokens(
              accessToken: accessToken,
              refreshToken: refreshToken,
              expiresIn: 900,
              clientId: 'test-client-id',
            );
          }
        });

        when(
          () => mockHttpApiService.setAuthHeader(any()),
        ).thenAnswer((_) async {});

        // Action
        final result = await authRepository.getToken();

        // Verify
        expect(result, equals(accessToken));
        verify(() => mockAuthApiService.refreshToken(refreshToken)).called(2);
        verify(() => mockHttpApiService.setAuthHeader(accessToken)).called(1);
      });

      test('getToken retries on server errors', () async {
        // Setup
        when(
          () => mockSecureStorageService.getRefreshToken(),
        ).thenAnswer((_) async => refreshToken);
        when(
          () => mockSecureStorageService.getUserEmail(),
        ).thenAnswer((_) async => null);

        // Setup the first call to fail with server error, second one succeeds
        var callCount = 0;
        when(() => mockAuthApiService.refreshToken(refreshToken)).thenAnswer((
          _,
        ) async {
          callCount++;
          if (callCount < 2) {
            // First call fails with server error
            throw const ServerError();
          } else {
            // Second call succeeds
            return AuthTokens(
              accessToken: accessToken,
              refreshToken: refreshToken,
              expiresIn: 900,
              clientId: 'test-client-id',
            );
          }
        });

        when(
          () => mockHttpApiService.setAuthHeader(any()),
        ).thenAnswer((_) async {});

        // Action
        final result = await authRepository.getToken();

        // Verify
        expect(result, equals(accessToken));
        verify(() => mockAuthApiService.refreshToken(refreshToken)).called(2);
        verify(() => mockHttpApiService.setAuthHeader(accessToken)).called(1);
      });

      test('getToken does not retry on RefreshTokenError', () async {
        // Setup
        when(
          () => mockSecureStorageService.getRefreshToken(),
        ).thenAnswer((_) async => refreshToken);
        when(
          () => mockSecureStorageService.getUserEmail(),
        ).thenAnswer((_) async => null);
        when(
          () => mockSecureStorageService.clearRefreshToken(),
        ).thenAnswer((_) async {});
        when(
          () => mockSecureStorageService.clearUserEmail(),
        ).thenAnswer((_) async {});
        when(
          () => mockHttpApiService.clearAuthHeader(),
        ).thenAnswer((_) async {});
        when(
          () => mockPreferences.setBool(any(), any()),
        ).thenAnswer((_) async => true);

        when(
          () => mockAuthApiService.refreshToken(refreshToken),
        ).thenThrow(const RefreshTokenError());

        // Action & Assert
        expect(
          () => authRepository.getToken(),
          throwsA(isA<RefreshTokenError>()),
        );

        // Wait for the async operations to complete
        await Future.delayed(Duration.zero);

        // Verify
        verify(() => mockAuthApiService.refreshToken(refreshToken)).called(1);
        // Same account signs back in: keep its campaign arm for attribution.
        verifyNever(
          () => mockPreferences.remove(SupporterAppealExperiment.assignmentKey),
        );
        verify(() => mockSecureStorageService.clearRefreshToken()).called(1);
        verify(() => mockSecureStorageService.clearUserEmail()).called(1);
        verify(() => mockHttpApiService.clearLocalAuth()).called(1);
        verify(
          () => mockPreferences.setBool(
            SharedPreferenceConstants.isLoggedIn,
            false,
          ),
        ).called(1);
      });

      test('getToken gives up after max retries', () async {
        // Setup
        when(
          () => mockSecureStorageService.getRefreshToken(),
        ).thenAnswer((_) async => refreshToken);
        when(
          () => mockSecureStorageService.getUserEmail(),
        ).thenAnswer((_) async => null);

        // Always fail with network error
        when(
          () => mockAuthApiService.refreshToken(refreshToken),
        ).thenThrow(const NetworkConnectionError());

        // Action & Assert
        await expectLater(
          authRepository.getToken(),
          throwsA(isA<NetworkConnectionError>()),
        );

        // Verify called 3 times (max retries)
        verify(() => mockAuthApiService.refreshToken(refreshToken)).called(3);
      });
    });
  });

  group('sign-out guards', () {
    const refreshToken = 'test-refresh-token';

    Future<void> Function() capturedSupplier() =>
        verify(
              () => mockHttpApiService.setTokenSupplier(captureAny()),
            ).captured.single
            as Future<void> Function();

    void stubSignOutStorage() {
      when(
        () => mockPreferences.setBool(any(), any()),
      ).thenAnswer((_) async => true);
      when(
        () => mockSecureStorageService.clearRefreshToken(),
      ).thenAnswer((_) async {});
      when(
        () => mockSecureStorageService.clearUserEmail(),
      ).thenAnswer((_) async {});
      when(() => mockAuthApiService.clearAuthTokens()).thenAnswer((_) async {});
    }

    test('the token supplier never refreshes for a signed-out user', () async {
      when(
        () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
      ).thenReturn(false);
      when(
        () => mockSecureStorageService.getRefreshToken(),
      ).thenAnswer((_) async => 'leftover-keychain-token');

      await capturedSupplier()();

      verifyNever(() => mockSecureStorageService.getRefreshToken());
      verifyNever(() => mockAuthApiService.refreshToken(any()));
      verifyNever(() => mockHttpApiService.setAuthHeader(any()));
    });

    test('the token supplier sets the header for a signed-in user', () async {
      when(
        () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
      ).thenReturn(true);
      when(
        () => mockSecureStorageService.getRefreshToken(),
      ).thenAnswer((_) async => refreshToken);
      when(() => mockAuthApiService.refreshToken(refreshToken)).thenAnswer(
        (_) async => AuthTokens(
          accessToken: 'fresh',
          refreshToken: refreshToken,
          expiresIn: 7200,
          clientId: 'client',
        ),
      );

      await capturedSupplier()();

      verify(
        () => mockHttpApiService.setAuthHeader('fresh'),
      ).called(greaterThan(0));
    });

    test('a refresh that finishes after signOutLocally is dropped', () async {
      stubSignOutStorage();
      when(
        () => mockSecureStorageService.getRefreshToken(),
      ).thenAnswer((_) async => refreshToken);
      final pending = Completer<AuthTokens>();
      when(
        () => mockAuthApiService.refreshToken(refreshToken),
      ).thenAnswer((_) => pending.future);

      final token = authRepository.getToken();
      await pumpEventQueue();
      await authRepository.signOutLocally();
      pending.complete(
        AuthTokens(
          accessToken: 'deleted-account-access',
          refreshToken: refreshToken,
          expiresIn: 7200,
          clientId: 'deleted-client',
          email: 'gone@example.com',
        ),
      );

      await expectLater(token, throwsA(isA<UnauthorizedError>()));
      verifyNever(() => mockHttpApiService.setAuthHeader(any()));
      verifyNever(() => mockSecureStorageService.storeUserEmail(any()));
      verify(() => mockHttpApiService.clearLocalAuth()).called(1);
      // Account deletion: the deleted account's campaign arm goes with it.
      verify(
        () => mockPreferences.remove(SupporterAppealExperiment.assignmentKey),
      ).called(1);
    });
  });

  group('Email Migration Tests', () {
    test('skips migration for anonymous user', () async {
      when(
        () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
      ).thenReturn(false);

      await authRepository.migrateEmailToStorage();

      verifyNever(() => mockSecureStorageService.storeUserEmail(any()));
    });

    test('migrates email from current state if available', () async {
      const email = 'test@example.com';
      final mockUser = User(id: 'test-id', email: email);
      when(
        () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
      ).thenReturn(true);
      when(
        () => mockSecureStorageService.getUserEmail(),
      ).thenAnswer((_) async => null);
      when(
        () => mockSecureStorageService.storeUserEmail(any()),
      ).thenAnswer((_) async {});

      authRepository.setCurrentUserForTesting(mockUser);
      await authRepository.migrateEmailToStorage();

      verify(() => mockSecureStorageService.storeUserEmail(email)).called(1);
    });

    test(
      'fetches and migrates email from /me endpoint when upgrading app',
      () async {
        const email = 'test@example.com';
        final mockUser = User(
          id: 'test-id',
          email: null,
        ); // No email in current state
        when(
          () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
        ).thenReturn(true);
        when(
          () => mockSecureStorageService.getUserEmail(),
        ).thenAnswer((_) async => null);
        when(
          () => mockSecureStorageService.storeUserEmail(any()),
        ).thenAnswer((_) async {});
        when(() => mockHttpApiService.getRequest(any())).thenAnswer(
          (_) async => MeModel(id: 'test-id', email: email).toJson(),
        );

        authRepository.setCurrentUserForTesting(mockUser);
        await authRepository.migrateEmailToStorage();

        verify(() => mockHttpApiService.getRequest(any())).called(1);
        verify(() => mockSecureStorageService.storeUserEmail(email)).called(1);
      },
    );

    test('handles /me endpoint returning no email', () async {
      final mockUser = User(id: 'test-id', email: null);
      when(
        () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
      ).thenReturn(true);
      when(
        () => mockSecureStorageService.getUserEmail(),
      ).thenAnswer((_) async => null);
      when(
        () => mockHttpApiService.getRequest(any()),
      ).thenAnswer((_) async => MeModel(id: 'test-id', email: null).toJson());

      authRepository.setCurrentUserForTesting(mockUser);
      await authRepository.migrateEmailToStorage();

      verify(() => mockHttpApiService.getRequest(any())).called(1);
      verifyNever(() => mockSecureStorageService.storeUserEmail(any()));
    });

    test('handles /me endpoint error gracefully', () async {
      final mockUser = User(id: 'test-id', email: null);
      when(
        () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
      ).thenReturn(true);
      when(
        () => mockSecureStorageService.getUserEmail(),
      ).thenAnswer((_) async => null);
      when(
        () => mockHttpApiService.getRequest(any()),
      ).thenThrow(Exception('Network error'));

      authRepository.setCurrentUserForTesting(mockUser);
      await authRepository.migrateEmailToStorage();

      verify(() => mockHttpApiService.getRequest(any())).called(1);
      verifyNever(() => mockSecureStorageService.storeUserEmail(any()));
    });

    test('does not store email if already in secure storage', () async {
      const email = 'test@example.com';
      final mockUser = User(id: 'test-id', email: null);
      when(
        () => mockPreferences.getBool(SharedPreferenceConstants.isLoggedIn),
      ).thenReturn(true);
      when(
        () => mockSecureStorageService.getUserEmail(),
      ).thenAnswer((_) async => email);

      authRepository.setCurrentUserForTesting(mockUser);
      await authRepository.migrateEmailToStorage();

      verifyNever(() => mockSecureStorageService.storeUserEmail(any()));
    });
  });
}
