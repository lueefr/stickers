package mobile

import (
	"bytes"
	"testing"
)

func TestCreateAudioSidecar(t *testing.T) {
	key := bytes.Repeat([]byte{0x42}, 32)
	audio := bytes.Repeat([]byte{0x7a}, 4096)

	first, err := createAudioSidecar(audio, key)
	if err != nil {
		t.Fatalf("create sidecar: %v", err)
	}
	second, err := createAudioSidecar(audio, key)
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

	sidecar, err := createAudioSidecar(audio, key)
	if err != nil {
		t.Fatalf("create sidecar: %v", err)
	}
	if len(sidecar) != 20 {
		t.Fatalf("expected two sidecar digests, got %d bytes", len(sidecar))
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
