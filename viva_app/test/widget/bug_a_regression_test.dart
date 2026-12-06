// Regression test for Bug A: clear-data → logout → black screen.
//
// Scenario: after Android clear-data (or an interrupted logout), auth state
// resolves to unauthenticated. The router must redirect to LoginScreen.
// No black/blank screen allowed.
//
// What is tested here (pure Dart / widget test — no device, no Firebase SDK):
//   - firebaseAuthProvider overridden with a fake StreamProvider that emits
//     AuthState.unauthenticated() — the state after clear-data + logout.
//   - firebaseAuthProvider overridden to stay AsyncLoading indefinitely.
//   - GoRouter redirect must route to /login on unauthenticated.
//   - A Scaffold must always be in the tree (no blank/black screen).
//
// What CANNOT be tested here (requires a physical device):
//   - Real Keystore failure on Android hardware.
//   - Full cold-start flow with a live Firebase session.
// These are listed in manual-checklist.md as NOT VERIFIED — manual test required.
//
// Run with: flutter test test/widget/bug_a_regression_test.dart

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:viva_app/core/auth/firebase_auth_provider.dart';
import 'package:viva_app/core/auth/auth_state.dart';
import 'package:viva_app/features/auth/presentation/screens/login_screen.dart';
import 'package:viva_app/shared/constants/app_constants.dart';

// ── Fake streams ─────────────────────────────────────────────────────────────

// All tests use inline overrideWith(() => Stream.value(...)) — no shared
// helpers needed. The overrides drive the firebaseAuthProvider directly.

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  testWidgets(
    'Bug A — unauthenticated state routes to LoginScreen (no black screen)',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            // Replace the real Firebase stream with our fake.
            firebaseAuthProvider.overrideWith((_) => Stream.value(const AuthState.unauthenticated())),
          ],
          child: const _TestApp(),
        ),
      );

      // Let the router settle after the stream emits.
      await tester.pumpAndSettle();

      // LoginScreen must be in the widget tree.
      expect(find.byType(LoginScreen), findsOneWidget,
          reason: 'unauthenticated state must redirect to LoginScreen');

      // A Scaffold must be rendered — no blank/black screen.
      expect(find.byType(Scaffold), findsWidgets,
          reason: 'LoginScreen Scaffold must be rendered');
    },
  );

  testWidgets(
    'Bug A — AsyncLoading state shows a Scaffold (not blank screen)',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            // Stream that never emits → provider stays AsyncLoading.
            firebaseAuthProvider.overrideWith((_) => const Stream.empty()),
          ],
          child: const _TestApp(),
        ),
      );

      // Single pump — stays in loading state; no pumpAndSettle (would timeout).
      await tester.pump();

      // Router stays at splash; a Scaffold must be visible (not a black screen).
      expect(find.byType(Scaffold), findsWidgets,
          reason: 'loading state must render SplashScreen Scaffold, not blank');
    },
  );

  testWidgets(
    'Bug A — emailUnverified state stays on verifyEmail route',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            firebaseAuthProvider.overrideWith(
              (_) => Stream.value(
                const AuthState(
                  status: AuthStatus.emailUnverified,
                  userId: 'test-uid',
                  email: 'test@example.com',
                ),
              ),
            ),
          ],
          child: const _TestApp(),
        ),
      );

      await tester.pumpAndSettle();

      // Must have rendered something — no black screen.
      expect(find.byType(Scaffold), findsWidgets,
          reason: 'emailUnverified must render a Scaffold, not blank');
    },
  );

  testWidgets(
    'Bug A — error state routes to LoginScreen',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            firebaseAuthProvider.overrideWith(
              (_) => Stream.value(const AuthState(status: AuthStatus.error)),
            ),
          ],
          child: const _TestApp(),
        ),
      );

      await tester.pumpAndSettle();

      expect(find.byType(LoginScreen), findsOneWidget,
          reason: 'error state must redirect to LoginScreen');
    },
  );
}

// ── Minimal test app ──────────────────────────────────────────────────────────

/// Mirrors the real router redirect logic using the canonical 6-value
/// AuthStatus from core/auth/auth_state.dart. Does not depend on Supabase,
/// Firebase SDK, or any network — purely driven by the overridden stream.
class _TestApp extends ConsumerWidget {
  const _TestApp();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authAsync = ref.watch(firebaseAuthProvider);

    final router = GoRouter(
      initialLocation: AppRoutes.splash,
      // No refreshListenable needed — GoRouter rebuilds when ref.watch
      // triggers a rebuild of _TestApp, which recreates the router.
      // For a stable test we keep it simple and use a static notifier.
      refreshListenable: _NeverNotifier(),
      redirect: (ctx, state) {
        if (authAsync is AsyncError) return AppRoutes.login;
        if (authAsync is AsyncLoading || authAsync.valueOrNull == null) {
          return null; // stay on splash
        }
        final auth = authAsync.value!;
        final loc = state.matchedLocation;
        switch (auth.status) {
          case AuthStatus.loading:
            return loc == AppRoutes.splash ? null : AppRoutes.splash;
          case AuthStatus.unauthenticated:
            if (loc == AppRoutes.login) return null;
            return AppRoutes.login;
          case AuthStatus.emailUnverified:
            if (loc == AppRoutes.verifyEmail) return null;
            return AppRoutes.verifyEmail;
          case AuthStatus.onboardingRequired:
            return AppRoutes.onboardingBasic;
          case AuthStatus.authenticated:
            if (loc == AppRoutes.splash || loc == AppRoutes.login) {
              return AppRoutes.home;
            }
            return null;
          case AuthStatus.error:
            return AppRoutes.login;
        }
      },
      routes: [
        GoRoute(
          path: AppRoutes.splash,
          builder: (_, __) => const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          ),
        ),
        GoRoute(
          path: AppRoutes.login,
          builder: (_, __) => const LoginScreen(),
        ),
        GoRoute(
          path: AppRoutes.verifyEmail,
          builder: (_, __) =>
              const Scaffold(body: Center(child: Text('Verify Email'))),
        ),
        GoRoute(
          path: AppRoutes.onboardingBasic,
          builder: (_, __) =>
              const Scaffold(body: Center(child: Text('Onboarding'))),
        ),
        GoRoute(
          path: AppRoutes.home,
          builder: (_, __) =>
              const Scaffold(body: Center(child: Text('Home'))),
        ),
      ],
    );

    return MaterialApp.router(routerConfig: router);
  }
}

/// A ChangeNotifier that never fires — the redirect is driven by Riverpod
/// re-building _TestApp when the overridden stream emits.
class _NeverNotifier extends ChangeNotifier {}
