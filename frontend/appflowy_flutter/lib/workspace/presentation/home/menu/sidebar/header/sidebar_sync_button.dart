import 'dart:async';

import 'package:appflowy/features/workspace/logic/workspace_bloc.dart';
import 'package:appflowy/generated/locale_keys.g.dart';
import 'package:appflowy/mobile/presentation/setting/settings_page/mobile_settings_page_screen.dart';
import 'package:appflowy/shared/context_menu/app_context_menu.dart';
import 'package:appflowy/shared/editor_surface_style.dart';
import 'package:appflowy/shared/paper_theme.dart';
import 'package:appflowy/shared/premium_theme.dart';
import 'package:appflowy/workspace/application/settings/settings_dialog_bloc.dart';
import 'package:appflowy/workspace/application/sync/sync_engine.dart';
import 'package:appflowy/workspace/application/sync/sync_settings.dart';
import 'package:appflowy/workspace/presentation/app_password/app_password_dialogs.dart';
import 'package:appflowy/workspace/presentation/home/menu/sidebar/shared/sidebar_setting.dart';
import 'package:appflowy/workspace/presentation/home/menu/sidebar_design.dart';
import 'package:appflowy/workspace/presentation/settings/pages/backup/backup_dialogs.dart';
import 'package:collection/collection.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flowy_infra_ui/flowy_infra_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

enum _SyncMenuAction { signInAgain, unlock, syncNow, togglePause, openSettings }

/// Compact header button (used in both desktop sidebar and mobile home header)
/// showing live non-blocking sync activity and offering quick Sign In Again /
/// Unlock / Sync Now / Pause / Resume / Settings actions.
class SidebarSyncStatusButton extends StatelessWidget {
  const SidebarSyncStatusButton({
    super.key,
    required this.isHover,
    this.isMobile = false,
  });

  final bool isHover;
  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    final engine = WorkspaceSyncEngine.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([engine, engine.settings]),
      builder: (context, _) {
        final bound = engine.boundBindings;
        final settingUp = engine.settingUpDestination;
        if (bound.isEmpty && settingUp == null) {
          return const SizedBox.shrink();
        }
        final working = engine.phase == SyncPhase.working || engine.isBusy;
        final paused = engine.isAllPaused;
        final attention = engine.needsSignIn ||
            engine.phase == SyncPhase.failed ||
            engine.phase == SyncPhase.locked ||
            engine.phase == SyncPhase.restoredElsewhere;
        final alwaysVisible = isMobile || working || paused || attention;
        if (!alwaysVisible && !isHover) {
          return const SizedBox.shrink();
        }

        final palette = SidebarPalette.of(context);
        final premium = PremiumThemeExtension.of(context);
        final errorDetail = engine.activity.isNotEmpty
            ? engine.activity
            : (bound
                    .firstWhereOrNull((b) => b.lastError.isNotEmpty)
                    ?.lastError ??
                '');
        final tooltip = working
            ? (engine.activity.isEmpty
                ? LocaleKeys.sync_statusWorking.tr()
                : engine.activity)
            : paused
                ? LocaleKeys.sync_statusPaused.tr()
                : attention
                    ? (errorDetail.isNotEmpty
                        ? errorDetail
                        : LocaleKeys.sync_title.tr())
                    : LocaleKeys.sync_syncNow.tr();

        final iconColor = attention
            ? const Color(0xFFD9922E)
            : paused
                ? palette.textSecondary
                : palette.icon;
        final buttonSize = isMobile ? 34.0 : SidebarMetrics.actionSlot;
        final iconSize = isMobile ? 19.0 : 16.0;

        return SizedBox.square(
          dimension: buttonSize,
          child: FlowyTooltip(
            message: tooltip,
            child: InkWell(
              key: const ValueKey('sidebar-sync-status-button'),
              borderRadius: BorderRadius.circular(isMobile ? 8 : 6),
              hoverColor: palette.hover,
              onTap: () => unawaited(_openMenu(context, engine)),
              child: Center(
                child: working
                    ? SizedBox.square(
                        dimension: isMobile ? 15 : 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: premium.accent,
                        ),
                      )
                    : Icon(
                        paused
                            ? Icons.sync_disabled_rounded
                            : attention
                                ? Icons.sync_problem_rounded
                                : Icons.sync_rounded,
                        size: iconSize,
                        color: iconColor,
                      ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _openMenu(
    BuildContext context,
    WorkspaceSyncEngine engine,
  ) async {
    final bound = engine.boundBindings;
    final multi = bound.length > 1;
    final paused = engine.isAllPaused;
    final working = engine.phase == SyncPhase.working || engine.isBusy;
    final expiredBinding = _bindingNeedingSignIn(engine, bound);
    final isLocked = engine.phase == SyncPhase.locked;

    final chosen = await showAppMenuForWidget<_SyncMenuAction>(
      context: context,
      entries: [
        if (expiredBinding != null)
          AppMenuItem(
            label: LocaleKeys.backup_signInAgain.tr(),
            icon: Icons.login_rounded,
            value: _SyncMenuAction.signInAgain,
          ),
        if (isLocked)
          AppMenuItem(
            label: LocaleKeys.sync_unlock.tr(),
            icon: Icons.lock_open_rounded,
            value: _SyncMenuAction.unlock,
          ),
        if (!working && !paused && bound.isNotEmpty)
          AppMenuItem(
            label: multi
                ? LocaleKeys.sync_syncAllNow.tr()
                : LocaleKeys.sync_syncNow.tr(),
            icon: Icons.sync_rounded,
            value: _SyncMenuAction.syncNow,
          ),
        if (bound.isNotEmpty)
          AppMenuItem(
            label: paused
                ? (multi
                    ? LocaleKeys.sync_resumeAll.tr()
                    : LocaleKeys.sync_resume.tr())
                : (multi
                    ? LocaleKeys.sync_pauseAll.tr()
                    : LocaleKeys.sync_pause.tr()),
            icon: paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
            value: _SyncMenuAction.togglePause,
          ),
        AppMenuItem(
          label: LocaleKeys.sync_title.tr(),
          icon: Icons.settings_outlined,
          value: _SyncMenuAction.openSettings,
        ),
      ],
    );
    if (!context.mounted || chosen == null) {
      return;
    }
    switch (chosen) {
      case _SyncMenuAction.signInAgain:
        if (expiredBinding != null &&
            await signInAgainForDestination(
              context,
              expiredBinding.destination,
            )) {
          engine.retryAfterReconnect();
        }
      case _SyncMenuAction.unlock:
        await promptSyncUnlock(context, engine);
      case _SyncMenuAction.syncNow:
        unawaited(engine.syncNow());
      case _SyncMenuAction.togglePause:
        unawaited(engine.setPaused(!paused));
      case _SyncMenuAction.openSettings:
        _openAccountSettings(context);
    }
  }

  void _openAccountSettings(BuildContext context) {
    if (isMobile) {
      unawaited(
        context.push(MobileSettingsPageScreen.location(SettingsPage.account)),
      );
      return;
    }
    final workspaceBloc = context.read<UserWorkspaceBloc?>();
    if (workspaceBloc != null) {
      showSettingsDialog(
        context,
        userWorkspaceBloc: workspaceBloc,
        initPage: SettingsPage.account,
      );
    }
  }
}

SyncBinding? _bindingNeedingSignIn(
  WorkspaceSyncEngine engine,
  List<SyncBinding> bound,
) {
  for (final b in bound) {
    if (!b.destination.kind.needsConnection) {
      continue;
    }
    if (engine.statusOf(b.id).needsSignIn) {
      return b;
    }
  }
  if (engine.needsSignIn) {
    return bound.firstWhereOrNull((b) => b.destination.kind.needsConnection);
  }
  return null;
}

Future<void> promptSyncUnlock(
  BuildContext context,
  WorkspaceSyncEngine engine,
) async {
  await askAppPassword(
    context,
    question: engine.passwordChangedElsewhere
        ? AppPasswordQuestion.changedElsewhere
        : AppPasswordQuestion.typeForFolder,
    check: (password) async {
      try {
        await engine.unlock(password);
        return null;
      } on Object catch (error) {
        return describeSyncError(error);
      }
    },
  );
}

/// Compact, actionable banner surfaced when workspace sync cannot proceed
/// until the cloud account signs in again or the AppFlowy password unlocks the
/// sync folder. Supports Light, Dark, and Paper themes.
class WorkspaceSyncAttentionBanner extends StatelessWidget {
  const WorkspaceSyncAttentionBanner({
    super.key,
    this.isMobile = false,
    this.margin = const EdgeInsets.fromLTRB(12, 4, 12, 4),
  });

  final bool isMobile;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final engine = WorkspaceSyncEngine.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([engine, engine.settings]),
      builder: (context, _) {
        final bound = engine.boundBindings;
        if (bound.isEmpty || engine.isAllPaused) {
          return const SizedBox.shrink();
        }
        final expiredBinding = _bindingNeedingSignIn(engine, bound);
        final isLocked = engine.phase == SyncPhase.locked;
        if (expiredBinding == null && !isLocked) {
          return const SizedBox.shrink();
        }

        final isPaper = PaperTheme.isEnabled(context);
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final bg = isPaper
            ? PaperTheme.calloutBackground
            : EditorSurfaceStyle.codeBlockBackgroundFor(
                Theme.of(context).brightness,
                isDark
                    ? const Color(0xFF2B241B)
                    : const Color(0xFFFFF8EC),
                isPaper: isPaper,
              );
        final border = isPaper
            ? PaperTheme.strongBorder
            : const Color(0xFFD9922E).withValues(alpha: isDark ? 0.42 : 0.35);
        final textColor = isPaper
            ? PaperTheme.textPrimary
            : Theme.of(context).colorScheme.onSurface;
        final accent = isPaper
            ? PaperTheme.accent
            : const Color(0xFFD9922E);

        final message = expiredBinding != null
            ? (expiredBinding.lastError.isNotEmpty
                ? expiredBinding.lastError
                : LocaleKeys.backup_signInAgain.tr())
            : (engine.passwordChangedElsewhere
                ? LocaleKeys.sync_lockedChangedBody.tr()
                : LocaleKeys.sync_lockedBody.tr());
        final actionLabel = expiredBinding != null
            ? LocaleKeys.backup_signInAgain.tr()
            : LocaleKeys.sync_unlock.tr();

        return Container(
          key: const ValueKey('workspace-sync-attention-banner'),
          margin: margin,
          padding: EdgeInsets.symmetric(
            horizontal: isMobile ? 12 : 10,
            vertical: isMobile ? 8 : 6,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: border),
          ),
          child: Row(
            children: [
              Icon(
                expiredBinding != null
                    ? Icons.sync_problem_rounded
                    : Icons.lock_outline_rounded,
                size: 16,
                color: accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: isMobile ? 12.5 : 11.5,
                    height: 1.3,
                    color: textColor,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              TextButton(
                key: const ValueKey('workspace-sync-attention-action'),
                style: TextButton.styleFrom(
                  foregroundColor: accent,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () async {
                  if (expiredBinding != null) {
                    if (await signInAgainForDestination(
                      context,
                      expiredBinding.destination,
                    )) {
                      engine.retryAfterReconnect();
                    }
                  } else {
                    await promptSyncUnlock(context, engine);
                  }
                },
                child: Text(
                  actionLabel,
                  style: TextStyle(
                    fontSize: isMobile ? 12.5 : 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
