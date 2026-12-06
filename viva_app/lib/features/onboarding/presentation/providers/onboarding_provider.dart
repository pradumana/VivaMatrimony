import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/api_client.dart';
import '../../../../core/storage/cache_service.dart';
import '../../../../core/storage/secure_storage.dart';

class OnboardingState {
  final bool isLoading;
  final String? error;

  const OnboardingState({
    this.isLoading = false,
    this.error,
  });

  OnboardingState copyWith({
    bool? isLoading,
    String? error,
    bool clearError = false,
  }) =>
      OnboardingState(
        isLoading: isLoading ?? this.isLoading,
        error: clearError ? null : (error ?? this.error),
      );
}

class OnboardingNotifier extends Notifier<OnboardingState> {
  @override
  OnboardingState build() => const OnboardingState();

  Future<bool> saveBasicInfo(Map<String, dynamic> data) =>
      _save(() async {
        final client = ref.read(apiClientProvider);
        await client.post('/profile', data: data);

        // Save location separately
        if (data['current_city'] != null || data['current_state'] != null) {
          await client.put('/profile/location', data: {
            'country': data['current_country'] ?? 'India',
            'state': data['current_state'],
            'district': data['current_district'],
            'city': data['current_city'],
          });
        }
      });

  Future<bool> saveBio(String aboutMe) => _save(() async {
        final client = ref.read(apiClientProvider);
        await client.put('/profile', data: {'about_me': aboutMe});
      });

  Future<bool> saveEducation(Map<String, dynamic> data) => _save(() async {
        final client = ref.read(apiClientProvider);
        await client.put('/profile/education', data: data);
      });

  Future<bool> saveEmployment(Map<String, dynamic> data) => _save(() async {
        final client = ref.read(apiClientProvider);
        await client.put('/profile/employment', data: data);
      });

  Future<bool> saveFamily(Map<String, dynamic> data) => _save(() async {
        final client = ref.read(apiClientProvider);
        await client.put('/profile/family', data: data);
      });

  Future<bool> saveLifestyle(Map<String, dynamic> data) => _save(() async {
        final client = ref.read(apiClientProvider);
        await client.put('/profile/lifestyle', data: data);
      });

  Future<bool> saveNativePlace(Map<String, dynamic> data) => _save(() async {
        final client = ref.read(apiClientProvider);
        await client.put('/profile/native-place', data: data);
      });

  Future<bool> saveCurrentLocation(Map<String, dynamic> data) => _save(() async {
        final client = ref.read(apiClientProvider);
        await client.put('/profile/location', data: data);
      });

  Future<bool> savePreferences(Map<String, dynamic> data) async {
    final result = await _save(() async {
      final client = ref.read(apiClientProvider);
      await client.put('/preferences', data: data);
    });
    // Invalidate matches cache so home screen refetches with new preferences
    if (result) {
      try {
        await CacheService.invalidate('matches_home');
      } catch (_) {
        // Cache invalidation failure is non-critical; preferences are saved
      }
    }
    return result;
  }

  Future<bool> completeOnboarding() => _save(() async {
        final client = ref.read(apiClientProvider);
        await client.post('/profile/complete-onboarding');
        // Note: local auth state is updated via markAuthenticatedAfterOnboarding()
        // AFTER navigation, to avoid the router redirecting /verification away.
      });

  /// Call this after navigating away from the onboarding flow so the router
  /// transitions to AuthStatus.authenticated.
  ///
  /// Two things must both happen:
  ///   1. Write the flag to SecureStorage (read by _mapUserToState on stream emit).
  ///   2. Force-reload the Firebase user so idTokenChanges() fires immediately.
  ///      Without the reload, the stream only emits again on the next token
  ///      refresh (~1 hour), leaving the router stuck at onboardingRequired.
  Future<void> markAuthenticatedAfterOnboarding() async {
    await ref.read(secureStorageProvider).setOnboardingCompleted(true);
    // Force a stream emission so the router re-evaluates immediately.
    // user.reload() triggers idTokenChanges() → _mapUserToState reads the
    // updated SecureStorage flag → emits AuthStatus.authenticated.
    try {
      await FirebaseAuth.instance.currentUser?.reload();
    } catch (_) {
      // Non-fatal — the flag is written; the router will catch up on next
      // token refresh or app restart.
    }
  }

  Future<bool> _save(Future<void> Function() action) async {
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await action();
      state = state.copyWith(isLoading: false);
      return true;
    } on DioException catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: ApiException.fromDioError(e).message,
      );
      return false;
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: 'Failed to save. Please try again.',
      );
      return false;
    }
  }
}

final onboardingProvider =
    NotifierProvider<OnboardingNotifier, OnboardingState>(
  OnboardingNotifier.new,
);
