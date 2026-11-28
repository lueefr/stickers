package mobile

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"testing"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/util/cbcutil"
	"go.mau.fi/whatsmeow/util/hkdfutil"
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
}

func TestCreateAudioSidecarRejectsDifferentUpload(t *testing.T) {
	key := bytes.Repeat([]byte{0x11}, 32)
	audio := []byte("expected audio payload")
	wrongHash := make([]byte, sha256.Size)

	if _, err := createAudioSidecar(audio, key, wrongHash); err == nil {
		t.Fatal("expected mismatched uploaded hash to fail")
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
