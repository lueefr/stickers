import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:stickers/generated/intl/app_localizations.dart';
import 'package:stickers/src/data/sticker_pack.dart';
import 'package:stickers/src/dialogs/error_dialog.dart';
import 'package:stickers/src/globals.dart';
import 'package:whatsapp_stickers_plus/exceptions.dart';

bool isValidURL(String input) {
  final url = Uri.tryParse(input);
  if (url == null) return false;
  if (url.scheme != "http" && url.scheme != "https") return false;
  if (url.host.isEmpty) return false;
  return url.isAbsolute;
}

String? titleValidator(String? value, BuildContext context) {
  if (value == null || value.isEmpty) {
    return AppLocalizations.of(context)!.pleaseEnterTitle;
  }
  return null;
}

String? authorValidator(String? value, BuildContext context) {
  if (value == null || value.isEmpty) {
    return AppLocalizations.of(context)!.pleaseEnterAuthor;
  }
  return null;
}

Future<void> _showWhatsappError(Object error) async {
  final dialogContext = navigatorKey.currentContext;
  if (dialogContext == null) return;

  final l10n = AppLocalizations.of(dialogContext)!;
  final String message;
  if (error is WhatsappStickersException) {
    message = error.cause ?? error.runtimeType.toString();
  } else if (error is PlatformException &&
      error.message == "WhatsApp is not installed on target device!") {
    message = l10n.whatsappNotInstalled;
  } else if (error is PlatformException) {
    message = error.message ?? "";
  } else {
    message = error.toString();
  }

  await showDialog<void>(
    context: dialogContext,
    builder: (_) => ErrorDialog(
      title: l10n.couldnTAddStickerPack,
      message: message,
    ),
  );
}

Future<void> sendToWhatsappWithErrorHandling(StickerPack pack, BuildContext context) async {
  try {
    await pack.sendToWhatsapp();
  } on WhatsappStickersAlreadyAddedException catch (_) {
  } on WhatsappStickersException catch (error) {
    await _showWhatsappError(error);
  } on PlatformException catch (error) {
    await _showWhatsappError(error);
  } on Exception catch (error) {
    await _showWhatsappError(error);
  }
}

int colCount(double width) {
  if (width < 500) {
    return 3;
  } else if (width < 800) {
    return 6;
  } else {
    return 9;
  }
}

