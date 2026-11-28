# Native WhatsApp audio-sticker transport

This module embeds the Go `whatsmeow` client inside the Android app through
`gomobile bind`. It does not use a bot, Node.js runtime, remote backend or
third-party pairing server.

## Important limitations

- This is an unofficial WhatsApp companion client, not a Meta/WhatsApp API.
  WhatsApp can change the private protocol at any time and may restrict accounts
  using unofficial clients. The feature must remain explicitly opt-in.
- Pairing is performed with the eight-character phone-number pairing code.
  On the same phone, enter it in WhatsApp under **Linked devices → Link with
  phone number**.
- Sound stickers are not supported by the official third-party sticker-pack
  API. This module sends a one-to-one or group chat message through the linked
  companion session; it does not install a sound-sticker pack.
- The WebP and Ogg/Opus files are uploaded independently and referenced by the
  sound-sticker protobuf envelope. Ogg/Opus must contain a mono 48 kHz Opus
  stream. The Android media encoder is responsible for producing that format.
- The linked-device database contains cryptographic session material. Keep it
  in the app-private files directory, never export it, and delete it only when
  the user explicitly unlinks the companion.

## Build the Android AAR

Run from the repository root:

```bash
./tool/build_whatsapp_bridge.sh
```

The script installs the Go mobile binding tools and writes
`android/app/libs/whatsmeow.aar`. The Android app Gradle build consumes that
AAR. Android SDK and NDK must be installed, and `ANDROID_HOME` /
`ANDROID_NDK_HOME` must point to them.

## Bridge API

- `NewBridge(databasePath)`: open the private SQLite session store.
- `Connect()`: connect or initialize a new companion pairing session.
- `PairPhone(e164)`: request an eight-character code after connection setup.
- `Status()`: read the connection state.
- `SendAudioSticker(...)`: upload animated WebP and Ogg/Opus, then send the
  native audio-sticker message.
- `Disconnect()`: close the socket while retaining the linked-device session.
- `Logout()`: unlink the companion and delete its saved session.
- `Close()`: close local resources.

The app must run connection and media operations off the UI thread.
