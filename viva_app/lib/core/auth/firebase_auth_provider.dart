import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth_repository.dart';
import 'auth_state.dart';

export 'auth_state.dart';
export 'auth_error.dart';

// ── Repository provider ───────────────────────────────────────────────────────

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return FirebaseAuthRepository(ref);
});

// ── Auth state stream ─────────────────────────────────────────────────────────

/// Single source of truth for auth state, backed by Firebase's idTokenChanges()
/// stream.
///
/// StreamProvider emits AsyncValue<AuthState>:
///   AsyncLoading  — waiting for first emission (cold start)
///   AsyncData     — resolved state (loading, authenticated, emailUnverified, etc.)
///   AsyncError    — unexpected stream error (treated as unauthenticated by router)
final firebaseAuthProvider = StreamProvider<AuthState>((ref) {
  return ref.watch(authRepositoryProvider).authStateChanges();
});

// ── Convenience status selector ───────────────────────────────────────────────

/// Derives just the [AuthStatus] — avoids rebuilding the whole widget tree
/// when unrelated fields (memberId, email) change.
final firebaseAuthStatusProvider = Provider<AuthStatus>((ref) {
  return ref.watch(firebaseAuthProvider).valueOrNull?.status
      ?? AuthStatus.loading;
});

// ── User-provider reset ───────────────────────────────────────────────────────

/// Invalidates all user-specific Riverpod providers.
/// Called by [LogoutService] after [FirebaseAuth.signOut()] to ensure no
/// stale data is served after logout or an account switch.
///
/// Add new user-scoped providers here as the app grows.
void resetUserProviders(Ref ref) {
  // Provider invalidation is done directly inside LogoutService
  // (step 6) to avoid circular imports. This function exists as the
  // intended centralisation point — migrate call sites here as needed.
}
