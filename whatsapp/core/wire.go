package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"sync"
	"time"

	waLog "go.mau.fi/whatsmeow/util/log"
)

const (
	ChatsBatchSize    = 50
	MessagesBatchSize = 200
)

// Command is the unified envelope for NDJSON commands read from stdin.
type Command struct {
	Cmd   string `json:"cmd"`
	ReqID string `json:"req_id,omitempty"`

	// start / reconnect
	DataDir string `json:"data_dir,omitempty"`

	// pair_phone
	Phone string `json:"phone,omitempty"`

	// shared targeting fields
	ChatJID   string `json:"chat_jid,omitempty"`
	JID       string `json:"jid,omitempty"`
	SenderJID string `json:"sender_jid,omitempty"`

	// send_text
	Text           string `json:"text,omitempty"`
	ReplyToID      string `json:"reply_to_id,omitempty"`
	ReplySenderJID string `json:"reply_sender_jid,omitempty"`
	ReplyText      string `json:"reply_text,omitempty"`

	// send_reaction / delete_message
	TargetID    string `json:"target_id,omitempty"`
	Emoji       string `json:"emoji,omitempty"`
	ForEveryone bool   `json:"for_everyone,omitempty"`
	FromMe      bool   `json:"from_me,omitempty"`
	TsMs        int64  `json:"ts_ms,omitempty"`

	// pin_chat / mute_chat / archive_chat / favorite_chat
	Pinned       bool  `json:"pinned,omitempty"`
	Muted        bool  `json:"muted,omitempty"`
	MutedUntilMs int64 `json:"muted_until_ms,omitempty"`
	Archived     bool  `json:"archived,omitempty"`
	Favorite     bool  `json:"favorite,omitempty"`

	// star_message
	Starred bool `json:"starred,omitempty"`

	// forward_message
	FromChatJID string     `json:"from_chat_jid,omitempty"`
	ToChatJID   string     `json:"to_chat_jid,omitempty"`
	Media       *MediaMeta `json:"media,omitempty"`

	// send_media
	FilePath    string `json:"file_path,omitempty"`
	FileName    string `json:"file_name,omitempty"`
	Caption     string `json:"caption,omitempty"`
	Mime        string `json:"mime,omitempty"`
	PTT         bool   `json:"ptt,omitempty"`
	IsSticker   bool   `json:"is_sticker,omitempty"`
	IsAnimated  bool   `json:"is_animated,omitempty"`
	DurationSec int    `json:"duration_sec,omitempty"`
	Waveform    []int  `json:"waveform,omitempty"`

	// favorite_sticker
	StickerID string `json:"sticker_id,omitempty"`
	Width     uint32 `json:"width,omitempty"`
	Height    uint32 `json:"height,omitempty"`

	// mark_read
	MsgIDs []string `json:"msg_ids,omitempty"`

	// set_presence
	State string `json:"state,omitempty"`

	// download_media
	MsgID            string `json:"msg_id,omitempty"`
	DirectPath       string `json:"direct_path,omitempty"`
	MediaKeyB64      string `json:"media_key_b64,omitempty"`
	FileEncSHA256B64 string `json:"file_enc_sha256_b64,omitempty"`
	FileSHA256B64    string `json:"file_sha256_b64,omitempty"`
	FileLen          uint64 `json:"file_len,omitempty"`
	MediaType        string `json:"media_type,omitempty"`
}

// ReadCommand parses a single NDJSON command line.
func ReadCommand(line []byte) (*Command, error) {
	trimmed := bytes.TrimSpace(line)
	if len(trimmed) == 0 {
		return nil, errors.New("empty command line")
	}
	var cmd Command
	if err := json.Unmarshal(trimmed, &cmd); err != nil {
		return nil, fmt.Errorf("invalid command json: %w", err)
	}
	cmd.Cmd = strings.TrimSpace(cmd.Cmd)
	if cmd.Cmd == "" {
		return nil, errors.New("missing cmd field")
	}
	return &cmd, nil
}

// GroupParticipantRecord describes a member of a WhatsApp group chat.
type GroupParticipantRecord struct {
	JID     string `json:"jid"`
	Name    string `json:"name,omitempty"`
	Phone   string `json:"phone,omitempty"`
	IsAdmin bool   `json:"is_admin,omitempty"`
}

// ChatRecord represents full or partial chat metadata for chats_batch upserts.
// Pointer fields allow partial updates (e.g. Pin, Mute, Archive) without clobbering unrelated columns.
type ChatRecord struct {
	JID               string                   `json:"jid"`
	Name              string                   `json:"name,omitempty"`
	IsGroup           bool                     `json:"is_group,omitempty"`
	UnreadCount       *int                     `json:"unread_count,omitempty"`
	Pinned            *bool                    `json:"pinned,omitempty"`
	Archived          *bool                    `json:"archived,omitempty"`
	Muted             *bool                    `json:"muted,omitempty"`
	MutedUntilMs      *int64                   `json:"muted_until_ms,omitempty"`
	LastMsgID         string                   `json:"last_msg_id,omitempty"`
	LastMsgTsMs       int64                    `json:"last_msg_ts_ms,omitempty"`
	LastMsgText       string                   `json:"last_msg_text,omitempty"`
	LastMsgFromMe     bool                     `json:"last_msg_from_me,omitempty"`
	LastMsgStatus     string                   `json:"last_msg_status,omitempty"`
	LastMsgSenderName string                   `json:"last_msg_sender_name,omitempty"`
	LastMsgKind       string                   `json:"last_msg_kind,omitempty"`
	Topic             string                   `json:"topic,omitempty"`
	Participants      []GroupParticipantRecord `json:"participants,omitempty"`
	Favorite          *bool                    `json:"favorite,omitempty"`
	LinkedParentJID   string                   `json:"linked_parent_jid,omitempty"`
	IsCommunity       *bool                    `json:"is_community,omitempty"`
}

// MediaMeta holds display metadata and the minimal WhatsApp encryption descriptor
// needed to call download_media across app restarts.
type MediaMeta struct {
	MediaType        string `json:"media_type"` // image|video|audio|document|sticker
	Mime             string `json:"mime,omitempty"`
	FileName         string `json:"file_name,omitempty"`
	FileLen          uint64 `json:"file_len,omitempty"`
	Width            uint32 `json:"width,omitempty"`
	Height           uint32 `json:"height,omitempty"`
	DurationSec      uint32 `json:"duration_sec,omitempty"`
	PTT              bool   `json:"ptt,omitempty"`
	IsAnimated       bool   `json:"is_animated,omitempty"`
	Waveform         []int  `json:"waveform,omitempty"`
	DirectPath       string `json:"direct_path,omitempty"`
	MediaKeyB64      string `json:"media_key_b64,omitempty"`
	FileEncSHA256B64 string `json:"file_enc_sha256_b64,omitempty"`
	FileSHA256B64    string `json:"file_sha256_b64,omitempty"`
}

// MessageRecord represents a normalized WhatsApp message for both real-time and history sync events.
type MessageRecord struct {
	ID              string     `json:"id"`
	ChatJID         string     `json:"chat_jid"`
	SenderJID       string     `json:"sender_jid"`
	SenderName      string     `json:"sender_name,omitempty"`
	FromMe          bool       `json:"from_me"`
	TsMs            int64      `json:"ts_ms"`
	Kind            string     `json:"kind"` // text|image|video|audio|ptt|sticker|document|reaction|system|revoked|contact|location|poll
	Text            string     `json:"text,omitempty"`
	Caption         string     `json:"caption,omitempty"`
	ReplyToID       string     `json:"reply_to_id,omitempty"`
	ReplySenderName string     `json:"reply_sender_name,omitempty"`
	ReplyPreview    string     `json:"reply_preview,omitempty"`
	Media           *MediaMeta `json:"media,omitempty"`
	ThumbB64        string     `json:"thumb_b64,omitempty"`
	ExtraJSON       string     `json:"extra_json,omitempty"`
	Status          string     `json:"status,omitempty"` // error|pending|sent|delivered|read|played
	Edited          bool       `json:"edited,omitempty"`
	Forwarded       bool       `json:"forwarded,omitempty"`
	TargetID        string     `json:"target_id,omitempty"`
}

// StickerRecord describes a synced favorite/recent sticker from WhatsApp App State.
type StickerRecord struct {
	StickerID        string `json:"sticker_id"`
	Favorite         bool   `json:"favorite"`
	IsAnimated       bool   `json:"is_animated,omitempty"`
	Mime             string `json:"mime,omitempty"`
	Width            uint32 `json:"width,omitempty"`
	Height           uint32 `json:"height,omitempty"`
	FileLen          uint64 `json:"file_len,omitempty"`
	DirectPath       string `json:"direct_path,omitempty"`
	MediaKeyB64      string `json:"media_key_b64,omitempty"`
	FileEncSHA256B64 string `json:"file_enc_sha256_b64,omitempty"`
	FileSHA256B64    string `json:"file_sha256_b64,omitempty"`
	TsMs             int64  `json:"ts_ms,omitempty"`
}

// Stdout NDJSON events.

type PongEvent struct {
	Evt string `json:"evt"`
}

type StateEvent struct {
	Evt        string `json:"evt"`
	State      string `json:"state"` // connecting|connected|disconnected|qr|logged_out|stream_replaced|error
	SelfJID    string `json:"self_jid,omitempty"`
	PushName   string `json:"push_name,omitempty"`
	Reason     string `json:"reason,omitempty"`
	RolledBack bool   `json:"rolled_back,omitempty"`
}

type QREvent struct {
	Evt        string `json:"evt"`
	Code       string `json:"code"`
	TimeoutSec int    `json:"timeout_sec"`
}

type PairCodeEvent struct {
	Evt   string `json:"evt"`
	Code  string `json:"code,omitempty"`
	Error string `json:"error,omitempty"`
}

type ChatsBatchEvent struct {
	Evt   string       `json:"evt"`
	Chats []ChatRecord `json:"chats"`
}

type MessagesBatchEvent struct {
	Evt      string          `json:"evt"`
	Messages []MessageRecord `json:"messages"`
}

type MessageEvent struct {
	Evt     string        `json:"evt"`
	Message MessageRecord `json:"message"`
}

type ReactionEvent struct {
	Evt       string `json:"evt"`
	ChatJID   string `json:"chat_jid"`
	TargetID  string `json:"target_id"`
	SenderJID string `json:"sender_jid"`
	Emoji     string `json:"emoji"`
	FromMe    bool   `json:"from_me"`
	TsMs      int64  `json:"ts_ms"`
}

type ReceiptEvent struct {
	Evt       string   `json:"evt"`
	ChatJID   string   `json:"chat_jid"`
	SenderJID string   `json:"sender_jid,omitempty"`
	MsgIDs    []string `json:"msg_ids"`
	Status    string   `json:"status"` // delivered|read|played
	TsMs      int64    `json:"ts_ms"`
}

type PresenceEvent struct {
	Evt        string `json:"evt"`
	ChatJID    string `json:"chat_jid"`
	SenderJID  string `json:"sender_jid"`
	State      string `json:"state"` // composing|recording|paused|online|offline
	LastSeenMs int64  `json:"last_seen_ms,omitempty"`
}

type AckEvent struct {
	Evt              string `json:"evt"`
	ReqID            string `json:"req_id"`
	OK               bool   `json:"ok"`
	MsgID            string `json:"msg_id,omitempty"`
	JID              string `json:"jid,omitempty"`
	TsMs             int64  `json:"ts_ms,omitempty"`
	Error            string `json:"error,omitempty"`
	DirectPath       string `json:"direct_path,omitempty"`
	MediaKeyB64      string `json:"media_key_b64,omitempty"`
	FileEncSHA256B64 string `json:"file_enc_sha256_b64,omitempty"`
	FileSHA256B64    string `json:"file_sha256_b64,omitempty"`
	FileLength       uint64 `json:"file_length,omitempty"`
}

type MessageEditEvent struct {
	Evt         string `json:"evt"`
	ChatJID     string `json:"chat_jid"`
	TargetMsgID string `json:"target_msg_id"`
	Text        string `json:"text"`
	TsMs        int64  `json:"ts_ms,omitempty"`
}

type StarEvent struct {
	Evt     string `json:"evt"`
	ChatJID string `json:"chat_jid"`
	MsgID   string `json:"msg_id"`
	Starred bool   `json:"starred"`
}

type StickersSyncEvent struct {
	Evt      string          `json:"evt"`
	Stickers []StickerRecord `json:"stickers"`
}

type ContactRecord struct {
	JID   string `json:"jid"`
	Name  string `json:"name"`
	Phone string `json:"phone,omitempty"`
}

type ContactsListEvent struct {
	Evt      string          `json:"evt"`
	ReqID    string          `json:"req_id,omitempty"`
	Contacts []ContactRecord `json:"contacts"`
}

type CallLogEvent struct {
	Evt        string `json:"evt"`
	CallID     string `json:"call_id"`
	CallerJID  string `json:"caller_jid"`
	CallerName string `json:"caller_name,omitempty"`
	IsVideo    bool   `json:"is_video"`
	IsGroup    bool   `json:"is_group"`
	TsMs       int64  `json:"ts_ms"`
}

type StatusUpdateEvent struct {
	Evt        string `json:"evt"`
	StatusID   string `json:"status_id"`
	SenderJID  string `json:"sender_jid"`
	SenderName string `json:"sender_name,omitempty"`
	Text       string `json:"text,omitempty"`
	TsMs       int64  `json:"ts_ms"`
}

type ReadSelfEvent struct {
	Evt     string `json:"evt"`
	ChatJID string `json:"chat_jid"`
}

type DeleteForMeEvent struct {
	Evt     string `json:"evt"`
	ChatJID string `json:"chat_jid"`
	MsgID   string `json:"msg_id"`
}

type AvatarReadyEvent struct {
	Evt   string `json:"evt"`
	JID   string `json:"jid"`
	Path  string `json:"path,omitempty"`
	Error string `json:"error,omitempty"`
}

type MediaReadyEvent struct {
	Evt     string `json:"evt"`
	MsgID   string `json:"msg_id"`
	ChatJID string `json:"chat_jid,omitempty"`
	Path    string `json:"path,omitempty"`
	Mime    string `json:"mime,omitempty"`
	Error   string `json:"error,omitempty"`
}

type ErrorEvent struct {
	Evt   string `json:"evt"`
	Cmd   string `json:"cmd,omitempty"`
	ReqID string `json:"req_id,omitempty"`
	Error string `json:"error"`
}

// Emitter serializes events as single-line NDJSON to stdout safely across goroutines.
type Emitter struct {
	mu sync.Mutex
	w  *bufio.Writer
}

func NewEmitter(w io.Writer) *Emitter {
	return &Emitter{
		w: bufio.NewWriterSize(w, 64*1024),
	}
}

func (e *Emitter) WriteEvent(v any) error {
	data, err := json.Marshal(v)
	if err != nil {
		return err
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if _, err := e.w.Write(data); err != nil {
		return err
	}
	if err := e.w.WriteByte('\n'); err != nil {
		return err
	}
	return e.w.Flush()
}

func (e *Emitter) EmitPong() {
	_ = e.WriteEvent(PongEvent{Evt: "pong"})
}

func (e *Emitter) EmitState(state, selfJID, pushName, reason string) {
	_ = e.WriteEvent(StateEvent{
		Evt:      "state",
		State:    state,
		SelfJID:  selfJID,
		PushName: pushName,
		Reason:   reason,
	})
}

func (e *Emitter) EmitStateRolledBack(state, reason string) {
	_ = e.WriteEvent(StateEvent{
		Evt:        "state",
		State:      state,
		Reason:     reason,
		RolledBack: true,
	})
}

func (e *Emitter) EmitAck(reqID string, ok bool, msgID string, tsMs int64, errMsg string) {
	_ = e.WriteEvent(AckEvent{
		Evt:   "ack",
		ReqID: reqID,
		OK:    ok,
		MsgID: msgID,
		TsMs:  tsMs,
		Error: errMsg,
	})
}

func (e *Emitter) EmitError(cmd, reqID, errMsg string) {
	_ = e.WriteEvent(ErrorEvent{
		Evt:   "error",
		Cmd:   cmd,
		ReqID: reqID,
		Error: errMsg,
	})
}

func (e *Emitter) EmitChatsBatch(chats []ChatRecord) {
	if len(chats) == 0 {
		return
	}
	_ = e.WriteEvent(ChatsBatchEvent{
		Evt:   "chats_batch",
		Chats: chats,
	})
}

func (e *Emitter) EmitMessagesBatch(msgs []MessageRecord) {
	if len(msgs) == 0 {
		return
	}
	_ = e.WriteEvent(MessagesBatchEvent{
		Evt:      "messages_batch",
		Messages: msgs,
	})
}

func boolPtr(v bool) *bool    { return &v }
func intPtr(v int) *int       { return &v }
func int64Ptr(v int64) *int64 { return &v }

// stderrLogger implements waLog.Logger and writes strictly to stderr so stdout remains 100% valid NDJSON.
type stderrLogger struct {
	mu       *sync.Mutex
	out      io.Writer
	module   string
	minLevel int
}

const (
	logLevelDebug = 0
	logLevelInfo  = 1
	logLevelWarn  = 2
	logLevelError = 3
)

func parseLogLevel(level string) int {
	switch strings.ToUpper(strings.TrimSpace(level)) {
	case "DEBUG":
		return logLevelDebug
	case "INFO":
		return logLevelInfo
	case "ERROR":
		return logLevelError
	default:
		return logLevelWarn
	}
}

func newStderrLogger(module, minLevel string) waLog.Logger {
	return &stderrLogger{
		mu:       &sync.Mutex{},
		out:      os.Stderr,
		module:   module,
		minLevel: parseLogLevel(minLevel),
	}
}

func (l *stderrLogger) logf(level int, tag, msg string, args ...any) {
	if level < l.minLevel {
		return
	}
	ts := time.Now().Format("15:04:05.000")
	formatted := fmt.Sprintf(msg, args...)
	l.mu.Lock()
	_, _ = fmt.Fprintf(l.out, "%s [%s %s] %s\n", ts, l.module, tag, formatted)
	l.mu.Unlock()
}

func (l *stderrLogger) Debugf(msg string, args ...any) { l.logf(logLevelDebug, "DEBUG", msg, args...) }
func (l *stderrLogger) Infof(msg string, args ...any)  { l.logf(logLevelInfo, "INFO", msg, args...) }
func (l *stderrLogger) Warnf(msg string, args ...any)  { l.logf(logLevelWarn, "WARN", msg, args...) }
func (l *stderrLogger) Errorf(msg string, args ...any) { l.logf(logLevelError, "ERROR", msg, args...) }

func (l *stderrLogger) Sub(module string) waLog.Logger {
	subName := module
	if l.module != "" {
		subName = l.module + "/" + module
	}
	return &stderrLogger{
		mu:       l.mu,
		out:      l.out,
		module:   subName,
		minLevel: l.minLevel,
	}
}
