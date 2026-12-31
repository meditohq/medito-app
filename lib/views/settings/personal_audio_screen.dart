import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:medito/constants/theme/medito_text.dart';
import 'package:medito/l10n/app_localizations.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/providers/personal_audio/personal_audio_provider.dart';
import 'package:medito/providers/player/player_provider.dart';
import 'package:medito/services/analytics/firebase_analytics_service.dart';
import 'package:medito/utils/duration_extensions.dart';
import 'package:medito/utils/session_origin.dart';
import 'package:medito/views/home/widgets/header/home_header_widget.dart';
import 'package:medito/views/player/player_view.dart';
import 'package:medito/views/player/widgets/bottom_actions/single_back_action_bar.dart';
import 'package:medito/widgets/adaptive/adaptive_page_body.dart';
import 'package:medito/widgets/snackbar_widget.dart';

/// Dedicated screen under Settings for importing, playing, renaming, and
/// removing locally stored personal audio meditations.
class PersonalAudioScreen extends ConsumerStatefulWidget {
  const PersonalAudioScreen({super.key});

  @override
  ConsumerState<PersonalAudioScreen> createState() =>
      _PersonalAudioScreenState();
}

class _PersonalAudioScreenState extends ConsumerState<PersonalAudioScreen> {
  final _analytics = FirebaseAnalyticsService();
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_analytics.logScreenView(screenName: 'PersonalAudioScreen'));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final entriesAsync = ref.watch(personalAudioProvider);
    final entries = entriesAsync.value ?? const <PersonalAudioEntry>[];

    return Scaffold(
      bottomNavigationBar: SingleBackButtonActionBar(
        onBackPressed: () => Navigator.pop(context),
      ),
      body: AdaptivePageBody(
        maxWidth: 760,
        child: SafeArea(
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverAppBar(
                centerTitle: false,
                automaticallyImplyLeading: false,
                backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                toolbarHeight: 56.0,
                pinned: true,
                floating: true,
                elevation: 0.0,
                title: HomeHeaderWidget(greeting: l10n.personalAudio),
                actions: [
                  if (entries.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: IconButton(
                        tooltip: l10n.importAudio,
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: _importing
                            ? null
                            : () => _importAudio(context),
                        icon: _importing
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.add_rounded),
                      ),
                    ),
                ],
              ),
              ..._buildBodySlivers(context, l10n, entriesAsync, entries),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildBodySlivers(
    BuildContext context,
    AppLocalizations l10n,
    AsyncValue<List<PersonalAudioEntry>> entriesAsync,
    List<PersonalAudioEntry> entries,
  ) {
    if (entriesAsync.isLoading && entries.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: CircularProgressIndicator(semanticsLabel: l10n.loading),
          ),
        ),
      ];
    }

    if (entriesAsync.hasError && entries.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.someThingWentWrong,
                    textAlign: TextAlign.center,
                    style: context.text.bodySmall,
                  ),
                  const SizedBox(height: 16),
                  FilledButton.tonal(
                    onPressed: () =>
                        ref.read(personalAudioProvider.notifier).refresh(),
                    child: Text(l10n.retry),
                  ),
                ],
              ),
            ),
          ),
        ),
      ];
    }

    if (entries.isEmpty) {
      return [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          sliver: SliverToBoxAdapter(
            child: _EmptyPersonalAudioCard(
              importing: _importing,
              onImport: () => _importAudio(context),
            ),
          ),
        ),
      ];
    }

    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        sliver: SliverList.list(
          children: [
            for (final entry in entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _PersonalAudioRow(
                  entry: entry,
                  onTap: () => _handleEntryTap(context, entry),
                  onRename: () => _renameEntry(context, entry),
                  onRemove: () => _confirmRemoveEntry(context, entry),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 8),
              child: Text(
                l10n.personalAudioDeviceOnlyNotice,
                style: context.text.muted.caption,
              ),
            ),
          ],
        ),
      ),
    ];
  }

  Future<void> _importAudio(BuildContext context) async {
    if (_importing) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() => _importing = true);
    try {
      final imported = await ref
          .read(personalAudioProvider.notifier)
          .importTrack(fallbackTitle: l10n.personalMeditation);
      if (!context.mounted || imported == null) return;
      showSnackBar(context, l10n.personalAudioImported);
    } on PersonalAudioException catch (e) {
      if (!context.mounted) return;
      showSnackBar(context, _errorMessage(l10n, e.code));
    } catch (_) {
      if (!context.mounted) return;
      showSnackBar(context, l10n.personalAudioImportFailed);
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  void _handleEntryTap(BuildContext context, PersonalAudioEntry entry) {
    if (!entry.fileExists) {
      unawaited(_confirmRemoveEntry(context, entry));
      return;
    }
    final l10n = AppLocalizations.of(context)!;
    final request = personalAudioPlaybackRequest(
      entry,
      systemTitle: l10n.personalMeditation,
    );
    SessionOrigin.instance.note(request.trackId, SessionOrigin.personalAudio);
    ref.read(playerProvider.notifier).prepare(request);
    unawaited(
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const PlayerView()),
      ),
    );
  }

  Future<void> _renameEntry(
    BuildContext context,
    PersonalAudioEntry entry,
  ) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) =>
          _RenamePersonalAudioDialog(initialTitle: entry.track.title),
    );
    final trimmed = result?.trim();
    if (!context.mounted || trimmed == null || trimmed.isEmpty) return;
    if (trimmed == entry.track.title) return;
    try {
      await ref
          .read(personalAudioProvider.notifier)
          .renameTrack(entry.track.id, trimmed);
    } catch (_) {
      if (!context.mounted) return;
      showSnackBar(context, AppLocalizations.of(context)!.someThingWentWrong);
    }
  }

  Future<void> _confirmRemoveEntry(
    BuildContext context,
    PersonalAudioEntry entry,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(l10n.removePersonalAudioTitle),
        content: Text(l10n.removePersonalAudioBody(entry.track.title)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.removeFromMedito),
          ),
        ],
      ),
    );
    if (!context.mounted || confirmed != true) return;
    try {
      await ref
          .read(personalAudioProvider.notifier)
          .deleteTrack(entry.track.id);
      if (!context.mounted) return;
      showSnackBar(context, l10n.personalAudioRemoved);
    } catch (_) {
      if (!context.mounted) return;
      showSnackBar(context, l10n.someThingWentWrong);
    }
  }

  static String _errorMessage(
    AppLocalizations l10n,
    PersonalAudioErrorCode code,
  ) => switch (code) {
    PersonalAudioErrorCode.unsupportedFormat =>
      l10n.personalAudioUnsupportedFormat,
    PersonalAudioErrorCode.fileTooLarge => l10n.personalAudioFileTooLarge,
    PersonalAudioErrorCode.corruptAudio => l10n.personalAudioUnreadableFile,
    _ => l10n.personalAudioImportFailed,
  };
}

class _EmptyPersonalAudioCard extends StatelessWidget {
  const _EmptyPersonalAudioCard({
    required this.importing,
    required this.onImport,
  });

  final bool importing;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: theme.colorScheme.onSurface.withValues(alpha: 0.06),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.08),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.headphones_outlined,
              size: 28,
              color: theme.colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            l10n.personalAudioEmptyDescription,
            style: context.text.bodySmall,
          ),
          const SizedBox(height: 8),
          Text(
            l10n.personalAudioDeviceOnlyNotice,
            style: context.text.muted.caption,
          ),
          const SizedBox(height: 16),
          FilledButton.tonalIcon(
            onPressed: importing ? null : onImport,
            icon: importing
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.upload_file_rounded, size: 18),
            label: Text(l10n.importAudio),
          ),
        ],
      ),
    );
  }
}

class _PersonalAudioRow extends StatelessWidget {
  const _PersonalAudioRow({
    required this.entry,
    required this.onTap,
    required this.onRename,
    required this.onRemove,
  });

  final PersonalAudioEntry entry;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final minutes = (entry.track.durationMs / 60000).round().clamp(1, 9999);
    final subtitle = entry.fileExists
        ? formatTrackLength('$minutes')
        : l10n.personalAudioFileUnavailable;

    return Material(
      color: theme.cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: theme.colorScheme.onSurface.withValues(alpha: 0.06),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
          child: Row(
            children: [
              Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  entry.fileExists
                      ? Icons.play_arrow_rounded
                      : Icons.error_outline_rounded,
                  size: 28,
                  color: entry.fileExists
                      ? theme.colorScheme.onSurface
                      : theme.colorScheme.error,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.track.title,
                      style: context.text.subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: entry.fileExists
                          ? context.text.muted.bodySmall
                          : context.text.bodySmall.copyWith(
                              color: theme.colorScheme.error,
                            ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: l10n.overflowMenu,
                onSelected: (value) {
                  if (value == 'rename') {
                    onRename();
                  } else if (value == 'remove') {
                    onRemove();
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem<String>(
                    value: 'rename',
                    child: Text(l10n.renamePersonalAudio),
                  ),
                  PopupMenuItem<String>(
                    value: 'remove',
                    child: Text(l10n.removeFromMedito),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RenamePersonalAudioDialog extends StatefulWidget {
  const _RenamePersonalAudioDialog({required this.initialTitle});

  final String initialTitle;

  @override
  State<_RenamePersonalAudioDialog> createState() =>
      _RenamePersonalAudioDialogState();
}

class _RenamePersonalAudioDialogState
    extends State<_RenamePersonalAudioDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialTitle,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      scrollable: true,
      title: Text(l10n.renamePersonalAudio),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(hintText: l10n.personalAudioTitleHint),
        onSubmitted: (value) => Navigator.of(context).pop(value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(l10n.save),
        ),
      ],
    );
  }
}
