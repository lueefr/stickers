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


## Reproducible validation

The repository now has three separate validation layers. They prove different
things and must not be treated as interchangeable.

### 1. Protocol and crypto unit tests

Run:

```bash
cd android/whatsapp
go test ./...
```

The tests cover recipient parsing, the encrypted-audio hash/streaming sidecar,
rejection of a sidecar that does not match the uploaded media hash, and a
Protobuf marshal/unmarshal round-trip. The Protobuf test asserts the sound
sticker envelope field path:

```text
Message.audioStickerMessage (134)
  -> FutureProofMessage.message (1)
    -> Message.stickerMessage (26)
      -> StickerMessage.audioMessage (26)
```

### 2. Validate the actual exported media files

After exporting or preserving the two temporary files, run this from the
repository root:

```bash
python3 tool/validate_audio_sticker.py /path/to/sticker.webp /path/to/audio.ogg --require-decode
```

Install FFmpeg first (the `ffmpeg` package on Arch Linux). The validator checks
the WebP RIFF/chunk structure, animation flag, ANIM/ANMF chunks and dimensions;
it also checks Ogg page sequencing and CRCs, OpusHead/OpusTags, mono 48 kHz
format, non-empty audio and the 10-second limit. With `--require-decode`, it
also asks FFmpeg/libopus to decode the complete Ogg file, rather than trusting
only its headers.

The validator's Python tests use generated binary fixtures and run in CI:

```bash
python3 -m unittest discover -s tool -p 'test_*.py' -v
```

A successful file check proves that the exported assets have the required
container/codec shape. It does **not** prove that WhatsApp accepts or plays the
sound-sticker message.

### 3. Real WhatsApp send-and-playback acceptance test

This final check requires two WhatsApp accounts and two phones. Use a test
account if possible because this feature relies on an unofficial companion
protocol.

1. Install the release APK on the sender phone (Android 10 or newer).
2. In the app, explicitly accept the protocol warning and link the sender
   WhatsApp account using **Linked devices → Link with phone number**.
3. Keep a second phone logged into a different WhatsApp account as the receiver.
4. From the editor, choose a video segment with visible motion and audible sound
   (up to 10 seconds), then send it to the receiver's full international number.
5. On the receiver phone, verify that one message appears as a sticker, that
   its animation moves, and that the attached sound can be played. Confirm that
   it is not merely a separate audio message or a video.
6. Repeat after closing and reopening the sender app to check that the linked
   companion session is persisted.

Record each result as **PASS**, **FAIL** or **NOT RUN**: APK installs/opens;
account pairing completes; receiver gets a sticker message; animation plays;
sound plays; relaunch preserves pairing. A send result shown by the sender app
alone is not proof of recipient playback.

## What CI can and cannot establish

GitHub Actions can compile the Go bridge and Android APK, run Go/Flutter/Python
tests, and smoke-start the APK in an Android emulator. The emulator smoke test
does not log into WhatsApp and cannot establish recipient-side playback. The
two-phone acceptance test above remains a manual requirement until it is run
and its results are recorded.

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
