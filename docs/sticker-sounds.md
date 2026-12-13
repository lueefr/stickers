# Sticker sounds

This feature stores sound as a separate optional asset on each sticker. Existing
libraries and backups without a `soundSource` field continue to load normally.

## Supported WhatsApp audio

The Android integration accepts:

- Ogg Opus (`.opus`)
- AAC in MP4 (`.m4a`)

A sound file must be no larger than 1,000,000 bytes and no longer than 10 seconds.
M4A input must contain an AAC audio track and must not include an MP4 edit list.
The app validates the file before attaching it and again before sending a pack.

## Creating a sound sticker

When a video is trimmed, the app attempts to remux its AAC audio track to M4A
using the same start and end points as the animation. Videos without an AAC
track still produce a normal animated sticker. The editor lets the user attach,
preview, replace, or remove an external `.opus` or `.m4a` file.

GIFs have no audio track, so a sound can be attached from the sticker's
**Manage sound** action.

## WhatsApp bridge

The local `vendor/whatsapp_stickers_plus` plugin exposes the optional
`sticker_sound_file_name` column from the Android content provider and serves
the referenced file with the appropriate audio MIME type. This avoids relying
on an upstream plugin change.

The sound file is included in ZIP backups and restored with its sticker. The
pack image data version is incremented whenever a sticker's sound is changed,
so WhatsApp can refresh its cached asset.

Sound stickers require WhatsApp for Android **2.26.48.10 or later**. Older
clients may ignore the optional sound field. WhatsApp rejects the entire pack
when an attached sound cannot be read or fails its format, size, or duration
checks. Static and animated stickers still cannot be mixed in one pack.

The iOS audio sender is not implemented in this change. When a backup with
sound sidecars is opened on iOS, the app retains those files in its library and
in future backups, but omits the audio when adding the pack to WhatsApp. The
sticker images remain sendable.
