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
	encrypted := append(append([]byte(nil), ciphertext...), mac.Sum(nil)[:10]...)

	count := (len(encrypted) + sidecarChunk - 1) / sidecarChunk
	result := make([]byte, 0, count*10)
	for offset := 0; offset < len(encrypted); offset += sidecarChunk {
		previous := iv
		if offset > 0 {
			previous = encrypted[offset-16 : offset]
		}
		end := offset + sidecarChunk
		if end > len(encrypted) {
			end = len(encrypted)
		}
		chunkMAC := hmac.New(sha256.New, expanded[48:80])
		_, _ = chunkMAC.Write(previous)
		_, _ = chunkMAC.Write(encrypted[offset:end])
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
		t.Fatal("sidecar does not match the whatsmeow streaming-sidecar algorithm")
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
		t.Fatal("multi-chunk sidecar does not match the whatsmeow streaming-sidecar algorithm")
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
