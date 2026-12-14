import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:stickers/generated/intl/app_localizations.dart';
import 'package:stickers/src/data/sticker.dart';
import 'package:stickers/src/data/sticker_pack.dart';
import 'package:stickers/src/whatsapp/wa_native_service.dart';

class WhatsAppSoundPackSheet extends StatefulWidget {
  final StickerPack pack;

  const WhatsAppSoundPackSheet({super.key, required this.pack});

  static Future<void> show(BuildContext context, StickerPack pack) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => WhatsAppSoundPackSheet(pack: pack),
    );
  }

  @override
  State<WhatsAppSoundPackSheet> createState() => _WhatsAppSoundPackSheetState();
}

class _WhatsAppSoundPackSheetState extends State<WhatsAppSoundPackSheet> {
  final TextEditingController _phoneController = TextEditingController();
  Timer? _pollTimer;

  WaNativeStatus _status = const WaNativeStatus();
  String? _pairingCode;
  String? _error;
  bool _loading = true;
  bool _requestingCode = false;
  bool _sending = false;
  bool _sent = false;
  bool _includeSilent = true;
  bool _polling = false;
  bool _copied = false;
  int _sentCount = 0;
  int _totalCount = 0;

  List<Sticker> get _soundStickers => widget.pack.stickers.where((sticker) {
        final path = sticker.soundSource;
        return path != null && File(path).existsSync();
      }).toList();

  List<Sticker> get _targets {
    if (_includeSilent) return List<Sticker>.from(widget.pack.stickers);
    return _soundStickers;
  }

  @override
  void initState() {
    super.initState();
    unawaited(_refreshStatus(initial: true));
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _phoneController.dispose();
    super.dispose();
  }

  Future<void> _refreshStatus({bool initial = false}) async {
    if (_polling || !mounted) return;
    _polling = true;
    try {
      final status = await WaNativeService.status();
      if (!mounted) return;
      setState(() {
        _status = status;
        _loading = false;
        if (status.loggedIn) {
          _pairingCode = null;
          _error = null;
        } else if (status.lastError != null && status.lastError!.isNotEmpty) {
          _error = status.lastError;
        }
      });
      if (status.loggedIn) {
        _stopPolling();
      } else if (!initial && _pairingCode == null && status.state == 'error') {
        _stopPolling();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      _polling = false;
    }
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_refreshStatus()),
    );
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<void> _requestCode() async {
    final l10n = AppLocalizations.of(context)!;
    final phone = _phoneController.text.trim();
    final digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length < 7) {
      setState(() => _error = l10n.waNativePhone);
      return;
    }

    setState(() {
      _requestingCode = true;
      _error = null;
      _copied = false;
    });
    try {
      final code = await WaNativeService.pairPhone(phone);
      if (!mounted) return;
      if (code.isEmpty) {
        await _refreshStatus();
      } else {
        setState(() => _pairingCode = code);
        _startPolling();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _requestingCode = false);
    }
  }

  Future<void> _send() async {
    final targets = _targets;
    if (targets.isEmpty || _sending || !_status.loggedIn) return;
    setState(() {
      _sending = true;
      _sent = false;
      _sentCount = 0;
      _totalCount = targets.length;
      _error = null;
    });

    try {
      for (var index = 0; index < targets.length; index++) {
        final sticker = targets[index];
        final audioPath = sticker.soundSource;
        if (audioPath != null && File(audioPath).existsSync()) {
          await WaNativeService.sendSoundSticker(
            stickerPath: sticker.source,
            audioPath: audioPath,
            packName: widget.pack.title,
            publisher: widget.pack.author,
            emojis: sticker.emojis.isNotEmpty ? sticker.emojis : const ['🔊'],
          );
        } else {
          await WaNativeService.sendPlainSticker(
            stickerPath: sticker.source,
            packName: widget.pack.title,
            publisher: widget.pack.author,
            emojis: sticker.emojis.isNotEmpty ? sticker.emojis : const ['😀'],
          );
        }
        if (!mounted) return;
        setState(() => _sentCount = index + 1);
      }
      if (!mounted) return;
      setState(() {
        _sending = false;
        _sent = true;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = error.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _unlink() async {
    _stopPolling();
    try {
      await WaNativeService.logout();
      if (!mounted) return;
      setState(() {
        _status = const WaNativeStatus();
        _pairingCode = null;
        _sent = false;
        _sending = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _openWhatsApp() async {
    final opened = await WaNativeService.openWhatsApp();
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('WhatsApp não está instalado.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final targets = _targets;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.graphic_eq, color: scheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(l10n.waNativeTitle, style: theme.textTheme.titleLarge),
                ),
                if (_status.loggedIn && !_sending)
                  IconButton(
                    tooltip: l10n.waNativeUnlink,
                    onPressed: _unlink,
                    icon: const Icon(Icons.link_off),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(l10n.waNativeDescription, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 8),
            Text(
              l10n.waNativeWarning,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
            const SizedBox(height: 12),
            if (_loading)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                ),
              )
            else if (_status.loggedIn) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.verified_user, color: Color(0xFF25D366)),
                title: Text(
                  _status.phone?.isNotEmpty == true
                      ? l10n.waNativeLinkedAs(_status.phone!)
                      : l10n.waNativeTitle,
                ),
                subtitle: Text(l10n.waNativeSendToSelf),
              ),
              if (!_sending && !_sent && _soundStickers.length < widget.pack.stickers.length)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.waNativeIncludeSilent),
                  value: _includeSilent,
                  onChanged: (value) => setState(() => _includeSilent = value),
                ),
              if (_sending) ...[
                Text(
                  l10n.waNativeProgress(
                    (_sentCount + 1).clamp(1, _totalCount).toInt(),
                    _totalCount,
                  ),
                  style: theme.textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: _totalCount == 0 ? null : _sentCount / _totalCount,
                ),
              ] else if (_sent) ...[
                Text(
                  l10n.waNativeSent(_sentCount),
                  style: theme.textTheme.titleMedium?.copyWith(color: const Color(0xFF25D366)),
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _openWhatsApp,
                  icon: const Icon(Icons.open_in_new),
                  label: Text(l10n.waNativeOpenWhatsApp),
                ),
              ] else ...[
                if (_soundStickers.isEmpty)
                  Text(l10n.waNativeNoAudio, style: theme.textTheme.bodySmall),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: targets.isEmpty ? null : _send,
                  icon: const Icon(Icons.send),
                  label: Text(l10n.waNativeSendCount(targets.length)),
                ),
              ],
            ] else ...[
              TextField(
                controller: _phoneController,
                keyboardType: TextInputType.phone,
                enabled: !_requestingCode && _pairingCode == null,
                decoration: InputDecoration(
                  labelText: l10n.waNativePhone,
                  hintText: l10n.waNativePhoneHint,
                  border: const OutlineInputBorder(),
                  prefixIcon: const Icon(Icons.phone_android),
                ),
                onSubmitted: (_) => _requestCode(),
              ),
              const SizedBox(height: 10),
              if (_pairingCode == null)
                FilledButton.icon(
                  onPressed: _requestingCode ? null : _requestCode,
                  icon: _requestingCode
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.vpn_key),
                  label: Text(l10n.waNativeGetCode),
                )
              else ...[
                Text(l10n.waNativeYourCode, style: theme.textTheme.labelLarge),
                const SizedBox(height: 6),
                SelectableText(
                  _pairingCode!,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: 3,
                    fontFamily: 'monospace',
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.waNativePairInstructions,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: _pairingCode!.replaceAll('-', '')));
                          if (mounted) setState(() => _copied = true);
                        },
                        icon: Icon(_copied ? Icons.check : Icons.copy),
                        label: Text(_copied ? l10n.waNativeCopied : l10n.waNativeCopyCode),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _openWhatsApp,
                        icon: const Icon(Icons.open_in_new),
                        label: Text(l10n.waNativeOpenWhatsApp),
                      ),
                    ),
                  ],
                ),
                TextButton(
                  onPressed: () {
                    _stopPolling();
                    setState(() {
                      _pairingCode = null;
                      _error = null;
                    });
                  },
                  child: Text(l10n.waNativeRetryCode),
                ),
              ],
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
