import 'package:flutter/material.dart';

import 'package:stickers/src/video/whatsapp_audio_sticker_service.dart';

class SendAudioStickerPage extends StatefulWidget {
  const SendAudioStickerPage({
    required this.webpPath,
    required this.audioPath,
    required this.durationSeconds,
    super.key,
  });

  final String webpPath;
  final String audioPath;
  final int durationSeconds;

  @override
  State<SendAudioStickerPage> createState() => _SendAudioStickerPageState();
}

class _SendAudioStickerPageState extends State<SendAudioStickerPage> {
  final _phoneController = TextEditingController();
  final _recipientController = TextEditingController();
  bool _acceptedRisk = false;
  bool _connecting = false;
  bool _pairing = false;
  bool _sending = false;
  String _status = 'disconnected';
  String? _pairingCode;
  String? _error;

  bool get _isPortuguese => Localizations.localeOf(context).languageCode == 'pt';
  bool get _isConnected => _status == 'connected';

  @override
  void dispose() {
    _phoneController.dispose();
    _recipientController.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (!_acceptedRisk) return;
    setState(() {
      _connecting = true;
      _error = null;
    });
    try {
      final status = await WhatsAppAudioStickerService.instance.connect();
      if (!mounted) return;
      setState(() => _status = status);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _pair() async {
    final phone = _phoneController.text.trim();
    if (!_acceptedRisk || phone.isEmpty) return;
    setState(() {
      _pairing = true;
      _error = null;
      _pairingCode = null;
    });
    try {
      await WhatsAppAudioStickerService.instance.connect();
      final code = await WhatsAppAudioStickerService.instance.pairPhone(phone);
      if (!mounted) return;
      setState(() {
        _pairingCode = code;
        _status = 'awaiting_confirmation';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _pairing = false);
    }
  }

  Future<void> _refreshStatus() async {
    setState(() => _error = null);
    try {
      final status = await WhatsAppAudioStickerService.instance.status();
      if (!mounted) return;
      setState(() => _status = status);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    }
  }

  Future<void> _send() async {
    final recipient = _recipientController.text.trim();
    if (recipient.isEmpty || !_isConnected) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await WhatsAppAudioStickerService.instance.sendAudioSticker(
        recipient: recipient,
        webpPath: widget.webpPath,
        audioPath: widget.audioPath,
        durationSeconds: widget.durationSeconds,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _isPortuguese
                ? 'Figurinha sonora enviada.'
                : 'Sound sticker sent.',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _disconnect() async {
    setState(() => _error = null);
    try {
      final status = await WhatsAppAudioStickerService.instance.disconnect();
      if (!mounted) return;
      setState(() => _status = status);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    }
  }

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(_isPortuguese ? 'Desvincular WhatsApp?' : 'Unlink WhatsApp?'),
            content: Text(
              _isPortuguese
                  ? 'Isso removerá este aplicativo da lista de aparelhos conectados e apagará a sessão salva localmente.'
                  : 'This removes the app from linked devices and deletes the locally stored session.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(_isPortuguese ? 'Cancelar' : 'Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(_isPortuguese ? 'Desvincular' : 'Unlink'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed) return;
    try {
      final status = await WhatsAppAudioStickerService.instance.logout();
      if (!mounted) return;
      setState(() {
        _status = status;
        _pairingCode = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    }
  }

  String _statusLabel() {
    if (_isPortuguese) {
      switch (_status) {
        case 'connected':
          return 'Conectado';
        case 'paired':
          return 'Vinculado, desconectado';
        case 'connecting':
        case 'pairing_ready':
          return 'Aguardando pareamento';
        case 'awaiting_confirmation':
          return 'Aguardando confirmação no WhatsApp';
        case 'client_outdated':
          return 'Cliente desatualizado';
        case 'error':
          return 'Erro de conexão';
        default:
          return 'Desconectado';
      }
    }
    switch (_status) {
      case 'connected':
        return 'Connected';
      case 'paired':
        return 'Linked, disconnected';
      case 'connecting':
      case 'pairing_ready':
        return 'Waiting for pairing';
      case 'awaiting_confirmation':
        return 'Waiting for WhatsApp confirmation';
      case 'client_outdated':
        return 'Client outdated';
      case 'error':
        return 'Connection error';
      default:
        return 'Disconnected';
    }
  }

  @override
  Widget build(BuildContext context) {
    final portuguese = _isPortuguese;
    return Scaffold(
      appBar: AppBar(
        title: Text(portuguese ? 'Enviar figurinha sonora' : 'Send sound sticker'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.warning_amber_rounded),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            portuguese ? 'Integração não oficial' : 'Unofficial integration',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      portuguese
                          ? 'Este recurso usa um protocolo privado e não é aprovado pelo WhatsApp. Mudanças no serviço podem interromper o envio, e o uso de clientes não oficiais pode causar restrições à sua conta. A conexão só começa após sua confirmação.'
                          : 'This feature uses a private protocol and is not approved by WhatsApp. Service changes may break sending, and unofficial clients can cause account restrictions. The connection starts only after your confirmation.',
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _acceptedRisk,
                      onChanged: (value) => setState(() => _acceptedRisk = value ?? false),
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(
                        portuguese
                            ? 'Entendo os riscos e desejo continuar'
                            : 'I understand the risks and want to continue',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      portuguese ? 'Conexão do WhatsApp' : 'WhatsApp connection',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Icon(
                          _isConnected ? Icons.link : Icons.link_off,
                          color: _isConnected
                              ? Theme.of(context).colorScheme.primary
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: Text(_statusLabel())),
                        IconButton(
                          tooltip: portuguese ? 'Atualizar estado' : 'Refresh status',
                          onPressed: _acceptedRisk ? _refreshStatus : null,
                          icon: const Icon(Icons.refresh),
                        ),
                      ],
                    ),
                    if (!_isConnected) ...[
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        onPressed: !_acceptedRisk || _connecting ? null : _connect,
                        icon: _connecting
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.link),
                        label: Text(
                          portuguese ? 'Conectar dispositivo' : 'Connect device',
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        portuguese
                            ? 'Vincular neste mesmo celular'
                            : 'Link on this same phone',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        portuguese
                            ? '1. Informe o número da conta que será vinculada, com código do país (ex.: 55...).\n2. Gere o código abaixo.\n3. No WhatsApp, abra Aparelhos conectados → Conectar aparelho → Conectar com número de telefone e digite o código.'
                            : '1. Enter the account phone number with its country code.\n2. Generate a code below.\n3. In WhatsApp, open Linked devices → Link a device → Link with phone number and enter the code.',
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _phoneController,
                        keyboardType: TextInputType.phone,
                        decoration: InputDecoration(
                          labelText: portuguese
                              ? 'Número da sua conta (com DDI)'
                              : 'Your account phone number (with country code)',
                          hintText: '55 61 99999-0000',
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: !_acceptedRisk ||
                                _pairing ||
                                _connecting ||
                                (_status != 'connecting' && _status != 'pairing_ready')
                            ? null
                            : _pair,
                        icon: _pairing
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.pin),
                        label: Text(
                          portuguese ? 'Gerar código de vinculação' : 'Generate pairing code',
                        ),
                      ),
                      if (_pairingCode != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            children: [
                              Text(
                                portuguese ? 'Seu código de vinculação' : 'Your pairing code',
                                style: Theme.of(context).textTheme.labelLarge,
                              ),
                              const SizedBox(height: 8),
                              SelectableText(
                                _pairingCode!,
                                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 3,
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ] else ...[
                      const SizedBox(height: 8),
                      TextField(
                        controller: _recipientController,
                        keyboardType: TextInputType.phone,
                        decoration: InputDecoration(
                          labelText: portuguese
                              ? 'Destinatário (número com DDI)'
                              : 'Recipient (number with country code)',
                          hintText: '55 61 99999-0000',
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _sending ? null : _send,
                        icon: _sending
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2)
                              )
                            : const Icon(Icons.send),
                        label: Text(
                          portuguese ? 'Enviar figurinha sonora' : 'Send sound sticker',
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          TextButton.icon(
                            onPressed: _disconnect,
                            icon: const Icon(Icons.link_off),
                            label: Text(portuguese ? 'Desconectar' : 'Disconnect'),
                          ),
                          const Spacer(),
                          TextButton(
                            onPressed: _logout,
                            child: Text(portuguese ? 'Desvincular conta' : 'Unlink account'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 8),
            Text(
              portuguese
                  ? 'O arquivo WebP animado e o áudio OGG/Opus são enviados separadamente como uma mensagem de figurinha sonora. Isso não instala um pacote de figurinhas.'
                  : 'The animated WebP and OGG/Opus audio are uploaded separately as a sound-sticker message. This does not install a sticker pack.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
