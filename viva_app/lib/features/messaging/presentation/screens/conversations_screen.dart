import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:dio/dio.dart';

import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/error_view.dart';
import '../../../../shared/widgets/verified_badge.dart';

// ── Model ─────────────────────────────────────────────────────────────────────

class _Connection {
  final String interestId;
  final String userId;
  final String fullName;
  final int? age;
  final String? location;
  final String? photoUrl;
  final bool isVerified;
  final DateTime? acceptedAt;

  const _Connection({
    required this.interestId,
    required this.userId,
    required this.fullName,
    this.age,
    this.location,
    this.photoUrl,
    this.isVerified = false,
    this.acceptedAt,
  });

  factory _Connection.fromJson(Map<String, dynamic> j) => _Connection(
        interestId: j['interest_id'] as String,
        userId: j['user_id'] as String,
        fullName: j['full_name'] as String,
        age: j['age'] as int?,
        location: j['location'] as String?,
        photoUrl: j['primary_photo_url'] as String?,
        isVerified: j['is_verified'] as bool? ?? false,
        // /interests/mutual returns 'connected_at'; guard both key names so
        // this factory stays correct if the key ever changes back.
        acceptedAt: (j['connected_at'] ?? j['sent_at']) != null
            ? DateTime.tryParse((j['connected_at'] ?? j['sent_at']) as String)
            : null,
      );
}

// ── Provider ─────────────────────────────────────────────────────────────────

// Kept alive — connections list changes only after accept/withdraw actions.
final _connectionsProvider =
    FutureProvider<List<_Connection>>((ref) async {
  ref.keepAlive();
  // Single query via the dedicated mutual endpoint instead of fetching
  // /interests/sent + /interests/received and filtering client-side.
  final r = await ref.read(apiClientProvider).get('/interests/mutual');
  return (r.data['mutual'] as List)
      .map((e) => _Connection.fromJson(e as Map<String, dynamic>))
      .toList();
});

// ── Screen ────────────────────────────────────────────────────────────────────

class ConversationsScreen extends ConsumerWidget {
  const ConversationsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final async = ref.watch(_connectionsProvider);

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(title: Text(l.connections)),
      body: async.when(
        loading: () => const LoadingView(),
        error: (e, _) => ErrorView(
          message: e.toString(),
          onRetry: () => ref.invalidate(_connectionsProvider),
        ),
        data: (connections) => connections.isEmpty
            ? EmptyStateView(
                icon: Icons.people_outline_rounded,
                title: l.noConnectionsYet,
                subtitle: l.noConnectionsMessage,
              )
            : ListView.builder(
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: connections.length,
                itemBuilder: (context, i) =>
                    _ConnectionCard(connection: connections[i]),
              ),
      ),
    );
  }
}

// ── Card ─────────────────────────────────────────────────────────────────────

class _ConnectionCard extends ConsumerStatefulWidget {
  final _Connection connection;
  const _ConnectionCard({required this.connection});

  @override
  ConsumerState<_ConnectionCard> createState() =>
      _ConnectionCardState();
}

class _ConnectionCardState extends ConsumerState<_ConnectionCard> {
  bool _loadingWa = false;

  Future<void> _openWhatsApp() async {
    setState(() => _loadingWa = true);
    try {
      final client = ref.read(apiClientProvider);
      final r = await client.get(
          '/interests/${widget.connection.interestId}/whatsapp');
      final data = r.data as Map<String, dynamic>;
      final waUrl = data['whatsapp_url'] as String?;
      if (waUrl == null) {
        _showError('This member has not shared their WhatsApp number yet.');
        return;
      }
      final uri = Uri.parse(waUrl);
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else {
        _showError('Could not open WhatsApp. Is it installed?');
      }
    } on DioException catch (e) {
      _showError(ApiException.fromDioError(e).message);
    } finally {
      if (mounted) setState(() => _loadingWa = false);
    }
  }

  void _showError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: AppTheme.error,
        behavior: SnackBarBehavior.floating,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.connection;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        boxShadow: AppShadows.card,
      ),
      child: Row(
        children: [
          // Photo with verified dot
          GestureDetector(
            onTap: () => context.push('/profile/${c.userId}'),
            child: Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  child: SizedBox(
                    width: 58,
                    height: 70,
                    child: c.photoUrl != null
                        ? CachedNetworkImage(
                            imageUrl: c.photoUrl!,
                            fit: BoxFit.cover,
                            errorWidget: (_, __, ___) => _placeholder(),
                          )
                        : _placeholder(),
                  ),
                ),
                if (c.isVerified)
                  Positioned(
                    bottom: 0,
                    right: 0,
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        color: AppTheme.verifiedBadge,
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: Colors.white, width: 1.5),
                      ),
                      child: const Icon(Icons.check_rounded,
                          size: 10, color: Colors.white),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 14),

          // Info
          Expanded(
            child: GestureDetector(
              onTap: () => context.push('/profile/${c.userId}'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Flexible(
                      child: Text(
                        '${c.fullName}${c.age != null ? ", ${c.age}" : ""}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                          color: AppTheme.textPrimary,
                        ),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (c.isVerified) const VerifiedBadge(small: true),
                  ]),
                  if (c.location != null) ...[
                    const SizedBox(height: 3),
                    Row(children: [
                      const Icon(Icons.location_on_outlined,
                          size: 12, color: AppTheme.textSecondary),
                      const SizedBox(width: 3),
                      Flexible(
                        child: Text(c.location!,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                            ),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1),
                      ),
                    ]),
                  ],
                  const SizedBox(height: 6),
                  const Row(children: [
                    Icon(Icons.check_circle_outline_rounded,
                        size: 12, color: AppTheme.success),
                    SizedBox(width: 4),
                    Text(
                      'Mutually connected',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppTheme.success,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ]),
                ],
              ),
            ),
          ),

          // WhatsApp button
          const SizedBox(width: 10),
          _loadingWa
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppTheme.whatsAppGreen,
                  ),
                )
              : GestureDetector(
                  onTap: _openWhatsApp,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: AppTheme.whatsAppGreen,
                      borderRadius:
                          BorderRadius.circular(AppRadius.md),
                      boxShadow: [
                        BoxShadow(
                          color: AppTheme.whatsAppGreen
                              .withValues(alpha: 0.3),
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.chat_rounded,
                            size: 14, color: Colors.white),
                        SizedBox(width: 5),
                        Text(
                          'Chat',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
        ],
      ),
    );
  }

  Widget _placeholder() => Container(
        color: AppTheme.primaryContainer,
        child: const Icon(Icons.person_outline,
            color: AppTheme.primary, size: 28),
      );
}
