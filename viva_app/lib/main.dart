import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/auth/logout_service.dart';
import 'core/storage/cache_service.dart';
import 'core/theme/app_theme.dart';
import 'core/router/app_router.dart';
import 'l10n/generated/app_localizations.dart';
import 'shared/constants/app_constants.dart';

import 'firebase_options.dart';
// Must be a top-level function (not a closure or instance method).
// Runs in a separate isolate — must NOT touch UI, Riverpod, or BuildContext.
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  // Firebase.initializeApp() is called automatically by the FlutterFire plugin
  // before this handler runs in the background isolate.
  debugPrint('[FCM] background message: ${message.messageId}');
}

/// Wire up the foreground FCM handler once Firebase is ready.
/// Called from main() after Firebase.initializeApp().
///
/// flutter_local_notifications is NOT added as a dependency — the simplest
/// correct approach for a push-notification MVP is to use the data payload
/// directly and show a SnackBar / in-app banner driven by a Riverpod stream.
/// That avoids the platform-channel boilerplate of flutter_local_notifications
/// while still surfacing messages when the app is open.
///
/// Pattern: expose a stream so any screen can listen without coupling to main().
final _fcmForegroundController = StreamController<RemoteMessage>.broadcast();

/// Stream of FCM messages received while the app is in the foreground.
/// Widgets can listen to this to show banners, badges, or update state.
Stream<RemoteMessage> get fcmForegroundMessages =>
    _fcmForegroundController.stream;

void _registerFcmForegroundHandler() {
  FirebaseMessaging.onMessage.listen((RemoteMessage message) {
    debugPrint(
      '[FCM] foreground message: ${message.messageId} '
      'title=${message.notification?.title}',
    );
    _fcmForegroundController.add(message);
  });
}

/// Handle notification taps when the app is opened from the background/terminated.
/// Routes to the relevant screen based on the notification data payload.
///
/// Data payload conventions (sent by backend):
///   type: 'interest_received'  → navigate to /interests
///   type: 'interest_accepted'  → navigate to /connections
///   type: 'profile_view'       → navigate to /profile/viewers
///   type: 'new_match'          → navigate to /home
///   (default: navigate to /notifications)
void _registerFcmTapHandler() {
  // App opened from a notification while in background.
  FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
    debugPrint('[FCM] notification tapped: ${message.messageId}');
    _routeFromFcmData(message.data);
  });

  // App launched from a terminated state via notification tap.
  FirebaseMessaging.instance.getInitialMessage().then((message) {
    if (message != null) {
      debugPrint('[FCM] initial message (cold start tap): ${message.messageId}');
      // Delay until the router is mounted.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _routeFromFcmData(message.data);
      });
    }
  });
}

void _routeFromFcmData(Map<String, dynamic> data) {
  final ctx = rootNavigatorKey.currentContext;
  if (ctx == null || !ctx.mounted) return;
  final type = data['type'] as String?;
  final route = switch (type) {
    'interest_received' => AppRoutes.interests,
    'interest_accepted' => AppRoutes.connections,
    'profile_view'      => AppRoutes.whoViewedMe,
    'new_match'         => AppRoutes.home,
    _                   => AppRoutes.notifications,
  };
  GoRouter.of(ctx).go(route);
}

// ── Locale provider ───────────────────────────────────────────────────────────
// Persisted in SharedPreferences so the choice survives restarts.
// The initial value is loaded synchronously at startup (see main()) to avoid
// a one-frame English flicker when the user has selected Hindi.

Locale _initialLocale = const Locale('en', 'IN');

final _localeProvider = StateNotifierProvider<_LocaleNotifier, Locale>((ref) {
  return _LocaleNotifier(_initialLocale);
});

class _LocaleNotifier extends StateNotifier<Locale> {
  static const _key = 'viva_locale';

  _LocaleNotifier(super.initial);

  Future<void> setLocale(Locale locale) async {
    state = locale;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, locale.languageCode);
  }
}

/// Call from any widget to switch the app language.
Future<void> setAppLocale(WidgetRef ref, Locale locale) =>
    ref.read(_localeProvider.notifier).setLocale(locale);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  // Register FCM background handler before runApp.
  FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

  // Register FCM foreground handler — surfaces messages while the app is open.
  _registerFcmForegroundHandler();

  // Register FCM tap handler — navigates to the relevant screen when
  // the user taps a notification from background or terminated state.
  _registerFcmTapHandler();

  // Catch Flutter framework errors → Crashlytics
  FlutterError.onError = FirebaseCrashlytics.instance.recordFlutterFatalError;

  // Catch async errors outside the Flutter framework → Crashlytics
  PlatformDispatcher.instance.onError = (error, stack) {
    FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
    return true;
  };

  // Initialise Supabase with Firebase ID token as the auth source
  // (Third-Party Auth — Supabase is used only as a database/storage client;
  // all authentication is handled by Firebase Auth).
  //
  // The `accessToken` callback is called by the Supabase client before every
  // authenticated request. It returns a fresh Firebase ID token (SDK-cached;
  // automatically refreshed ~5 min before expiry).
  //
  // IMPORTANT: Never call supabase.auth.* from Dart code — only the
  // `accessToken` callback bridges Firebase ↔ Supabase.
  await Supabase.initialize(
    url: AppConstants.supabaseUrl,
    publishableKey: AppConstants.supabaseAnonKey,
    accessToken: () async {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return null;
      try {
        return await user.getIdToken();
      } catch (_) {
        // Token fetch failed (offline, account deleted) — return null so
        // Supabase sends the request unauthenticated (backend returns 401).
        return null;
      }
    },
  );

  // Deep links for Firebase Auth (email verification, password reset) are
  // handled automatically by the firebase_auth SDK — no manual interception needed.

  try {
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
  } catch (_) {}

  // Load persisted locale before runApp so there is no English flicker.
  final prefs = await SharedPreferences.getInstance();
  final localeCode = prefs.getString('viva_locale');
  if (localeCode != null) _initialLocale = Locale(localeCode, 'IN');

  // Detect incomplete logout (app was terminated mid-logout).
  // Complete cleanup before showing any UI.
  final incompleteLogout = await LogoutService.hasIncompleteLogout();
  if (incompleteLogout) {
    debugPrint('[main] incomplete logout detected — completing cleanup');
    try {
      await CacheService.invalidateAll();
    } catch (_) {}
    // SecureStorage needs a Provider — do a best-effort cleanup without it.
    // The full cleanup happens when LogoutService runs inside the app.
    await FirebaseAuth.instance.signOut().catchError((_) {});
    // Clear the flag (it will be re-cleared by LogoutService but we clear now
    // so a crash loop can't permanently block startup).
    await prefs.remove('viva_logout_in_progress');
  }

  runApp(const ProviderScope(child: VivaApp()));
}

class VivaApp extends ConsumerWidget {
  const VivaApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final locale = ref.watch(_localeProvider);

    return MaterialApp.router(
      title: 'Viva',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      routerConfig: router,
      locale: locale,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
    );
  }
}
