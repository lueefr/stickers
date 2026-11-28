package mobile

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"

	_ "github.com/mattn/go-sqlite3"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/util/cbcutil"
	"go.mau.fi/whatsmeow/util/hkdfutil"
	"google.golang.org/protobuf/proto"
)

const (
	maxStickerBytes = 1_000_000
	maxAudioBytes   = 1_000_000
	maxAudioSeconds = 20
	sidecarChunk    = 64 * 1024
	audioMimetype   = "audio/ogg; codecs=opus"
	stickerMimetype = "image/webp"
)

var digitsOnly = regexp.MustCompile(`[^0-9]`)

// Bridge owns the WhatsApp companion session and sends native sound stickers.
// The session database is stored in the Android app's private files directory.
type Bridge struct {
	mu             sync.Mutex
	ctx            context.Context
	cancel         context.CancelFunc
	container      *sqlstore.Container
	client         *whatsmeow.Client
	qrReady        chan struct{}
	qrReadyOnce    sync.Once
	qrEvents       <-chan whatsmeow.QRChannelItem
	connectStarted bool
	status         string
}

// NewBridge opens the persistent WhatsApp session database.
func NewBridge(databasePath string) (*Bridge, error) {
	if strings.TrimSpace(databasePath) == "" {
		return nil, errors.New("database path is required")
	}
	if err := os.MkdirAll(filepath.Dir(databasePath), 0700); err != nil {
		return nil, fmt.Errorf("create session directory: %w", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	dsn := "file:" + databasePath + "?_foreign_keys=on&_busy_timeout=5000"
	container, err := sqlstore.New(ctx, "sqlite3", dsn, nil)
	if err != nil {
		cancel()
		return nil, fmt.Errorf("open WhatsApp session database: %w", err)
	}
	device, err := container.GetFirstDevice(ctx)
	if err != nil {
		_ = container.Close()
		cancel()
		return nil, fmt.Errorf("load WhatsApp device: %w", err)
	}

	client := whatsmeow.NewClient(device, nil)
	status := "disconnected"
	if device.ID != nil {
		status = "paired"
	}

	return &Bridge{
		ctx:       ctx,
		cancel:    cancel,
		container: container,
		client:    client,
		qrReady:   make(chan struct{}),
		status:    status,
	}, nil
}

// Connect starts the WhatsApp connection. New sessions become ready for
// phone-number pairing after the initial login handshake has completed.
func (b *Bridge) Connect() error {
	b.mu.Lock()
	defer b.mu.Unlock()

	if b.client == nil {
		return errors.New("WhatsApp bridge is closed")
	}
	if b.client.IsConnected() {
		return nil
	}
	if b.connectStarted {
		return nil
	}

	if b.client.Store.ID == nil {
		channel, err := b.client.GetQRChannel(b.ctx)
		if err != nil {
			return fmt.Errorf("prepare WhatsApp pairing: %w", err)
		}
		b.qrEvents = channel
		go b.watchPairing(channel)
	}

	if err := b.client.Connect(); err != nil {
		b.status = "error"
		return fmt.Errorf("connect to WhatsApp: %w", err)
	}
	b.connectStarted = true
	if b.client.Store.ID == nil {
		b.status = "connecting"
	} else {
		b.status = "paired"
	}
	return nil
}

func (b *Bridge) watchPairing(channel <-chan whatsmeow.QRChannelItem) {
	for item := range channel {
		switch item.Event {
		case whatsmeow.QRChannelEventCode:
			b.mu.Lock()
			b.status = "pairing_ready"
			b.mu.Unlock()
			b.qrReadyOnce.Do(func() { close(b.qrReady) })
		case "success":
			b.mu.Lock()
			b.status = "paired"
			b.mu.Unlock()
		case whatsmeow.QRChannelEventError:
			b.mu.Lock()
			b.status = "error"
			b.connectStarted = false
			b.mu.Unlock()
		case "timeout":
			b.mu.Lock()
			b.status = "disconnected"
			b.connectStarted = false
			b.mu.Unlock()
		case "err-client-outdated":
			b.mu.Lock()
			b.status = "client_outdated"
			b.connectStarted = false
			b.mu.Unlock()
		}
	}
	b.mu.Lock()
	if b.client != nil && b.client.Store.ID == nil && !b.client.IsConnected() {
		b.status = "disconnected"
		b.connectStarted = false
	}
	b.mu.Unlock()
}

// PairPhone requests an eight-character code. Enter it in WhatsApp on this
// same phone under Settings > Linked devices > Link with phone number.
func (b *Bridge) PairPhone(phone string) (string, error) {
	if b.client == nil {
		return "", errors.New("WhatsApp bridge is closed")
	}
	if b.client.Store.ID != nil {
		return "", errors.New("this app is already linked to a WhatsApp account")
	}
	select {
	case <-b.qrReady:
	case <-time.After(45 * time.Second):
		return "", errors.New("WhatsApp connection did not become ready; reconnect and try again")
	case <-b.ctx.Done():
		return "", errors.New("WhatsApp bridge was closed")
	}

	phone = digitsOnly.ReplaceAllString(phone, "")
	if len(phone) < 8 {
		return "", errors.New("enter the full international phone number, including country code")
	}

	code, err := b.client.PairPhone(
		b.ctx,
		phone,
		false,
		whatsmeow.PairClientChrome,
		"Chrome (Android)",
	)
	if err != nil {
		return "", fmt.Errorf("request WhatsApp pairing code: %w", err)
	}
	b.mu.Lock()
	b.status = "awaiting_confirmation"
	b.mu.Unlock()
	return code, nil
}

// Status returns a stable, UI-friendly state string.
func (b *Bridge) Status() string {
	if b.client == nil {
		return "closed"
	}
	if b.client.Store.ID != nil {
		if b.client.IsConnected() {
			return "connected"
		}
		return "paired"
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.status
}

// IsConnected reports whether the companion websocket is currently connected.
func (b *Bridge) IsConnected() bool {
	return b.client != nil && b.client.IsConnected()
}

// SendAudioSticker uploads the WebP and Ogg/Opus files independently, then
// sends the WhatsApp audioStickerMessage protobuf wrapper.
func (b *Bridge) SendAudioSticker(
	recipient string,
	webpPath string,
	audioPath string,
	emoji string,
	durationSeconds int,
	width int,
	height int,
) error {
	if b.client == nil || b.client.Store.ID == nil {
		return errors.New("link a WhatsApp account before sending")
	}
	if !b.client.IsConnected() {
		return errors.New("WhatsApp is not connected; reconnect before sending")
	}
	if durationSeconds < 1 || durationSeconds > maxAudioSeconds {
		return fmt.Errorf("audio duration must be between 1 and %d seconds", maxAudioSeconds)
	}
	if width < 1 || height < 1 || width > 1024 || height > 1024 {
		return errors.New("invalid sticker dimensions")
	}

	webp, err := os.ReadFile(webpPath)
	if err != nil {
		return fmt.Errorf("read animated WebP: %w", err)
	}
	audio, err := os.ReadFile(audioPath)
	if err != nil {
		return fmt.Errorf("read Ogg/Opus audio: %w", err)
	}
	if len(webp) == 0 || len(webp) > maxStickerBytes {
		return fmt.Errorf("animated WebP must be between 1 byte and %d bytes", maxStickerBytes)
	}
	if len(audio) == 0 || len(audio) > maxAudioBytes {
		return fmt.Errorf("Ogg/Opus audio must be between 1 byte and %d bytes", maxAudioBytes)
	}
	if len(webp) < 12 || string(webp[:4]) != "RIFF" || string(webp[8:12]) != "WEBP" {
		return errors.New("the sticker file is not a valid WebP")
	}
	if len(audio) < 4 || string(audio[:4]) != "OggS" {
		return errors.New("the audio file is not a valid Ogg stream")
	}

	jid, err := parseRecipient(recipient)
	if err != nil {
		return err
	}

	ctx, cancel := context.WithTimeout(b.ctx, 90*time.Second)
	defer cancel()

	// WhatsApp treats the sticker as image media and the attached sound as audio media.
	stickerUpload, err := b.client.Upload(ctx, webp, whatsmeow.MediaImage)
	if err != nil {
		return fmt.Errorf("upload animated WebP: %w", err)
	}
	audioUpload, err := b.client.Upload(ctx, audio, whatsmeow.MediaAudio)
	if err != nil {
		return fmt.Errorf("upload Ogg/Opus audio: %w", err)
	}

	sidecar, err := createAudioSidecar(audio, audioUpload.MediaKey, audioUpload.FileEncSHA256)
	if err != nil {
		return fmt.Errorf("create audio streaming sidecar: %w", err)
	}

	now := time.Now().Unix()
	audioMessage := &waE2E.AudioMessage{
		URL:               proto.String(audioUpload.URL),
		Mimetype:          proto.String(audioMimetype),
		FileSHA256:        audioUpload.FileSHA256,
		FileLength:        proto.Uint64(audioUpload.FileLength),
		Seconds:           proto.Uint32(uint32(durationSeconds)),
		MediaKey:          audioUpload.MediaKey,
		FileEncSHA256:     audioUpload.FileEncSHA256,
		DirectPath:        proto.String(audioUpload.DirectPath),
		MediaKeyTimestamp: proto.Int64(now),
		StreamingSidecar:  sidecar,
	}

	stickerMessage := &waE2E.StickerMessage{
		URL:               proto.String(stickerUpload.URL),
		FileSHA256:        stickerUpload.FileSHA256,
		FileEncSHA256:     stickerUpload.FileEncSHA256,
		MediaKey:          stickerUpload.MediaKey,
		Mimetype:          proto.String(stickerMimetype),
		Height:            proto.Uint32(uint32(height)),
		Width:             proto.Uint32(uint32(width)),
		DirectPath:        proto.String(stickerUpload.DirectPath),
		FileLength:        proto.Uint64(stickerUpload.FileLength),
		MediaKeyTimestamp: proto.Int64(now),
		IsAnimated:        proto.Bool(true),
		Premium:           proto.Int32(0),
		Audio: &waE2E.StickerMessage_AudioMessage{
			AudioMessage: audioMessage,
		},
	}
	if emoji != "" {
		stickerMessage.Emojis = proto.String(emoji)
	}

	// Field 134 wraps a regular Message; the nested StickerMessage carries
	// AudioMessage as its field 26 oneof payload.
	message := newAudioStickerEnvelope(stickerMessage)
	if _, err := b.client.SendMessage(ctx, jid, message); err != nil {
		return fmt.Errorf("send sound sticker: %w", err)
	}
	return nil
}

// newAudioStickerEnvelope wraps a sound sticker in the audioStickerMessage
// message field understood by WhatsApp clients.
func newAudioStickerEnvelope(sticker *waE2E.StickerMessage) *waE2E.Message {
	return &waE2E.Message{
		AudioStickerMessage: &waE2E.FutureProofMessage{
			Message: &waE2E.Message{
				StickerMessage: sticker,
			},
		},
	}
}

func parseRecipient(value string) (types.JID, error) {
	value = strings.TrimSpace(value)
	if strings.Contains(value, "@") {
		jid, err := types.ParseJID(value)
		if err != nil {
			return types.EmptyJID, fmt.Errorf("invalid WhatsApp recipient: %w", err)
		}
		return jid, nil
	}
	phone := digitsOnly.ReplaceAllString(value, "")
	if len(phone) < 8 {
		return types.EmptyJID, errors.New("enter a phone number with international country code")
	}
	return types.NewJID(phone, types.DefaultUserServer), nil
}

// createAudioSidecar mirrors whatsmeow's media encryption for the same media
// key returned by Upload. Audio uploads currently omit the sidecar in Upload,
// but sound-sticker clients expect the streaming sidecar inside AudioMessage.
func createAudioSidecar(plaintext []byte, mediaKey []byte, expectedFileEncSHA256 []byte) ([]byte, error) {
	if len(mediaKey) != 32 {
		return nil, errors.New("unexpected audio media key length")
	}
	if len(expectedFileEncSHA256) != sha256.Size {
		return nil, errors.New("unexpected encrypted audio hash length")
	}

	expanded := hkdfutil.SHA256(mediaKey, nil, []byte(whatsmeow.MediaAudio), 112)
	iv := expanded[:16]
	cipherKey := expanded[16:48]
	macKey := expanded[48:80]

	ciphertext, err := cbcutil.Encrypt(cipherKey, iv, plaintext)
	if err != nil {
		return nil, err
	}

	// fileEncSHA256 covers the encrypted payload and its final ten-byte media MAC.
	mediaMAC := hmac.New(sha256.New, macKey)
	_, _ = mediaMAC.Write(iv)
	_, _ = mediaMAC.Write(ciphertext)
	mediaTag := mediaMAC.Sum(nil)[:10]
	encryptedHash := sha256.New()
	_, _ = encryptedHash.Write(ciphertext)
	_, _ = encryptedHash.Write(mediaTag)
	if !hmac.Equal(encryptedHash.Sum(nil), expectedFileEncSHA256) {
		return nil, errors.New("encrypted audio does not match the uploaded media hash")
	}

	// Sound stickers use audio-specific sidecar chunks: each HMAC covers a
	// ciphertext chunk, chained to the IV or the previous ciphertext block.
	chunkCount := (len(ciphertext) + sidecarChunk - 1) / sidecarChunk
	sidecar := make([]byte, 0, chunkCount*10)
	for offset := 0; offset < len(ciphertext); offset += sidecarChunk {
		previous := iv
		if offset > 0 {
			previous = ciphertext[offset-16 : offset]
		}
		end := offset + sidecarChunk
		if end > len(ciphertext) {
			end = len(ciphertext)
		}

		chunkMAC := hmac.New(sha256.New, macKey)
		_, _ = chunkMAC.Write(previous)
		_, _ = chunkMAC.Write(ciphertext[offset:end])
		sidecar = append(sidecar, chunkMAC.Sum(nil)[:10]...)
	}
	return sidecar, nil
}

// Disconnect keeps the linked-device credentials so the app can reconnect later.
func (b *Bridge) Disconnect() {
	if b.client != nil {
		b.client.Disconnect()
	}
	b.mu.Lock()
	if b.client != nil && b.client.Store.ID != nil {
		b.status = "paired"
	} else {
		b.status = "disconnected"
	}
	b.connectStarted = false
	b.mu.Unlock()
}

// Logout unlinks this companion from the WhatsApp account and deletes its local session.
func (b *Bridge) Logout() error {
	if b.client == nil {
		return nil
	}
	if b.client.Store.ID == nil {
		b.client.Disconnect()
		return nil
	}
	if err := b.client.Logout(b.ctx); err != nil {
		return fmt.Errorf("unlink WhatsApp device: %w", err)
	}
	b.mu.Lock()
	b.status = "disconnected"
	b.connectStarted = false
	b.mu.Unlock()
	return nil
}

// Close releases the socket, SQLite database and background context.
func (b *Bridge) Close() {
	if b == nil {
		return
	}
	if b.client != nil {
		b.client.Disconnect()
	}
	if b.cancel != nil {
		b.cancel()
	}
	if b.container != nil {
		_ = b.container.Close()
	}
	b.mu.Lock()
	b.client = nil
	b.container = nil
	b.status = "closed"
	b.mu.Unlock()
}
