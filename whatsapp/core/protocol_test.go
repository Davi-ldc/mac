package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/proto/waSyncAction"
	"go.mau.fi/whatsmeow/proto/waWeb"
	"go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
)

func TestReadCommand(t *testing.T) {
	t.Run("valid send_text with reply", func(t *testing.T) {
		raw := []byte(`{"cmd":"send_text","req_id":"r1","chat_jid":"5511999999999@s.whatsapp.net","text":"hello","reply_to_id":"M1","reply_sender_jid":"5511888888888@s.whatsapp.net","reply_text":"hi"}`)
		cmd, err := ReadCommand(raw)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if cmd.Cmd != "send_text" || cmd.ReqID != "r1" || cmd.ReplyToID != "M1" || cmd.ReplyText != "hi" {
			t.Fatalf("unexpected parsed command: %+v", cmd)
		}
	})

	t.Run("rejects empty and malformed lines", func(t *testing.T) {
		for _, tc := range []string{"", "   ", "{bad json", `{"req_id":"r1"}`} {
			if _, err := ReadCommand([]byte(tc)); err == nil {
				t.Fatalf("expected error for input %q", tc)
			}
		}
	})

	t.Run("parses reconnect command and emits rolled_back state", func(t *testing.T) {
		cmd, err := ReadCommand([]byte(`{"cmd":"reconnect","data_dir":"/tmp/wa"}`))
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if cmd.Cmd != "reconnect" || cmd.DataDir != "/tmp/wa" {
			t.Fatalf("unexpected reconnect cmd: %+v", cmd)
		}
		var buf bytes.Buffer
		em := NewEmitter(&buf)
		em.EmitStateRolledBack("disconnected", "connect for qr: i/o timeout")
		var evt StateEvent
		if err := json.Unmarshal(bytes.TrimSpace(buf.Bytes()), &evt); err != nil {
			t.Fatalf("unmarshal state event: %v", err)
		}
		if evt.Evt != "state" || evt.State != "disconnected" || !evt.RolledBack || evt.Reason == "" {
			t.Fatalf("unexpected rolled_back state event: %+v", evt)
		}
	})
}

func TestEmitterConcurrencySafety(t *testing.T) {
	var buf bytes.Buffer
	emitter := NewEmitter(&buf)

	const workers = 16
	const perWorker = 50
	var wg sync.WaitGroup
	wg.Add(workers)
	for w := 0; w < workers; w++ {
		w := w
		go func() {
			defer wg.Done()
			for i := 0; i < perWorker; i++ {
				if err := emitter.WriteEvent(AckEvent{
					Evt:   "ack",
					ReqID: fmt.Sprintf("w%d-i%d", w, i),
					OK:    true,
					TsMs:  int64(i),
				}); err != nil {
					t.Errorf("WriteEvent failed: %v", err)
				}
			}
		}()
	}
	wg.Wait()

	scanner := bufio.NewScanner(&buf)
	seen := make(map[string]bool, workers*perWorker)
	count := 0
	for scanner.Scan() {
		line := scanner.Bytes()
		var evt AckEvent
		if err := json.Unmarshal(line, &evt); err != nil {
			t.Fatalf("corrupted NDJSON line %d (%q): %v", count, string(line), err)
		}
		if evt.Evt != "ack" || !evt.OK {
			t.Fatalf("unexpected event: %+v", evt)
		}
		seen[evt.ReqID] = true
		count++
	}
	if err := scanner.Err(); err != nil {
		t.Fatalf("scanner error: %v", err)
	}
	if count != workers*perWorker || len(seen) != workers*perWorker {
		t.Fatalf("expected %d unique lines, got count=%d unique=%d", workers*perWorker, count, len(seen))
	}
}

func TestExtractMessages(t *testing.T) {
	selfJID := "5511999999999@s.whatsapp.net"
	chatJID := types.NewJID("5511888888888", types.DefaultUserServer)
	ts := time.Unix(1700000000, 0)

	t.Run("plain text", func(t *testing.T) {
		evt := &events.Message{
			Info: types.MessageInfo{
				MessageSource: types.MessageSource{Chat: chatJID, Sender: chatJID, IsFromMe: false},
				ID:            "MSG-TEXT-1",
				PushName:      "Alice",
				Timestamp:     ts,
			},
			Message: &waE2E.Message{Conversation: proto.String("Hello world")},
		}
		rec, rxn := extractEventMessage(evt, selfJID, nil)
		if rxn != nil || rec == nil {
			t.Fatalf("unexpected result: rec=%+v rxn=%+v", rec, rxn)
		}
		if rec.Kind != "text" || rec.Text != "Hello world" || rec.SenderName != "Alice" || rec.TsMs != 1700000000000 {
			t.Fatalf("unexpected text record: %+v", rec)
		}
	})

	t.Run("extended text with quoted reply", func(t *testing.T) {
		evt := &events.Message{
			Info: types.MessageInfo{
				MessageSource: types.MessageSource{Chat: chatJID, Sender: chatJID},
				ID:            "MSG-REPLY-1",
				Timestamp:     ts,
			},
			Message: &waE2E.Message{
				ExtendedTextMessage: &waE2E.ExtendedTextMessage{
					Text: proto.String("Sounds good!"),
					ContextInfo: &waE2E.ContextInfo{
						StanzaID: proto.String("ORIG-123"),
						QuotedMessage: &waE2E.Message{
							Conversation: proto.String("Meet at 5pm?"),
						},
					},
				},
			},
		}
		rec, _ := extractEventMessage(evt, selfJID, nil)
		if rec == nil || rec.ReplyToID != "ORIG-123" || rec.ReplyPreview != "Meet at 5pm?" || rec.Text != "Sounds good!" {
			t.Fatalf("unexpected reply record: %+v", rec)
		}
	})

	t.Run("reaction emits ReactionEvent", func(t *testing.T) {
		evt := &events.Message{
			Info: types.MessageInfo{
				MessageSource: types.MessageSource{Chat: chatJID, Sender: chatJID, IsFromMe: false},
				ID:            "MSG-RXN-1",
				Timestamp:     ts,
			},
			Message: &waE2E.Message{
				ReactionMessage: &waE2E.ReactionMessage{
					Key:  &waCommon.MessageKey{ID: proto.String("TARGET-42")},
					Text: proto.String("👍"),
				},
			},
		}
		rec, rxn := extractEventMessage(evt, selfJID, nil)
		if rec != nil || rxn == nil {
			t.Fatalf("expected ReactionEvent, got rec=%+v rxn=%+v", rec, rxn)
		}
		if rxn.Evt != "reaction" || rxn.TargetID != "TARGET-42" || rxn.Emoji != "👍" || rxn.ChatJID != chatJID.String() {
			t.Fatalf("unexpected reaction event: %+v", rxn)
		}
	})

	t.Run("image media descriptor persists encryption fields and omits dead wire fields", func(t *testing.T) {
		mediaKey := []byte{1, 2, 3, 4}
		encHash := []byte{5, 6, 7, 8}
		fileHash := []byte{9, 10, 11, 12}
		thumb := []byte{0xff, 0xd8, 0xff}

		evt := &events.Message{
			Info: types.MessageInfo{
				MessageSource: types.MessageSource{Chat: chatJID, Sender: chatJID},
				ID:            "MSG-IMG-1",
				Timestamp:     ts,
			},
			Message: &waE2E.Message{
				ViewOnceMessageV2: &waE2E.FutureProofMessage{
					Message: &waE2E.Message{
						ImageMessage: &waE2E.ImageMessage{
							URL:           proto.String("https://mmg.whatsapp.net/v/t62/abc"),
							DirectPath:    proto.String("/v/t62/abc"),
							Mimetype:      proto.String("image/jpeg"),
							Caption:       proto.String("Sunset"),
							FileLength:    proto.Uint64(54321),
							Width:         proto.Uint32(1080),
							Height:        proto.Uint32(720),
							MediaKey:      mediaKey,
							FileEncSHA256: encHash,
							FileSHA256:    fileHash,
							JPEGThumbnail: thumb,
						},
					},
				},
			},
		}
		rec, _ := extractEventMessage(evt, selfJID, nil)
		if rec == nil || rec.Media == nil {
			t.Fatalf("expected image record, got rec=%+v", rec)
		}
		if rec.Kind != "image" || rec.Caption != "Sunset" || rec.Media.MediaType != "image" {
			t.Fatalf("unexpected image fields: %+v", rec)
		}
		if rec.Media.DirectPath != "/v/t62/abc" ||
			rec.Media.MediaKeyB64 != base64.StdEncoding.EncodeToString(mediaKey) ||
			rec.Media.FileEncSHA256B64 != base64.StdEncoding.EncodeToString(encHash) ||
			rec.Media.FileSHA256B64 != base64.StdEncoding.EncodeToString(fileHash) ||
			rec.Media.FileLen != 54321 {
			t.Fatalf("unexpected media descriptor: %+v", rec.Media)
		}

		// Verify dead wire fields are absent from JSON output.
		rawJSON, err := json.Marshal(rec.Media)
		if err != nil {
			t.Fatal(err)
		}
		for _, dead := range []string{"thumb_b64", "media_url", "animated", "gif_playback"} {
			if strings.Contains(string(rawJSON), dead) {
				t.Fatalf("dead media field %q found in JSON: %s", dead, string(rawJSON))
			}
		}
	})

	t.Run("ptt audio extracts duration and waveform", func(t *testing.T) {
		wave := []byte{0, 15, 62, 99, 41, 10}
		evt := &events.Message{
			Info: types.MessageInfo{
				MessageSource: types.MessageSource{Chat: chatJID, Sender: chatJID},
				ID:            "MSG-PTT-1",
				Timestamp:     ts,
			},
			Message: &waE2E.Message{
				AudioMessage: &waE2E.AudioMessage{
					Mimetype:   proto.String("audio/ogg; codecs=opus"),
					Seconds:    proto.Uint32(14),
					PTT:        proto.Bool(true),
					Waveform:   wave,
					DirectPath: proto.String("/v/t62/ptt"),
					MediaKey:   []byte{1, 1, 1},
				},
			},
		}
		rec, _ := extractEventMessage(evt, selfJID, nil)
		if rec == nil || rec.Media == nil {
			t.Fatalf("expected ptt record, got %+v", rec)
		}
		if rec.Kind != "ptt" || !rec.Media.PTT || rec.Media.DurationSec != 14 || rec.Media.MediaType != "audio" {
			t.Fatalf("unexpected ptt metadata: %+v", rec)
		}
		if len(rec.Media.Waveform) != len(wave) || rec.Media.Waveform[3] != 99 {
			t.Fatalf("unexpected waveform: %+v", rec.Media.Waveform)
		}
	})

	t.Run("revoke message targets original ID", func(t *testing.T) {
		evt := &events.Message{
			Info: types.MessageInfo{
				MessageSource: types.MessageSource{Chat: chatJID, Sender: chatJID},
				ID:            "MSG-REVOKE-WRAPPER",
				Timestamp:     ts,
			},
			Message: &waE2E.Message{
				ProtocolMessage: &waE2E.ProtocolMessage{
					Type: waE2E.ProtocolMessage_REVOKE.Enum(),
					Key:  &waCommon.MessageKey{ID: proto.String("ORIG-DEL-99")},
				},
			},
		}
		rec, _ := extractEventMessage(evt, selfJID, nil)
		if rec == nil || rec.Kind != "revoked" || rec.ID != "ORIG-DEL-99" || rec.TargetID != "ORIG-DEL-99" {
			t.Fatalf("unexpected revoke record: %+v", rec)
		}
	})

	t.Run("edited message extracts updated text, original target ID, and zero ts_ms", func(t *testing.T) {
		evt := &events.Message{
			Info: types.MessageInfo{
				MessageSource: types.MessageSource{Chat: chatJID, Sender: chatJID},
				ID:            "MSG-EDIT-WRAPPER",
				Timestamp:     ts,
			},
			Message: &waE2E.Message{
				EditedMessage: &waE2E.FutureProofMessage{
					Message: &waE2E.Message{
						ProtocolMessage: &waE2E.ProtocolMessage{
							Type: waE2E.ProtocolMessage_MESSAGE_EDIT.Enum(),
							Key:  &waCommon.MessageKey{ID: proto.String("ORIG-EDIT-77")},
							EditedMessage: &waE2E.Message{
								Conversation: proto.String("Updated message text"),
							},
						},
					},
				},
			},
		}
		rec, _ := extractEventMessage(evt, selfJID, nil)
		if rec == nil || !rec.Edited || rec.ID != "ORIG-EDIT-77" || rec.TargetID != "ORIG-EDIT-77" || rec.Text != "Updated message text" || rec.TsMs != 0 {
			t.Fatalf("unexpected edit record: %+v", rec)
		}
	})
}

func TestHistorySyncTwoPassStreaming(t *testing.T) {
	// 123 conversations -> 3 chats_batch events (50, 50, 23).
	// 123 * 4 = 492 messages -> 3 messages_batch events (200, 200, 92).
	// Plus embedded reactions emitted immediately in Pass 2, and zero history_sync_progress events.
	const totalChats = 123
	const msgsPerChat = 4

	convs := make([]*waHistorySync.Conversation, 0, totalChats+1)
	convs = append(convs, &waHistorySync.Conversation{
		ID: proto.String("status@broadcast"),
	})

	for c := 0; c < totalChats; c++ {
		chatID := fmt.Sprintf("551190000%04d@s.whatsapp.net", c)
		msgs := make([]*waHistorySync.HistorySyncMsg, 0, msgsPerChat)
		for m := 0; m < msgsPerChat; m++ {
			msgID := fmt.Sprintf("H-%d-%d", c, m)
			wm := &waWeb.WebMessageInfo{
				Key: &waCommon.MessageKey{
					RemoteJID: proto.String(chatID),
					FromMe:    proto.Bool(m%2 == 0),
					ID:        proto.String(msgID),
				},
				MessageTimestamp: proto.Uint64(uint64(1700000000 + c*10 + m)),
				Status:           waWeb.WebMessageInfo_READ.Enum(),
				Message: &waE2E.Message{
					Conversation: proto.String(fmt.Sprintf("msg %d-%d", c, m)),
				},
			}
			if c == 0 && m == 1 {
				wm.Reactions = []*waWeb.Reaction{{
					Key:               &waCommon.MessageKey{FromMe: proto.Bool(false)},
					Text:              proto.String("🔥"),
					SenderTimestampMS: proto.Int64(1700000009000),
				}}
			}
			msgs = append(msgs, &waHistorySync.HistorySyncMsg{Message: wm})
		}
		convs = append(convs, &waHistorySync.Conversation{
			ID:               proto.String(chatID),
			Name:             proto.String(fmt.Sprintf("Chat %d", c)),
			UnreadCount:      proto.Uint32(uint32(c % 5)),
			Pinned:           proto.Uint32(uint32(c % 2)),
			Archived:         proto.Bool(c%3 == 0),
			MuteEndTime:      proto.Uint64(uint64(1700500000)),
			LastMsgTimestamp: proto.Uint64(uint64(1700000000 + c*10 + msgsPerChat - 1)),
			Messages:         msgs,
		})
	}

	hs := &waHistorySync.HistorySync{
		SyncType:      waHistorySync.HistorySync_INITIAL_BOOTSTRAP.Enum(),
		ChunkOrder:    proto.Uint32(1),
		Progress:      proto.Uint32(100),
		Conversations: convs,
	}

	var buf bytes.Buffer
	emitter := NewEmitter(&buf)

	processHistorySync(hs, "5511999999999@s.whatsapp.net", emitter, nil)

	var chatBatchSizes []int
	var msgBatchSizes []int
	var reactionCount int
	var seenProgress bool
	var seenPass2BeforePass1Done bool

	scanner := bufio.NewScanner(&buf)
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for scanner.Scan() {
		rawLine := scanner.Bytes()
		var envelope struct {
			Evt string `json:"evt"`
		}
		if err := json.Unmarshal(rawLine, &envelope); err != nil {
			t.Fatalf("invalid json emitted: %v", err)
		}
		switch envelope.Evt {
		case "chats_batch":
			if len(msgBatchSizes) > 0 || reactionCount > 0 {
				seenPass2BeforePass1Done = true
			}
			if strings.Contains(string(rawLine), "pinned_ts_ms") {
				t.Fatalf("dead field pinned_ts_ms found in chats_batch: %s", string(rawLine))
			}
			var ev ChatsBatchEvent
			if err := json.Unmarshal(rawLine, &ev); err != nil {
				t.Fatalf("unmarshal chats_batch: %v", err)
			}
			chatBatchSizes = append(chatBatchSizes, len(ev.Chats))
		case "messages_batch":
			var ev MessagesBatchEvent
			if err := json.Unmarshal(rawLine, &ev); err != nil {
				t.Fatalf("unmarshal messages_batch: %v", err)
			}
			msgBatchSizes = append(msgBatchSizes, len(ev.Messages))
		case "reaction":
			var ev ReactionEvent
			if err := json.Unmarshal(rawLine, &ev); err != nil {
				t.Fatalf("unmarshal reaction: %v", err)
			}
			if ev.TargetID != "H-0-1" || ev.Emoji != "🔥" {
				t.Fatalf("unexpected history reaction: %+v", ev)
			}
			reactionCount++
		case "history_sync_progress":
			seenProgress = true
		}
	}
	if err := scanner.Err(); err != nil {
		t.Fatalf("scanner err: %v", err)
	}

	if seenPass2BeforePass1Done {
		t.Fatalf("expected all chats_batch events before messages_batch and reactions")
	}
	wantChatSizes := []int{50, 50, 23}
	if fmt.Sprint(chatBatchSizes) != fmt.Sprint(wantChatSizes) {
		t.Fatalf("chat batch sizes = %v, want %v", chatBatchSizes, wantChatSizes)
	}
	wantMsgSizes := []int{200, 200, 92}
	if fmt.Sprint(msgBatchSizes) != fmt.Sprint(wantMsgSizes) {
		t.Fatalf("msg batch sizes = %v, want %v", msgBatchSizes, wantMsgSizes)
	}
	if reactionCount != 1 {
		t.Fatalf("expected 1 reaction event, got %d", reactionCount)
	}
	if seenProgress {
		t.Fatalf("history_sync_progress should no longer be emitted")
	}
}

func TestSafeFilenamesAndPathValidation(t *testing.T) {
	t.Run("avatar filename is deterministic and safe", func(t *testing.T) {
		a1 := SafeAvatarFilename("5511999999999@s.whatsapp.net")
		a2 := SafeAvatarFilename("5511999999999@s.whatsapp.net")
		a3 := SafeAvatarFilename("../etc/passwd")
		if a1 != a2 {
			t.Fatalf("avatar hash not deterministic: %s vs %s", a1, a2)
		}
		if !strings.HasSuffix(a1, ".jpg") || strings.ContainsAny(a1, "/\\@:") {
			t.Fatalf("unsafe avatar filename: %s", a1)
		}
		if strings.Contains(a3, "..") || strings.Contains(a3, "/") || !strings.HasSuffix(a3, ".jpg") {
			t.Fatalf("unsafe traversal avatar filename: %s", a3)
		}
	})

	t.Run("media filename preserves safe msg_id and hashes traversal attempts", func(t *testing.T) {
		safe := SafeMediaFilename("3EB0C767D097B7C7", "audio/ogg; codecs=opus", "audio")
		if safe != "3EB0C767D097B7C7.ogg" {
			t.Fatalf("unexpected safe media filename: %s", safe)
		}
		unsafe1 := SafeMediaFilename("../../etc/passwd", "image/jpeg", "image")
		unsafe2 := SafeMediaFilename("../other/passwd", "image/jpeg", "image")
		if strings.Contains(unsafe1, "..") || strings.Contains(unsafe1, "/") || !strings.HasSuffix(unsafe1, ".jpg") {
			t.Fatalf("traversal leaked into filename: %s", unsafe1)
		}
		if unsafe1 == unsafe2 {
			t.Fatalf("distinct unsafe IDs collided: %s", unsafe1)
		}
	})

	t.Run("ValidatePathWithinDir blocks directory escape and symlinks", func(t *testing.T) {
		base := t.TempDir()
		canonBase, err := filepath.EvalSymlinks(base)
		if err != nil {
			t.Fatal(err)
		}
		okPath, err := ValidatePathWithinDir(base, filepath.Join(base, "file.jpg"))
		if err != nil || !strings.HasPrefix(okPath, canonBase) {
			t.Fatalf("expected valid path inside canonBase=%q, got path=%q err=%v", canonBase, okPath, err)
		}
		if _, err := ValidatePathWithinDir(base, filepath.Join(base, "..", "escape.jpg")); err == nil {
			t.Fatalf("expected error for escaping path")
		}
		if _, err := ValidatePathWithinDir(base, base); err == nil {
			t.Fatalf("expected error for base dir itself")
		}

		outsideDir := t.TempDir()
		outsideFile := filepath.Join(outsideDir, "secret.txt")
		if err := os.WriteFile(outsideFile, []byte("secret"), 0o600); err != nil {
			t.Fatal(err)
		}
		symTarget := filepath.Join(base, "link.jpg")
		if err := os.Symlink(outsideFile, symTarget); err != nil {
			t.Fatal(err)
		}
		if _, err := ValidatePathWithinDir(base, symTarget); err == nil {
			t.Fatalf("expected error for symlink target escaping base")
		}

		symDirOut := filepath.Join(base, "dirlink_out")
		if err := os.Symlink(outsideDir, symDirOut); err != nil {
			t.Fatal(err)
		}
		if _, err := ValidatePathWithinDir(base, filepath.Join(symDirOut, "file.jpg")); err == nil {
			t.Fatalf("expected error for symlink parent dir escaping base")
		}

		realSub := filepath.Join(base, "real_sub")
		if err := os.MkdirAll(realSub, 0o700); err != nil {
			t.Fatal(err)
		}
		symDirIn := filepath.Join(base, "dirlink_in")
		if err := os.Symlink(realSub, symDirIn); err != nil {
			t.Fatal(err)
		}
		if _, err := ValidatePathWithinDir(base, filepath.Join(symDirIn, "file.jpg")); err == nil {
			t.Fatalf("expected error for symlink component inside base")
		}
	})

	t.Run("ValidateUploadFilePath and readUploadFile enforce identical checks", func(t *testing.T) {
		dir := t.TempDir()
		if _, _, err := ValidateUploadFilePath(dir); err == nil {
			t.Fatalf("expected error for directory upload")
		}
		if _, _, err := readUploadFile(dir); err == nil {
			t.Fatalf("expected readUploadFile error for directory upload")
		}
		if _, _, err := readUploadFile("bad\x00path"); err == nil {
			t.Fatalf("expected error for null byte path")
		}
		emptyFile := filepath.Join(dir, "empty.txt")
		if err := os.WriteFile(emptyFile, nil, 0o600); err != nil {
			t.Fatal(err)
		}
		if _, _, err := ValidateUploadFilePath(emptyFile); err == nil {
			t.Fatalf("expected error for empty file")
		}
		if _, _, err := readUploadFile(emptyFile); err == nil {
			t.Fatalf("expected readUploadFile error for empty file")
		}
		validFile := filepath.Join(dir, "hello.txt")
		if err := os.WriteFile(validFile, []byte("hi"), 0o600); err != nil {
			t.Fatal(err)
		}
		got, size, err := ValidateUploadFilePath(validFile)
		if err != nil || got != validFile || size != 2 {
			t.Fatalf("unexpected valid upload result: path=%q size=%d err=%v", got, size, err)
		}
		gotRead, data, err := readUploadFile(validFile)
		if err != nil || gotRead != validFile || string(data) != "hi" {
			t.Fatalf("unexpected readUploadFile result: path=%q data=%q err=%v", gotRead, string(data), err)
		}
	})
}

func TestStdinLoopPingTrimAndErrors(t *testing.T) {
	input := strings.Join([]string{
		`{"cmd":"ping"}`,
		`not-json`,
		`{"cmd":"unknown_cmd","req_id":"req-9"}`,
		`{"cmd":"trim","req_id":"trim-1"}`,
		``,
	}, "\n") + "\n"

	var out bytes.Buffer
	app := NewApp(context.Background(), &out, newStderrLogger("test", "ERROR"))
	app.RunStdinLoop(strings.NewReader(input))
	app.Shutdown()

	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 4 {
		t.Fatalf("expected 4 output events, got %d: %q", len(lines), out.String())
	}

	var pong PongEvent
	if err := json.Unmarshal([]byte(lines[0]), &pong); err != nil || pong.Evt != "pong" {
		t.Fatalf("line 0 expected pong, got %q", lines[0])
	}
	var errEvt ErrorEvent
	if err := json.Unmarshal([]byte(lines[1]), &errEvt); err != nil || errEvt.Evt != "error" {
		t.Fatalf("line 1 expected error event, got %q", lines[1])
	}
	var ack AckEvent
	if err := json.Unmarshal([]byte(lines[2]), &ack); err != nil || ack.Evt != "ack" || ack.ReqID != "req-9" || ack.OK {
		t.Fatalf("line 2 expected failed ack for unknown_cmd, got %q", lines[2])
	}
	var trimAck AckEvent
	if err := json.Unmarshal([]byte(lines[3]), &trimAck); err != nil || trimAck.Evt != "ack" || trimAck.ReqID != "trim-1" || !trimAck.OK {
		t.Fatalf("line 3 expected ok ack for trim, got %q", lines[3])
	}
}

func TestBuildTextMessageAndPhoneClean(t *testing.T) {
	if got := cleanPhoneNumber("+55 (11) 99999-8888"); got != "5511999998888" {
		t.Fatalf("cleanPhoneNumber = %q", got)
	}
	plain := buildTextMessage("hi", "", "", "")
	if plain.GetConversation() != "hi" || plain.GetExtendedTextMessage() != nil {
		t.Fatalf("expected Conversation message, got %+v", plain)
	}
	reply := buildTextMessage("sure", "MSG-1", "5511999999999:12@s.whatsapp.net", "going?")
	ext := reply.GetExtendedTextMessage()
	if ext == nil || ext.GetText() != "sure" || ext.GetContextInfo().GetStanzaID() != "MSG-1" ||
		ext.GetContextInfo().GetParticipant() != "5511999999999@s.whatsapp.net" ||
		ext.GetContextInfo().GetQuotedMessage().GetConversation() != "going?" {
		t.Fatalf("unexpected reply message: %+v", reply)
	}
}

func TestSQLiteSingleConnStoreAndTrim(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "Application Support", "WhatsApp Native")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	dbPath := filepath.Join(dir, "wa-device.sqlite")
	db, container, err := openSQLiteStore(context.Background(), dbPath, newStderrLogger("db-test", "ERROR"))
	if err != nil {
		t.Fatalf("openSQLiteStore failed: %v", err)
	}
	defer closeStore(container, db)

	if got := db.Stats().MaxOpenConnections; got != 1 {
		t.Fatalf("expected MaxOpenConnections=1, got %d", got)
	}

	var fk int
	if err := db.QueryRow("PRAGMA foreign_keys").Scan(&fk); err != nil || fk != 1 {
		t.Fatalf("expected foreign_keys=1, got %d err=%v", fk, err)
	}
	var journal string
	if err := db.QueryRow("PRAGMA journal_mode").Scan(&journal); err != nil || strings.ToLower(journal) != "wal" {
		t.Fatalf("expected journal_mode=wal, got %q err=%v", journal, err)
	}
	var syncMode int
	if err := db.QueryRow("PRAGMA synchronous").Scan(&syncMode); err != nil || syncMode != 1 {
		t.Fatalf("expected synchronous=1 (NORMAL), got %d err=%v", syncMode, err)
	}
	var cacheSize int
	if err := db.QueryRow("PRAGMA cache_size").Scan(&cacheSize); err != nil || cacheSize != -512 {
		t.Fatalf("expected cache_size=-512, got %d err=%v", cacheSize, err)
	}
	var mmapSize int
	if err := db.QueryRow("PRAGMA mmap_size").Scan(&mmapSize); err != nil || mmapSize != 0 {
		t.Fatalf("expected mmap_size=0, got %d err=%v", mmapSize, err)
	}

	dev, err := container.GetFirstDevice(context.Background())
	if err != nil || dev == nil {
		t.Fatalf("GetFirstDevice failed: dev=%v err=%v", dev, err)
	}
	if _, err := os.Stat(dbPath); err != nil {
		t.Fatalf("expected sqlite database at %s: %v", dbPath, err)
	}

	// Verify trim runs PRAGMA wal_checkpoint(PASSIVE) and PRAGMA shrink_memory against an open sqlDB.
	var out bytes.Buffer
	app := NewApp(context.Background(), &out, newStderrLogger("trim-test", "ERROR"))
	app.mu.Lock()
	app.sqlDB = db
	app.container = container
	app.sessionCtx = app.ctx
	app.mu.Unlock()

	app.handleTrim(&Command{Cmd: "trim", ReqID: "t-open"})
	var ack AckEvent
	if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &ack); err != nil || !ack.OK || ack.ReqID != "t-open" {
		t.Fatalf("expected ok ack for trim with open sqlDB, got %q err=%v", out.String(), err)
	}

	// Clear app references before Shutdown so deferred closeStore owns cleanup cleanly.
	app.mu.Lock()
	app.sqlDB = nil
	app.container = nil
	app.mu.Unlock()
	app.Shutdown()
}

func TestHandleEventsReceiptPresenceAndMetadata(t *testing.T) {
	var out bytes.Buffer
	app := NewApp(context.Background(), &out, newStderrLogger("evt-test", "ERROR"))
	defer app.Shutdown()

	chatJID := types.NewJID("5511888888888", types.DefaultUserServer)
	groupJID := types.NewJID("120363000000000000", types.GroupServer)
	ts := time.Unix(1700000500, 0)

	app.handleEvent(&events.Receipt{
		MessageSource: types.MessageSource{Chat: chatJID, Sender: chatJID},
		MessageIDs:    []types.MessageID{"M1", "M2"},
		Timestamp:     ts,
		Type:          types.ReceiptTypeRead,
	})
	app.handleEvent(&events.ChatPresence{
		MessageSource: types.MessageSource{Chat: chatJID, Sender: chatJID},
		State:         types.ChatPresenceComposing,
		Media:         types.ChatPresenceMediaAudio,
	})
	app.handleEvent(&events.Presence{
		From:        chatJID,
		Unavailable: true,
		LastSeen:    ts,
	})
	app.handleEvent(&events.Pin{
		JID:       chatJID,
		Timestamp: ts,
		Action:    &waSyncAction.PinAction{Pinned: proto.Bool(true)},
	})
	app.handleEvent(&events.Mute{
		JID:    chatJID,
		Action: &waSyncAction.MuteAction{Muted: proto.Bool(true), MuteEndTimestamp: proto.Int64(-1)},
	})
	app.handleEvent(&events.Archive{
		JID:    chatJID,
		Action: &waSyncAction.ArchiveChatAction{Archived: proto.Bool(true)},
	})
	app.handleEvent(&events.MarkChatAsRead{
		JID:    chatJID,
		Action: &waSyncAction.MarkChatAsReadAction{Read: proto.Bool(true)},
	})
	app.handleEvent(&events.GroupInfo{
		JID:  groupJID,
		Name: &types.GroupName{Name: "Engineering"},
	})
	app.handleEvent(&events.StreamReplaced{})

	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 9 {
		t.Fatalf("expected 9 emitted events, got %d:\n%s", len(lines), out.String())
	}

	var rcpt ReceiptEvent
	if err := json.Unmarshal([]byte(lines[0]), &rcpt); err != nil || rcpt.Evt != "receipt" || rcpt.Status != "read" || len(rcpt.MsgIDs) != 2 {
		t.Fatalf("unexpected receipt event: %s", lines[0])
	}
	var cp PresenceEvent
	if err := json.Unmarshal([]byte(lines[1]), &cp); err != nil || cp.Evt != "presence" || cp.State != "recording" {
		t.Fatalf("unexpected chat presence event: %s", lines[1])
	}
	var pr PresenceEvent
	if err := json.Unmarshal([]byte(lines[2]), &pr); err != nil || pr.Evt != "presence" || pr.State != "offline" || pr.LastSeenMs != ts.UnixMilli() {
		t.Fatalf("unexpected presence event: %s", lines[2])
	}

	// Verify partial chat updates omit unrelated pointer fields and removed pinned_ts_ms.
	var pinRaw map[string]any
	if err := json.Unmarshal([]byte(lines[3]), &pinRaw); err != nil {
		t.Fatal(err)
	}
	pinChats := pinRaw["chats"].([]any)
	pinChat := pinChats[0].(map[string]any)
	if pinChat["pinned"] != true {
		t.Fatalf("expected pinned=true, got %+v", pinChat)
	}
	if _, hasUnread := pinChat["unread_count"]; hasUnread {
		t.Fatalf("partial pin update should omit unread_count: %+v", pinChat)
	}
	if _, hasPinnedTs := pinChat["pinned_ts_ms"]; hasPinnedTs {
		t.Fatalf("dead field pinned_ts_ms should not be emitted: %+v", pinChat)
	}

	var muteBatch ChatsBatchEvent
	if err := json.Unmarshal([]byte(lines[4]), &muteBatch); err != nil || muteBatch.Chats[0].MutedUntilMs == nil || *muteBatch.Chats[0].MutedUntilMs != -1 {
		t.Fatalf("unexpected mute batch: %s", lines[4])
	}
	var archBatch ChatsBatchEvent
	if err := json.Unmarshal([]byte(lines[5]), &archBatch); err != nil || archBatch.Chats[0].Archived == nil || !*archBatch.Chats[0].Archived {
		t.Fatalf("unexpected archive batch: %s", lines[5])
	}
	var readBatch ChatsBatchEvent
	if err := json.Unmarshal([]byte(lines[6]), &readBatch); err != nil || readBatch.Chats[0].UnreadCount == nil || *readBatch.Chats[0].UnreadCount != 0 {
		t.Fatalf("unexpected mark_read batch: %s", lines[6])
	}
	var grpBatch ChatsBatchEvent
	if err := json.Unmarshal([]byte(lines[7]), &grpBatch); err != nil || grpBatch.Chats[0].Name != "Engineering" || !grpBatch.Chats[0].IsGroup {
		t.Fatalf("unexpected group batch: %s", lines[7])
	}
	var sr StateEvent
	if err := json.Unmarshal([]byte(lines[8]), &sr); err != nil || sr.Evt != "state" || sr.State != "stream_replaced" {
		t.Fatalf("unexpected stream_replaced state event: %s", lines[8])
	}
}

func TestMediaSecurityAndPureGoQuarantine(t *testing.T) {
	t.Run("strict extension allowlist rejects dangerous MIME types to .bin", func(t *testing.T) {
		cases := []struct {
			mime      string
			mediaType string
			wantExt   string
		}{
			{"image/jpeg", "image", ".jpg"},
			{"image/png", "image", ".png"},
			{"image/webp", "sticker", ".webp"},
			{"image/gif", "image", ".gif"},
			{"image/heic", "image", ".heic"},
			{"video/mp4", "video", ".mp4"},
			{"video/quicktime", "video", ".mov"},
			{"video/webm", "video", ".webm"},
			{"audio/ogg; codecs=opus", "ptt", ".ogg"},
			{"audio/opus", "audio", ".opus"},
			{"audio/mpeg", "audio", ".mp3"},
			{"audio/mp4", "audio", ".m4a"},
			{"audio/wav", "audio", ".wav"},
			{"audio/aac", "audio", ".aac"},
			{"application/pdf", "document", ".pdf"},
			{"text/plain", "document", ".txt"},
			{"text/csv", "document", ".csv"},
			{"application/msword", "document", ".doc"},
			{"application/vnd.openxmlformats-officedocument.wordprocessingml.document", "document", ".docx"},
			{"application/vnd.ms-excel", "document", ".xls"},
			{"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "document", ".xlsx"},
			{"application/vnd.ms-powerpoint", "document", ".ppt"},
			{"application/vnd.openxmlformats-officedocument.presentationml.presentation", "document", ".pptx"},
			{"application/zip", "document", ".zip"},
			{"text/vcard", "document", ".vcf"},
			{"text/calendar", "document", ".ics"},
			{"application/x-sh", "document", ".bin"},
			{"text/x-shellscript", "document", ".bin"},
			{"application/x-apple-diskimage", "document", ".bin"},
			{"text/html", "document", ".bin"},
			{"application/javascript", "document", ".bin"},
			{"application/x-executable", "document", ".bin"},
			{"application/octet-stream", "document", ".bin"},
			{"", "image", ".jpg"},
			{"", "sticker", ".webp"},
			{"", "video", ".mp4"},
			{"", "ptt", ".ogg"},
			{"", "document", ".bin"},
		}
		for _, tc := range cases {
			got := extensionForMedia(tc.mime, tc.mediaType)
			if got != tc.wantExt {
				t.Fatalf("extensionForMedia(%q, %q) = %q, want %q", tc.mime, tc.mediaType, got, tc.wantExt)
			}
		}
	})

	t.Run("writeFileAtomic applies 0600 permissions and pure-Go com.apple.quarantine xattr without following symlinks", func(t *testing.T) {
		dir := t.TempDir()
		dst := filepath.Join(dir, "sample.pdf")
		if err := writeFileAtomic(dst, []byte("%PDF-1.7 test")); err != nil {
			t.Fatalf("writeFileAtomic failed: %v", err)
		}
		info, err := os.Stat(dst)
		if err != nil {
			t.Fatal(err)
		}
		if perm := info.Mode().Perm(); perm != 0o600 {
			t.Fatalf("expected file mode 0600, got %#o", perm)
		}
		q, err := readQuarantineXattr(dst)
		if err != nil {
			t.Fatalf("expected com.apple.quarantine xattr, got err: %v", err)
		}
		if !strings.HasPrefix(q, "0081;") || !strings.HasSuffix(q, ";WhatsApp Native;") {
			t.Fatalf("unexpected quarantine xattr value: %q", q)
		}

		// Verify unix.Lsetxattr uses XATTR_NOFOLLOW and does not tag the symlink target.
		target := filepath.Join(dir, "plain.txt")
		if err := os.WriteFile(target, []byte("plain"), 0o600); err != nil {
			t.Fatal(err)
		}
		link := filepath.Join(dir, "link.txt")
		if err := os.Symlink(target, link); err != nil {
			t.Fatal(err)
		}
		if err := applyQuarantineXattr(link); err != nil {
			t.Fatalf("applyQuarantineXattr on symlink failed: %v", err)
		}
		if qTarget, err := readQuarantineXattr(target); err == nil && qTarget != "" {
			t.Fatalf("expected symlink target to remain untagged (XATTR_NOFOLLOW), got %q", qTarget)
		}
	})

	t.Run("decodeOptionalB64 returns nil slice for empty input", func(t *testing.T) {
		b, err := decodeOptionalB64("")
		if err != nil || b != nil {
			t.Fatalf("expected (nil, nil) for empty b64, got (%#v, %v)", b, err)
		}
		b2, err := decodeOptionalB64("   ")
		if err != nil || b2 != nil {
			t.Fatalf("expected (nil, nil) for whitespace b64, got (%#v, %v)", b2, err)
		}
		b3, err := decodeOptionalB64(base64.StdEncoding.EncodeToString([]byte{1, 2, 3}))
		if err != nil || len(b3) != 3 {
			t.Fatalf("expected 3 decoded bytes, got (%#v, %v)", b3, err)
		}
	})

	t.Run("avatar URL validation restricts to HTTPS WhatsApp/CDN hosts", func(t *testing.T) {
		good := []string{
			"https://pps.whatsapp.net/v/t61/pic.jpg",
			"https://scontent.xx.fbcdn.net/v/pic.jpg",
			"https://scontent-gru1-1.cdninstagram.com/v/pic.jpg",
		}
		for _, raw := range good {
			u, err := parseAndValidateAvatarURLForTest(raw)
			if err != nil || u == nil {
				t.Fatalf("expected valid avatar url %q, got err=%v", raw, err)
			}
		}
		bad := []string{
			"http://pps.whatsapp.net/v/pic.jpg",
			"https://evil.example.com/pic.jpg",
			"https://whatsapp.net.evil.com/pic.jpg",
			"https://pps.whatsapp.net:8443/pic.jpg",
			"file:///etc/passwd",
		}
		for _, raw := range bad {
			if _, err := parseAndValidateAvatarURLForTest(raw); err == nil {
				t.Fatalf("expected error for disallowed avatar url %q", raw)
			}
		}
	})

	t.Run("DownloadMedia rejects oversized FileLen, symlink destination, and missing direct_path", func(t *testing.T) {
		dir := t.TempDir()
		mm, err := NewMediaManager(dir)
		if err != nil {
			t.Fatal(err)
		}

		var buf bytes.Buffer
		emitter := NewEmitter(&buf)
		mm.DownloadMedia(context.Background(), nil, emitter, &Command{
			MsgID:     "BIG-1",
			ChatJID:   "5511888888888@s.whatsapp.net",
			FileLen:   maxDownloadFileBytes + 1,
			MediaType: "video",
		})
		var ev MediaReadyEvent
		if err := json.Unmarshal(bytes.TrimSpace(buf.Bytes()), &ev); err != nil {
			t.Fatal(err)
		}
		if ev.Error == "" {
			t.Fatalf("expected oversized download error, got %+v", ev)
		}

		outside := filepath.Join(t.TempDir(), "outside.jpg")
		if err := os.WriteFile(outside, []byte("x"), 0o600); err != nil {
			t.Fatal(err)
		}
		symDst := filepath.Join(mm.filesDir, SafeMediaFilename("SYM-1", "image/jpeg", "image"))
		if err := os.Symlink(outside, symDst); err != nil {
			t.Fatal(err)
		}
		buf.Reset()
		mm.DownloadMedia(context.Background(), nil, emitter, &Command{
			MsgID:     "SYM-1",
			ChatJID:   "5511888888888@s.whatsapp.net",
			Mime:      "image/jpeg",
			MediaType: "image",
		})
		ev = MediaReadyEvent{}
		if err := json.Unmarshal(bytes.TrimSpace(buf.Bytes()), &ev); err != nil {
			t.Fatal(err)
		}
		if ev.Error == "" || ev.Path != "" {
			t.Fatalf("expected symlink rejection error, got %+v", ev)
		}

		buf.Reset()
		mm.DownloadMedia(context.Background(), nil, emitter, &Command{
			MsgID:     "NO-PATH-1",
			ChatJID:   "5511888888888@s.whatsapp.net",
			Mime:      "image/jpeg",
			MediaType: "image",
		})
		ev = MediaReadyEvent{}
		if err := json.Unmarshal(bytes.TrimSpace(buf.Bytes()), &ev); err != nil {
			t.Fatal(err)
		}
		if ev.Error == "" || !strings.Contains(ev.Error, "direct_path") {
			t.Fatalf("expected missing direct_path error, got %+v", ev)
		}
	})

	t.Run("mediaInflightKey isolates identical msg_ids across chats", func(t *testing.T) {
		k1 := mediaInflightKey("5511111111111@s.whatsapp.net", "SAME-ID")
		k2 := mediaInflightKey("5522222222222@s.whatsapp.net", "SAME-ID")
		if k1 == k2 {
			t.Fatalf("expected distinct inflight keys for different chats, got %q", k1)
		}
	})
}

func TestProtocolAndHandlerBehaviors(t *testing.T) {
	selfJID := "5511999999999@s.whatsapp.net"
	chatStr := "5511888888888@s.whatsapp.net"

	t.Run("configureDeviceProps preserves WhatsApp Native identity", func(t *testing.T) {
		configureDeviceProps()
		if store.DeviceProps.GetOs() != "WhatsApp Native" {
			t.Fatalf("expected DeviceProps.Os = WhatsApp Native, got %q", store.DeviceProps.GetOs())
		}
	})

	t.Run("nil WebMessageInfo.Status never maps to error", func(t *testing.T) {
		wmIncoming := &waWeb.WebMessageInfo{
			Key: &waCommon.MessageKey{
				RemoteJID: proto.String(chatStr),
				FromMe:    proto.Bool(false),
				ID:        proto.String("NIL-STATUS-IN"),
			},
			MessageTimestamp: proto.Uint64(1700000100),
			Status:           nil,
			Message:          &waE2E.Message{Conversation: proto.String("hello")},
		}
		recIn, _ := extractWebMessage(chatStr, wmIncoming, selfJID, nil, nil, nil)
		if recIn == nil || recIn.Status != "delivered" {
			t.Fatalf("expected incoming nil status -> 'delivered', got %+v", recIn)
		}

		wmOutgoing := &waWeb.WebMessageInfo{
			Key: &waCommon.MessageKey{
				RemoteJID: proto.String(chatStr),
				FromMe:    proto.Bool(true),
				ID:        proto.String("NIL-STATUS-OUT"),
			},
			MessageTimestamp: proto.Uint64(1700000101),
			Status:           nil,
			Message:          &waE2E.Message{Conversation: proto.String("hi back")},
		}
		recOut, _ := extractWebMessage(chatStr, wmOutgoing, selfJID, nil, nil, nil)
		if recOut == nil || recOut.Status != "sent" {
			t.Fatalf("expected outgoing nil status -> 'sent', got %+v", recOut)
		}
	})

	t.Run("MessageStubType_REVOKE maps to kind=revoked and system stubs omit raw params", func(t *testing.T) {
		wmRevoke := &waWeb.WebMessageInfo{
			Key: &waCommon.MessageKey{
				RemoteJID: proto.String(chatStr),
				FromMe:    proto.Bool(false),
				ID:        proto.String("STUB-REVOKE-1"),
			},
			MessageTimestamp: proto.Uint64(1700000200),
			MessageStubType:  waWeb.WebMessageInfo_REVOKE.Enum(),
		}
		recRev, _ := extractWebMessage(chatStr, wmRevoke, selfJID, nil, nil, nil)
		if recRev == nil || recRev.Kind != "revoked" || recRev.Text != "" {
			t.Fatalf("expected kind=revoked with empty text, got %+v", recRev)
		}

		wmSys := &waWeb.WebMessageInfo{
			Key: &waCommon.MessageKey{
				RemoteJID: proto.String("120363000000000000@g.us"),
				FromMe:    proto.Bool(false),
				ID:        proto.String("STUB-SYS-1"),
			},
			MessageTimestamp:      proto.Uint64(1700000201),
			MessageStubType:       waWeb.WebMessageInfo_GROUP_PARTICIPANT_ADD.Enum(),
			MessageStubParameters: []string{`{"jid":"5511777777777@s.whatsapp.net"}`},
		}
		recSys, _ := extractWebMessage("120363000000000000@g.us", wmSys, selfJID, nil, nil, nil)
		if recSys == nil || recSys.Kind != "system" {
			t.Fatalf("expected system message, got %+v", recSys)
		}
		if strings.Contains(recSys.Text, "5511777777777") || strings.Contains(recSys.Text, "{") {
			t.Fatalf("system stub leaked raw MessageStubParameters: %q", recSys.Text)
		}
	})

	t.Run("reply_sender_name extracted and resolved via contact lookup", func(t *testing.T) {
		evt := &events.Message{
			Info: types.MessageInfo{
				MessageSource: types.MessageSource{
					Chat:   types.NewJID("120363000000000000", types.GroupServer),
					Sender: types.NewJID("5511888888888", types.DefaultUserServer),
				},
				ID:        "GRP-REPLY-1",
				Timestamp: time.Unix(1700000300, 0),
			},
			Message: &waE2E.Message{
				ExtendedTextMessage: &waE2E.ExtendedTextMessage{
					Text: proto.String("Agreed"),
					ContextInfo: &waE2E.ContextInfo{
						StanzaID:    proto.String("ORIG-5"),
						Participant: proto.String("5511777777777:4@s.whatsapp.net"),
						QuotedMessage: &waE2E.Message{
							Conversation: proto.String("Ship it?"),
						},
					},
				},
			},
		}
		lookup := func(jid string) string {
			if jid == "5511777777777@s.whatsapp.net" {
				return "Bob"
			}
			return ""
		}
		rec, _ := extractEventMessage(evt, selfJID, lookup)
		if rec == nil || rec.ReplySenderName != "Bob" || rec.ReplyToID != "ORIG-5" || rec.ReplyPreview != "Ship it?" {
			t.Fatalf("unexpected reply_sender_name record: %+v", rec)
		}
	})

	t.Run("ReceiptTypeSender is ignored and ReceiptTypeReadSelf emits read_self", func(t *testing.T) {
		if got := mapReceiptType(types.ReceiptTypeSender); got != "" {
			t.Fatalf("expected empty status for ReceiptTypeSender, got %q", got)
		}
		var out bytes.Buffer
		app := NewApp(context.Background(), &out, newStderrLogger("rcpt-test", "ERROR"))
		defer app.Shutdown()

		chatJID := types.NewJID("5511888888888", types.DefaultUserServer)
		app.handleEvent(&events.Receipt{
			MessageSource: types.MessageSource{Chat: chatJID, Sender: chatJID},
			MessageIDs:    []types.MessageID{"M-SENDER-1"},
			Timestamp:     time.Unix(1700000400, 0),
			Type:          types.ReceiptTypeSender,
		})
		if out.Len() != 0 {
			t.Fatalf("expected no event for ReceiptTypeSender, got %q", out.String())
		}

		app.handleEvent(&events.Receipt{
			MessageSource: types.MessageSource{Chat: chatJID, Sender: chatJID},
			MessageIDs:    []types.MessageID{"M-SELF-1"},
			Timestamp:     time.Unix(1700000401, 0),
			Type:          types.ReceiptTypeReadSelf,
		})
		var rs ReadSelfEvent
		if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &rs); err != nil {
			t.Fatalf("failed to decode read_self event (%q): %v", out.String(), err)
		}
		if rs.Evt != "read_self" || rs.ChatJID != chatStr {
			t.Fatalf("unexpected read_self event: %+v", rs)
		}
	})

	t.Run("DeleteForMe event emits delete_for_me", func(t *testing.T) {
		var out bytes.Buffer
		app := NewApp(context.Background(), &out, newStderrLogger("del-test", "ERROR"))
		defer app.Shutdown()

		chatJID := types.NewJID("5511888888888", types.DefaultUserServer)
		app.handleEvent(&events.DeleteForMe{
			ChatJID:   chatJID,
			MessageID: "DEL-ME-42",
		})
		var ev DeleteForMeEvent
		if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &ev); err != nil {
			t.Fatalf("unmarshal delete_for_me: %v", err)
		}
		if ev.Evt != "delete_for_me" || ev.ChatJID != chatStr || ev.MsgID != "DEL-ME-42" {
			t.Fatalf("unexpected delete_for_me event: %+v", ev)
		}
	})

	t.Run("pin_chat mute_chat archive_chat and subscribe_presence chat_jid/jid fallback", func(t *testing.T) {
		pinCmd, err := ReadCommand([]byte(`{"cmd":"pin_chat","req_id":"p1","chat_jid":"5511888888888@s.whatsapp.net","pinned":true}`))
		if err != nil || pinCmd.Cmd != "pin_chat" || !pinCmd.Pinned || pinCmd.ChatJID != chatStr {
			t.Fatalf("unexpected pin_chat parse: %+v err=%v", pinCmd, err)
		}
		muteCmd, err := ReadCommand([]byte(`{"cmd":"mute_chat","req_id":"m1","chat_jid":"5511888888888@s.whatsapp.net","muted":true,"muted_until_ms":1800000000000}`))
		if err != nil || muteCmd.Cmd != "mute_chat" || !muteCmd.Muted || muteCmd.MutedUntilMs != 1800000000000 {
			t.Fatalf("unexpected mute_chat parse: %+v err=%v", muteCmd, err)
		}
		archCmd, err := ReadCommand([]byte(`{"cmd":"archive_chat","req_id":"a1","chat_jid":"5511888888888@s.whatsapp.net","archived":true}`))
		if err != nil || archCmd.Cmd != "archive_chat" || !archCmd.Archived {
			t.Fatalf("unexpected archive_chat parse: %+v err=%v", archCmd, err)
		}

		subChatCmd, err := ReadCommand([]byte(`{"cmd":"subscribe_presence","chat_jid":"5511888888888@s.whatsapp.net"}`))
		if err != nil {
			t.Fatalf("subscribe_presence chat_jid parse failed: %v", err)
		}
		gotChat, err := resolvePresenceTargetJID(subChatCmd)
		if err != nil || gotChat.String() != chatStr {
			t.Fatalf("resolvePresenceTargetJID(chat_jid) = %v, err=%v", gotChat, err)
		}

		subJIDCmd, err := ReadCommand([]byte(`{"cmd":"subscribe_presence","jid":"5511777777777@s.whatsapp.net"}`))
		if err != nil {
			t.Fatalf("subscribe_presence jid parse failed: %v", err)
		}
		gotFallback, err := resolvePresenceTargetJID(subJIDCmd)
		if err != nil || gotFallback.String() != "5511777777777@s.whatsapp.net" {
			t.Fatalf("resolvePresenceTargetJID(jid fallback) = %v, err=%v", gotFallback, err)
		}

		if _, err := resolvePresenceTargetJID(&Command{Cmd: "subscribe_presence"}); err == nil {
			t.Fatalf("expected error when both chat_jid and jid are empty")
		}
	})

	t.Run("HistorySync populates LastMsgID/FromMe/Status and resolves LID via PnJID", func(t *testing.T) {
		hs := &waHistorySync.HistorySync{
			SyncType: waHistorySync.HistorySync_INITIAL_BOOTSTRAP.Enum(),
			Conversations: []*waHistorySync.Conversation{{
				ID:    proto.String("12345678901234@lid"),
				PnJID: proto.String(chatStr),
				Name:  proto.String("Alice"),
				Messages: []*waHistorySync.HistorySyncMsg{
					{
						Message: &waWeb.WebMessageInfo{
							Key: &waCommon.MessageKey{
								RemoteJID: proto.String("12345678901234@lid"),
								FromMe:    proto.Bool(false),
								ID:        proto.String("MSG-OLD"),
							},
							MessageTimestamp: proto.Uint64(1700000010),
							Message:          &waE2E.Message{Conversation: proto.String("older")},
						},
					},
					{
						Message: &waWeb.WebMessageInfo{
							Key: &waCommon.MessageKey{
								RemoteJID: proto.String("12345678901234@lid"),
								FromMe:    proto.Bool(true),
								ID:        proto.String("MSG-NEW"),
							},
							MessageTimestamp: proto.Uint64(1700000020),
							Status:           waWeb.WebMessageInfo_READ.Enum(),
							Message:          &waE2E.Message{Conversation: proto.String("newest")},
						},
					},
					{
						// Reaction with newer timestamp must NOT overwrite last message summary.
						Message: &waWeb.WebMessageInfo{
							Key: &waCommon.MessageKey{
								RemoteJID: proto.String("12345678901234@lid"),
								FromMe:    proto.Bool(false),
								ID:        proto.String("MSG-RXN-NEWER"),
							},
							MessageTimestamp: proto.Uint64(1700000030),
							Message: &waE2E.Message{
								ReactionMessage: &waE2E.ReactionMessage{
									Key:  &waCommon.MessageKey{ID: proto.String("MSG-NEW")},
									Text: proto.String("❤️"),
								},
							},
						},
					},
				},
			}},
		}
		var buf bytes.Buffer
		processHistorySync(hs, selfJID, NewEmitter(&buf), nil)

		scanner := bufio.NewScanner(&buf)
		var gotChat *ChatRecord
		var gotMsgs []MessageRecord
		var gotRxns []ReactionEvent
		for scanner.Scan() {
			raw := scanner.Bytes()
			var env struct {
				Evt string `json:"evt"`
			}
			if err := json.Unmarshal(raw, &env); err != nil {
				t.Fatal(err)
			}
			switch env.Evt {
			case "chats_batch":
				var batch ChatsBatchEvent
				if err := json.Unmarshal(raw, &batch); err == nil && len(batch.Chats) > 0 {
					c := batch.Chats[0]
					gotChat = &c
				}
			case "messages_batch":
				var batch MessagesBatchEvent
				if err := json.Unmarshal(raw, &batch); err == nil {
					gotMsgs = append(gotMsgs, batch.Messages...)
				}
			case "reaction":
				var rxn ReactionEvent
				if err := json.Unmarshal(raw, &rxn); err == nil {
					gotRxns = append(gotRxns, rxn)
				}
			}
		}
		if gotChat == nil {
			t.Fatalf("expected chats_batch event, got:\n%s", buf.String())
		}
		if gotChat.JID != chatStr {
			t.Fatalf("expected LID resolved to %q, got %q", chatStr, gotChat.JID)
		}
		if gotChat.LastMsgID != "MSG-NEW" || !gotChat.LastMsgFromMe || gotChat.LastMsgStatus != "read" || gotChat.LastMsgText != "newest" {
			t.Fatalf("unexpected ChatRecord last msg fields: %+v", gotChat)
		}
		if len(gotMsgs) != 2 || len(gotRxns) != 1 || gotRxns[0].TargetID != "MSG-NEW" || gotRxns[0].Emoji != "❤️" {
			t.Fatalf("unexpected streamed messages=%d reactions=%+v", len(gotMsgs), gotRxns)
		}
	})

	t.Run("MuteAction with MuteEndTimestamp==0 emits permanent mute -1", func(t *testing.T) {
		var out bytes.Buffer
		app := NewApp(context.Background(), &out, newStderrLogger("mute-test", "ERROR"))
		defer app.Shutdown()

		chatJID := types.NewJID("5511888888888", types.DefaultUserServer)
		app.handleEvent(&events.Mute{
			JID:    chatJID,
			Action: &waSyncAction.MuteAction{Muted: proto.Bool(true), MuteEndTimestamp: proto.Int64(0)},
		})
		var batch ChatsBatchEvent
		if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &batch); err != nil {
			t.Fatalf("unmarshal mute batch: %v", err)
		}
		if len(batch.Chats) != 1 || batch.Chats[0].MutedUntilMs == nil || *batch.Chats[0].MutedUntilMs != -1 || batch.Chats[0].Muted == nil || !*batch.Chats[0].Muted {
			t.Fatalf("expected permanent mute (-1, Muted=true), got %+v", batch.Chats)
		}
	})

	t.Run("unified logout closes store, purges disk data, and emits state/ack", func(t *testing.T) {
		dir := t.TempDir()
		dbPath := filepath.Join(dir, "wa-device.sqlite")
		db, container, err := openSQLiteStore(context.Background(), dbPath, newStderrLogger("logout-db", "ERROR"))
		if err != nil {
			t.Fatal(err)
		}

		var out bytes.Buffer
		app := NewApp(context.Background(), &out, newStderrLogger("logout-test", "ERROR"))
		defer app.Shutdown()

		app.mu.Lock()
		app.dataDir = dir
		app.sqlDB = db
		app.container = container
		app.started = true
		app.mu.Unlock()

		app.handleLogout(&Command{Cmd: "logout", ReqID: "lo-1"})

		lines := strings.Split(strings.TrimSpace(out.String()), "\n")
		if len(lines) != 2 {
			t.Fatalf("expected 2 lines (state + ack), got %d:\n%s", len(lines), out.String())
		}
		var st StateEvent
		if err := json.Unmarshal([]byte(lines[0]), &st); err != nil || st.State != "logged_out" || st.Reason != "user_logout" {
			t.Fatalf("unexpected logout state: %s", lines[0])
		}
		var ack AckEvent
		if err := json.Unmarshal([]byte(lines[1]), &ack); err != nil || !ack.OK || ack.ReqID != "lo-1" {
			t.Fatalf("unexpected logout ack: %s", lines[1])
		}
		if _, err := os.Stat(dbPath); !os.IsNotExist(err) {
			t.Fatalf("expected sqlite file purged on logout, err=%v", err)
		}

		out.Reset()
		app.handleExternalLoggedOut("logged_out_remotely")
		var extSt StateEvent
		if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &extSt); err != nil || extSt.State != "logged_out" || extSt.Reason != "logged_out_remotely" {
			t.Fatalf("unexpected external logout state: %q", out.String())
		}
	})

	t.Run("disk permissions, purgeSessionDiskData, and goTracked after Shutdown", func(t *testing.T) {
		dir := t.TempDir()
		dbPath := filepath.Join(dir, "wa-device.sqlite")
		filesDir := filepath.Join(dir, "media", "files")
		avatarsDir := filepath.Join(dir, "media", "avatars")
		if err := os.MkdirAll(filesDir, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.MkdirAll(avatarsDir, 0o700); err != nil {
			t.Fatal(err)
		}
		for _, p := range []string{dbPath, dbPath + "-wal", dbPath + "-shm", filepath.Join(filesDir, "a.jpg"), filepath.Join(avatarsDir, "b.jpg")} {
			if err := os.WriteFile(p, []byte("data"), 0o644); err != nil {
				t.Fatal(err)
			}
		}

		tightenSQLitePermissions(dbPath, nil)
		for _, p := range []string{dbPath, dbPath + "-wal", dbPath + "-shm"} {
			st, err := os.Stat(p)
			if err != nil {
				t.Fatal(err)
			}
			if st.Mode().Perm() != 0o600 {
				t.Fatalf("expected 0600 on %s, got %#o", p, st.Mode().Perm())
			}
		}

		purgeSessionDiskData(dir)
		for _, p := range []string{dbPath, dbPath + "-wal", dbPath + "-shm", filepath.Join(filesDir, "a.jpg"), filepath.Join(avatarsDir, "b.jpg")} {
			if _, err := os.Stat(p); !os.IsNotExist(err) {
				t.Fatalf("expected %s to be deleted by purgeSessionDiskData, err=%v", p, err)
			}
		}

		var out bytes.Buffer
		app := NewApp(context.Background(), &out, newStderrLogger("shut-test", "ERROR"))
		app.Shutdown()
		if ok := app.goTracked(func() {}); ok {
			t.Fatalf("expected goTracked to return false after Shutdown")
		}
	})
}

func parseAndValidateAvatarURLForTest(raw string) (*url.URL, error) {
	u, err := url.Parse(raw)
	if err != nil {
		return nil, err
	}
	if err := validateAvatarURL(u); err != nil {
		return nil, err
	}
	return u, nil
}
