package mobile

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"testing"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/util/cbcutil"
	"go.mau.fi/whatsmeow/util/hkdfutil"
	"google.golang.org/protobuf/proto"
)

func uploadedHash(t *testing.T, audio []byte, key []byte) []byte {
	t.Helper()
	expanded := hkdfutil.SHA256(key, nil, []byte(whatsmeow.MediaAudio), 112)
	ciphertext, err := cbcutil.Encrypt(expanded[16:48], expanded[:16], audio)
	if err != nil {
		t.Fatalf("encrypt test audio: %v", err)
	}
	mac := hmac.New(sha256.New, expanded[48:80])
	_, _ = mac.Write(expanded[:16])
	_, _ = mac.Write(ciphertext)
	tag := mac.Sum(nil)[:10]

	hash := sha256.New()
	_, _ = hash.Write(ciphertext)
	_, _ = hash.Write(tag)
	return hash.Sum(nil)
}

func expectedAudioSidecar(t *testing.T, audio []byte, key []byte) []byte {
	t.Helper()
	expanded := hkdfutil.SHA256(key, nil, []byte(whatsmeow.MediaAudio), 112)
	iv := expanded[:16]
	ciphertext, err := cbcutil.Encrypt(expanded[16:48], iv, audio)
	if err != nil {
		t.Fatalf("encrypt expected audio: %v", err)
	}
	mac := hmac.New(sha256.New, expanded[48:80])
	_, _ = mac.Write(iv)
	_, _ = mac.Write(ciphertext)
	count := (len(ciphertext) + sidecarChunk - 1) / sidecarChunk
	result := make([]byte, 0, count*10)
	for offset := 0; offset < len(ciphertext); offset += sidecarChunk {
		previous := iv
		if offset > 0 {
			previous = ciphertext[offset-16 : offset]
		}
		end := offset + sidecarChunk
		if end > len(ciphertext) {
			end = len(ciphertext)
		}
		chunkMAC := hmac.New(sha256.New, expanded[48:80])
		_, _ = chunkMAC.Write(previous)
		_, _ = chunkMAC.Write(ciphertext[offset:end])
		result = append(result, chunkMAC.Sum(nil)[:10]...)
	}
	return result
}

func TestCreateAudioSidecar(t *testing.T) {
	key := bytes.Repeat([]byte{0x42}, 32)
	audio := bytes.Repeat([]byte{0x7a}, 4096)
	expectedHash := uploadedHash(t, audio, key)

	first, err := createAudioSidecar(audio, key, expectedHash)
	if err != nil {
		t.Fatalf("create sidecar: %v", err)
	}
	second, err := createAudioSidecar(audio, key, expectedHash)
	if err != nil {
		t.Fatalf("create sidecar again: %v", err)
	}
	if !bytes.Equal(first, second) {
		t.Fatal("sidecar must be deterministic for the same media key and audio")
	}
	if len(first) != 10 {
		t.Fatalf("expected one sidecar digest, got %d bytes", len(first))
	}
	if expected := expectedAudioSidecar(t, audio, key); !bytes.Equal(first, expected) {
		t.Fatal("sidecar does not match the audio-sticker sidecar format")
	}
}

func TestCreateAudioSidecarForLongAudio(t *testing.T) {
	key := bytes.Repeat([]byte{0x24}, 32)
	audio := bytes.Repeat([]byte{0x6b}, sidecarChunk+1024)
	expectedHash := uploadedHash(t, audio, key)

	sidecar, err := createAudioSidecar(audio, key, expectedHash)
	if err != nil {
		t.Fatalf("create sidecar: %v", err)
	}
	if len(sidecar) != 20 {
		t.Fatalf("expected two sidecar digests, got %d bytes", len(sidecar))
	}
	if expected := expectedAudioSidecar(t, audio, key); !bytes.Equal(sidecar, expected) {
		t.Fatal("multi-chunk sidecar does not match the audio-sticker sidecar format")
	}
}

func TestCreateAudioSidecarRejectsDifferentUpload(t *testing.T) {
	key := bytes.Repeat([]byte{0x11}, 32)
	audio := []byte("expected audio payload")
	wrongHash := make([]byte, sha256.Size)

	if _, err := createAudioSidecar(audio, key, wrongHash); err == nil {
		t.Fatal("expected mismatched uploaded hash to fail")
	}
}


func TestAudioStickerEnvelopeWireShape(t *testing.T) {
	audio := &waE2E.AudioMessage{
		Mimetype: proto.String(audioMimetype),
		Seconds:  proto.Uint32(3),
	}
	sticker := &waE2E.StickerMessage{
		Mimetype:   proto.String(stickerMimetype),
		IsAnimated: proto.Bool(true),
		Audio: &waE2E.StickerMessage_AudioMessage{
			AudioMessage: audio,
		},
	}
	message := newAudioStickerEnvelope(sticker)

	// The WhatsApp envelope is Message.audioStickerMessage (field 134),
	// FutureProofMessage.message (field 1), Message.stickerMessage (field 26),
	// then StickerMessage.audioMessage (field 26).
	outerField := message.ProtoReflect().Descriptor().Fields().ByNumber(134)
	if outerField == nil || outerField.Message() == nil {
		t.Fatal("top-level audioStickerMessage field 134 is missing")
	}
	wrapper := message.GetAudioStickerMessage()
	if wrapper == nil || wrapper.GetMessage() == nil {
		t.Fatal("audioStickerMessage does not contain its FutureProofMessage payload")
	}
	wrappedField := wrapper.GetMessage().ProtoReflect().Descriptor().Fields().ByNumber(26)
	if wrappedField == nil || wrapper.GetMessage().GetStickerMessage() == nil {
		t.Fatal("nested stickerMessage field 26 is missing")
	}
	audioField := wrapper.GetMessage().GetStickerMessage().ProtoReflect().Descriptor().Fields().ByNumber(26)
	if audioField == nil || wrapper.GetMessage().GetStickerMessage().GetAudioMessage() == nil {
		t.Fatal("sticker audioMessage field 26 is missing")
	}

	encoded, err := proto.Marshal(message)
	if err != nil {
		t.Fatalf("marshal sound sticker envelope: %v", err)
	}
	var decoded waE2E.Message
	if err := proto.Unmarshal(encoded, &decoded); err != nil {
		t.Fatalf("unmarshal sound sticker envelope: %v", err)
	}
	decodedSticker := decoded.GetAudioStickerMessage().GetMessage().GetStickerMessage()
	if decodedSticker == nil || !decodedSticker.GetIsAnimated() {
		t.Fatal("round-trip lost the animated sticker payload")
	}
	decodedAudio := decodedSticker.GetAudioMessage()
	if decodedAudio == nil || decodedAudio.GetMimetype() != audioMimetype || decodedAudio.GetSeconds() != 3 {
		t.Fatal("round-trip lost the nested Ogg/Opus audio payload")
	}
}

func TestParseRecipient(t *testing.T) {
	jid, err := parseRecipient("+55 (61) 99999-0000")
	if err != nil {
		t.Fatalf("parse phone number: %v", err)
	}
	if jid.String() != "5561999990000@s.whatsapp.net" {
		t.Fatalf("unexpected JID: %s", jid.String())
	}
}
