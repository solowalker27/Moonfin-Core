import 'package:flutter/material.dart';
import 'package:playback_jellyfin/playback_jellyfin.dart';

import '../../l10n/app_localizations.dart';
import '../navigation/app_router.dart';
import 'adaptive/adaptive_dialog.dart';
import 'overlay_sheet.dart';

Future<bool> confirmPlaybackWithoutEdl(Object error) async {
  final context = appRouter.routerDelegate.navigatorKey.currentContext;
  if (context == null || !context.mounted) return false;
  final l10n = AppLocalizations.of(context);
  final message = l10n.edlPlaybackErrorMessage;
  final details = error is JellyfinEdlException ? error.message : null;

  final decision = await showFocusRestoringDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog.adaptive(
      title: Text(l10n.edlPlaybackErrorTitle),
      content: Text(details == null ? message : '$message\n\n$details'),
      scrollable: true,
      actions: [
        adaptiveDialogAction(
          isDefault: true,
          autofocus: true,
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(l10n.cancel),
        ),
        adaptiveDialogAction(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(l10n.edlPlayAnyway),
        ),
      ],
    ),
  );
  return decision == true;
}
