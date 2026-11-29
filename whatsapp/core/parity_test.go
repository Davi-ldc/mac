package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"math"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/binary"
	"go.mau.fi/whatsmeow/proto/waAdv"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/proto/waSyncAction"
	"go.mau.fi/whatsmeow/proto/waWeb"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
)

func openTestAppWithDeviceStore(t *testing.T, out *bytes.Buffer) (*App, *whatsmeow.Client, func()) {
	t.Helper()
	ctx := context.Background()
	dbPath := filepath.Join(t.TempDir(), "wa-device.sqlite")
	log := newStderrLogger("parity-test", "ERROR")
	sqlDB, container, err := openSQLiteStore(ctx, dbPath, log)
	if err != nil {
		t.Fatalf("openSQLiteStore: %v", err)
	}
	dev, err := container.GetFirstDevice(ctx)
	if err != nil {
		closeStore(container, sqlDB)
		t.Fatalf("GetFirstDevice: %v", err)
	}
	selfID := types.NewJID("5511999999999", types.DefaultUserServer)
	dev.ID = &selfID
	dev.Account = &waAdv.ADVSignedDeviceIdentity{
		Details:             []byte("details"),
		AccountSignature:    make([]byte, 64),
		AccountSignatureKey: make([]byte, 32),
		DeviceSignature:     make([]byte, 64),
	}
	if err := container.PutDevice(ctx, dev); err != nil {
		closeStore(container, sqlDB)
		t.Fatalf("PutDevice: %v", err)
	}
	cli := whatsmeow.NewClient(dev, log)

	app := NewApp(ctx, out, log)
	app.mu.Lock()
	app.sqlDB = sqlDB
	app.container = container
	app.client = cli
	app.sessionCtx = app.ctx
	app.started = true
	app.mu.Unlock()

	cleanup := func() {
		app.mu.Lock()
		app.client = nil
		app.sqlDB = nil
		app.container = nil
		app.mu.Unlock()
		app.Shutdown()
		closeStore(container, sqlDB)
	}
	return app, cli, cleanup
}

func TestLIDSavedContactPriorityOverPushName(t *testing.T) {
	var out bytes.Buffer
	app, cli, cleanup := openTestAppWithDeviceStore(t, &out)
	defer cleanup()

	ctx := context.Background()
	pnJID := types.NewJID("5511888811111", types.DefaultUserServer)
	lidJID := types.NewJID("98765432101234", types.HiddenUserServer)

	if err := cli.Store.LIDs.PutLIDMapping(ctx, lidJID, pnJID); err != nil {
		t.Fatalf("PutLIDMapping: %v", err)
	}
	if err := cli.Store.Contacts.PutContactName(ctx, pnJID, "Carinha", "Carinha Silva"); err != nil {
		t.Fatalf("PutContactName: %v", err)
	}
	if _, _, err := cli.Store.Contacts.PutPushName(ctx, pnJID, "RandomNick"); err != nil {
		t.Fatalf("PutPushName(pn): %v", err)
	}
	if _, _, err := cli.Store.Contacts.PutPushName(ctx, lidJID, "LidPushNick"); err != nil {
		t.Fatalf("PutPushName(lid): %v", err)
	}

	if got := app.lookupSavedContactName(lidJID.String()); got != "Carinha Silva" {
		t.Fatalf("lookupSavedContactName(lid) = %q, want %q", got, "Carinha Silva")
	}
	if got := app.lookupContactName(lidJID.String()); got != "Carinha Silva" {
		t.Fatalf("lookupContactName(lid) = %q, want %q", got, "Carinha Silva")
	}

	// PushName event must NEVER clobber a saved contact name.
	app.handleEvent(&events.PushName{
		JID:         lidJID,
		NewPushName: "SomeNewPushName",
	})
	var batch ChatsBatchEvent
	if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &batch); err != nil {
		t.Fatalf("unmarshal PushName batch: %v (raw=%q)", err, out.String())
	}
	if len(batch.Chats) != 1 || batch.Chats[0].JID != pnJID.String() || batch.Chats[0].Name != "Carinha Silva" {
		t.Fatalf("expected PushName event to preserve saved name and resolve LID, got %+v", batch.Chats)
	}

	// Contact with BusinessName only > PushName.
	bizJID := types.NewJID("5511777722222", types.DefaultUserServer)
	if _, _, err := cli.Store.Contacts.PutBusinessName(ctx, bizJID, "Acme Bakery"); err != nil {
		t.Fatalf("PutBusinessName: %v", err)
	}
	if _, _, err := cli.Store.Contacts.PutPushName(ctx, bizJID, "OwnerPush"); err != nil {
		t.Fatalf("PutPushName(biz): %v", err)
	}
	if got := app.lookupSavedContactName(bizJID.String()); got != "Acme Bakery" {
		t.Fatalf("lookupSavedContactName(biz) = %q, want Acme Bakery", got)
	}
	if got := app.lookupContactName(bizJID.String()); got != "Acme Bakery" {
		t.Fatalf("lookupContactName(biz) = %q, want Acme Bakery", got)
	}

	// Contact with PushName only falls back cleanly to PushName in lookupContactName, empty in lookupSavedContactName.
	pushOnlyJID := types.NewJID("5511666633333", types.DefaultUserServer)
	if _, _, err := cli.Store.Contacts.PutPushName(ctx, pushOnlyJID, "Rafael"); err != nil {
		t.Fatalf("PutPushName(pushOnly): %v", err)
	}
	if got := app.lookupSavedContactName(pushOnlyJID.String()); got != "" {
		t.Fatalf("lookupSavedContactName(pushOnly) = %q, want empty", got)
	}
	if got := app.lookupContactName(pushOnlyJID.String()); got != "Rafael" {
		t.Fatalf("lookupContactName(pushOnly) = %q, want Rafael", got)
	}
}

func TestGroupParticipantsCommunityAndLastMsgSender(t *testing.T) {
	var out bytes.Buffer
	app, _, cleanup := openTestAppWithDeviceStore(t, &out)
	defer cleanup()

	selfJID := "5511999999999@s.whatsapp.net"
	groupJID := types.NewJID("120363000011223344", types.GroupServer)
	parentJID := types.NewJID("120363000099887766", types.GroupServer)
	alicePN := types.NewJID("5511888800001", types.DefaultUserServer)
	aliceLID := types.NewJID("11122233344455", types.HiddenUserServer)
	bobPN := types.NewJID("5511888800002", types.DefaultUserServer)

	gInfo := &types.GroupInfo{
		JID:       groupJID,
		OwnerJID:  aliceLID,
		OwnerPN:   alicePN,
		GroupName: types.GroupName{Name: "Core Eng"},
		GroupTopic: types.GroupTopic{
			Topic: "Weekly architecture & releases",
		},
		GroupParent:       types.GroupParent{IsParent: false},
		GroupLinkedParent: types.GroupLinkedParent{LinkedParentJID: parentJID},
		Participants: []types.GroupParticipant{
			{
				JID:         aliceLID,
				LID:         aliceLID,
				PhoneNumber: alicePN,
				IsAdmin:     true,
			},
			{
				JID:         bobPN,
				DisplayName: "Bob Display",
				IsAdmin:     false,
			},
			{
				JID:          types.NewJID("5511999999999", types.DefaultUserServer),
				IsSuperAdmin: true,
			},
		},
	}

	app.cacheGroupParticipantLIDs(gInfo)
	if got := app.lookupCachedLID(aliceLID.String()); got != alicePN.String() {
		t.Fatalf("cacheGroupParticipantLIDs did not cache LID->PN: got %q", got)
	}

	lookup := func(jid string) string {
		if jid == alicePN.String() {
			return "Alice Saved"
		}
		return ""
	}
	rec := buildGroupChatRecord(gInfo, selfJID, lookup, app.resolveJIDString, 0)
	if rec.JID != groupJID.String() || rec.Name != "Core Eng" || !rec.IsGroup {
		t.Fatalf("unexpected group basic fields: %+v", rec)
	}
	if rec.Topic != "Weekly architecture & releases" || rec.LinkedParentJID != parentJID.String() {
		t.Fatalf("unexpected group topic/parent: %+v", rec)
	}
	if rec.IsCommunity == nil || *rec.IsCommunity {
		t.Fatalf("expected IsCommunity=false, got %v", rec.IsCommunity)
	}
	if len(rec.Participants) != 3 {
		t.Fatalf("expected 3 participants, got %d", len(rec.Participants))
	}
	if rec.Participants[0].JID != alicePN.String() || rec.Participants[0].Name != "Alice Saved" || rec.Participants[0].Phone != "5511888800001" || !rec.Participants[0].IsAdmin {
		t.Fatalf("unexpected participant[0]: %+v", rec.Participants[0])
	}
	if rec.Participants[1].Name != "Bob Display" || rec.Participants[1].IsAdmin {
		t.Fatalf("unexpected participant[1]: %+v", rec.Participants[1])
	}
	if rec.Participants[2].Name != "You" || !rec.Participants[2].IsAdmin {
		t.Fatalf("unexpected self participant[2]: %+v", rec.Participants[2])
	}

	// Verify last_msg_sender_name and last_msg_kind extraction on group conversation in HistorySync.
	conv := &waHistorySync.Conversation{
		ID:   proto.String(groupJID.String()),
		Name: proto.String("Core Eng"),
		Messages: []*waHistorySync.HistorySyncMsg{{
			Message: &waWeb.WebMessageInfo{
				Key: &waCommon.MessageKey{
					RemoteJID:   proto.String(groupJID.String()),
					Participant: proto.String(aliceLID.String()),
					FromMe:      proto.Bool(false),
					ID:          proto.String("GRP-IMG-1"),
				},
				MessageTimestamp: proto.Uint64(1700000100),
				PushName:         proto.String("AlicePush"),
				Message: &waE2E.Message{
					ImageMessage: &waE2E.ImageMessage{
						Caption: proto.String("Whiteboard"),
					},
				},
			},
		}},
	}
	chatRec, ok := extractConversationMeta(conv, 1700000200000, nil, lookup, app.resolveJIDString)
	if !ok {
		t.Fatalf("extractConversationMeta returned false")
	}
	if chatRec.LastMsgSenderName != "Alice Saved" || chatRec.LastMsgKind != "image" || chatRec.LastMsgText != "Whiteboard" {
		t.Fatalf("unexpected group last msg metadata: %+v", chatRec)
	}

	// Verify get_group_info command parsing & invalid JID rejection.
	cmd, err := ReadCommand([]byte(`{"cmd":"get_group_info","req_id":"gi-1","chat_jid":"120363000011223344@g.us"}`))
	if err != nil || cmd.Cmd != "get_group_info" || cmd.ChatJID != groupJID.String() {
		t.Fatalf("ReadCommand(get_group_info) failed: %+v err=%v", cmd, err)
	}
	out.Reset()
	app.handleGetGroupInfo(&Command{Cmd: "get_group_info", ReqID: "gi-bad", ChatJID: "not-a-jid"})
	var ack AckEvent
	if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &ack); err != nil || ack.OK || ack.ReqID != "gi-bad" {
		t.Fatalf("expected failure ack for invalid group jid, got %q err=%v", out.String(), err)
	}
}

func TestMuteEndTimeParsing(t *testing.T) {
	if got := normalizeMuteEndMs(0); got != 0 {
		t.Fatalf("normalizeMuteEndMs(0) = %d, want 0", got)
	}
	if got := normalizeMuteEndMs(1800000000); got != 1800000000000 {
		t.Fatalf("normalizeMuteEndMs(sec) = %d, want 1800000000000", got)
	}
	if got := normalizeMuteEndMs(1800000000000); got != 1800000000000 {
		t.Fatalf("normalizeMuteEndMs(ms) = %d, want 1800000000000", got)
	}
	if got := normalizeMuteEndMs(^uint64(0)); got != -1 {
		t.Fatalf("normalizeMuteEndMs(^uint64(0)) = %d, want -1", got)
	}
	if got := normalizeMuteEndMs(math.MaxUint32); got != -1 {
		t.Fatalf("normalizeMuteEndMs(MaxUint32) = %d, want -1", got)
	}

	nowMs := int64(1750000000000)
	cases := []struct {
		name      string
		raw       uint64
		wantMuted bool
		wantUntil int64
	}{
		{"unmuted", 0, false, 0},
		{"future seconds", 1800000000, true, 1800000000000},
		{"future ms", 1800000000500, true, 1800000000500},
		{"expired past", 1700000000, false, 0},
		{"permanent -1", ^uint64(0), true, -1},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			conv := &waHistorySync.Conversation{
				ID:          proto.String("5511888888888@s.whatsapp.net"),
				MuteEndTime: proto.Uint64(tc.raw),
			}
			rec, ok := extractConversationMeta(conv, nowMs, nil, nil, nil)
			if !ok {
				t.Fatalf("extractConversationMeta returned false")
			}
			if rec.Muted == nil || *rec.Muted != tc.wantMuted {
				t.Fatalf("Muted = %v, want %v", rec.Muted, tc.wantMuted)
			}
			if rec.MutedUntilMs == nil || *rec.MutedUntilMs != tc.wantUntil {
				t.Fatalf("MutedUntilMs = %v, want %d", rec.MutedUntilMs, tc.wantUntil)
			}
		})
	}
}

func TestEditStarForwardFavoriteWireParity(t *testing.T) {
	var out bytes.Buffer
	app, _, cleanup := openTestAppWithDeviceStore(t, &out)
	defer cleanup()

	chatJID := types.NewJID("5511888888888", types.DefaultUserServer)
	lidJID := types.NewJID("44556677889900", types.HiddenUserServer)
	app.cacheLIDMapping(lidJID, chatJID)

	// edit_message command parsing
	editCmd, err := ReadCommand([]byte(`{"cmd":"edit_message","req_id":"e1","chat_jid":"5511888888888@s.whatsapp.net","msg_id":"M-100","text":"Fixed typo"}`))
	if err != nil || editCmd.Cmd != "edit_message" || editCmd.MsgID != "M-100" || editCmd.Text != "Fixed typo" {
		t.Fatalf("unexpected edit_message parse: %+v err=%v", editCmd, err)
	}

	// incoming message_edit event
	out.Reset()
	app.handleEvent(&events.Message{
		Info: types.MessageInfo{
			MessageSource: types.MessageSource{Chat: chatJID, Sender: chatJID},
			ID:            "EDIT-WRAP-1",
			Timestamp:     time.Unix(1700001000, 0),
		},
		Message: &waE2E.Message{
			ProtocolMessage: &waE2E.ProtocolMessage{
				Type: waE2E.ProtocolMessage_MESSAGE_EDIT.Enum(),
				Key:  &waCommon.MessageKey{ID: proto.String("M-100")},
				EditedMessage: &waE2E.Message{
					Conversation: proto.String("Fixed typo"),
				},
			},
		},
	})
	var editEvt MessageEditEvent
	if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &editEvt); err != nil {
		t.Fatalf("unmarshal message_edit: %v (raw=%q)", err, out.String())
	}
	if editEvt.Evt != "message_edit" || editEvt.ChatJID != chatJID.String() || editEvt.TargetMsgID != "M-100" || editEvt.Text != "Fixed typo" {
		t.Fatalf("unexpected message_edit event: %+v", editEvt)
	}

	// star_message command parsing & incoming Star event (resolving LID -> PN)
	starCmd, err := ReadCommand([]byte(`{"cmd":"star_message","req_id":"s1","chat_jid":"5511888888888@s.whatsapp.net","msg_id":"M-100","from_me":true,"starred":true}`))
	if err != nil || starCmd.Cmd != "star_message" || !starCmd.Starred || !starCmd.FromMe {
		t.Fatalf("unexpected star_message parse: %+v err=%v", starCmd, err)
	}
	out.Reset()
	app.handleEvent(&events.Star{
		ChatJID:   lidJID,
		MessageID: "M-100",
		Action:    &waSyncAction.StarAction{Starred: proto.Bool(true)},
	})
	var starEvt StarEvent
	if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &starEvt); err != nil {
		t.Fatalf("unmarshal star event: %v (raw=%q)", err, out.String())
	}
	if starEvt.Evt != "star" || starEvt.ChatJID != chatJID.String() || starEvt.MsgID != "M-100" || !starEvt.Starred {
		t.Fatalf("unexpected star event: %+v", starEvt)
	}

	// forward_message command parsing, buildForwardMessage, and Forwarded extraction
	fwdCmd, err := ReadCommand([]byte(`{"cmd":"forward_message","req_id":"f1","from_chat_jid":"5511888888888@s.whatsapp.net","to_chat_jid":"5511777777777@s.whatsapp.net","text":"Pass this along"}`))
	if err != nil || fwdCmd.Cmd != "forward_message" || fwdCmd.ToChatJID != "5511777777777@s.whatsapp.net" {
		t.Fatalf("unexpected forward_message parse: %+v err=%v", fwdCmd, err)
	}
	fwdProto, err := buildForwardMessage(fwdCmd)
	if err != nil {
		t.Fatalf("buildForwardMessage(text): %v", err)
	}
	extracted := extractMessageContent(fwdProto)
	if !extracted.Forwarded || extracted.Text != "Pass this along" || extracted.Kind != "text" {
		t.Fatalf("expected forwarded text extraction, got %+v", extracted)
	}

	mediaKeyB64 := base64.StdEncoding.EncodeToString([]byte("0123456789abcdef0123456789abcdef"))
	fwdMediaProto, err := buildForwardMessage(&Command{
		Cmd:       "forward_message",
		ToChatJID: "5511777777777@s.whatsapp.net",
		Caption:   "Forwarded photo",
		Media: &MediaMeta{
			MediaType:   "image",
			Mime:        "image/jpeg",
			FileLen:     12345,
			Width:       800,
			Height:      600,
			DirectPath:  "/v/t62.7118-24/sample",
			MediaKeyB64: mediaKeyB64,
		},
	})
	if err != nil {
		t.Fatalf("buildForwardMessage(image): %v", err)
	}
	extractedImg := extractMessageContent(fwdMediaProto)
	if !extractedImg.Forwarded || extractedImg.Kind != "image" || extractedImg.Caption != "Forwarded photo" {
		t.Fatalf("expected forwarded image extraction, got %+v", extractedImg)
	}

	// favorite_chat command parsing & local ack
	favCmd, err := ReadCommand([]byte(`{"cmd":"favorite_chat","req_id":"fav1","chat_jid":"5511888888888@s.whatsapp.net","favorite":true}`))
	if err != nil || favCmd.Cmd != "favorite_chat" || !favCmd.Favorite {
		t.Fatalf("unexpected favorite_chat parse: %+v err=%v", favCmd, err)
	}
	out.Reset()
	app.handleFavoriteChat(favCmd)
	var favAck AckEvent
	if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &favAck); err != nil || !favAck.OK || favAck.ReqID != "fav1" {
		t.Fatalf("unexpected favorite_chat ack: %q err=%v", out.String(), err)
	}
}

func TestListContactsAndStartChat(t *testing.T) {
	var out bytes.Buffer
	app, cli, cleanup := openTestAppWithDeviceStore(t, &out)
	defer cleanup()

	ctx := context.Background()
	pnA := types.NewJID("5511911111111", types.DefaultUserServer)
	lidA := types.NewJID("55566677788899", types.HiddenUserServer)
	pnB := types.NewJID("5511922222222", types.DefaultUserServer)
	grp := types.NewJID("120363000011111111", types.GroupServer)

	if err := cli.Store.LIDs.PutLIDMapping(ctx, lidA, pnA); err != nil {
		t.Fatalf("PutLIDMapping: %v", err)
	}
	_ = cli.Store.Contacts.PutContactName(ctx, pnA, "Zoe", "Zoe Saved")
	_, _, _ = cli.Store.Contacts.PutPushName(ctx, lidA, "ZoePush")
	_, _, _ = cli.Store.Contacts.PutPushName(ctx, pnB, "Ana Push")
	_ = cli.Store.Contacts.PutContactName(ctx, grp, "Group", "Group Name")

	out.Reset()
	app.handleListContacts(&Command{Cmd: "list_contacts", ReqID: "lc-1"})
	var listEvt ContactsListEvent
	if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &listEvt); err != nil {
		t.Fatalf("unmarshal contacts_list: %v (raw=%q)", err, out.String())
	}
	if listEvt.Evt != "contacts_list" || listEvt.ReqID != "lc-1" || len(listEvt.Contacts) != 2 {
		t.Fatalf("unexpected contacts_list: %+v", listEvt)
	}
	if listEvt.Contacts[0].Name != "Ana Push" || listEvt.Contacts[0].Phone != "5511922222222" {
		t.Fatalf("expected Ana Push first, got %+v", listEvt.Contacts[0])
	}
	if listEvt.Contacts[1].JID != pnA.String() || listEvt.Contacts[1].Name != "Zoe Saved" {
		t.Fatalf("expected deduplicated Zoe Saved second, got %+v", listEvt.Contacts[1])
	}

	// start_chat resolves disconnected phone directly to PN JID, emits chats_batch + ack with JID.
	out.Reset()
	app.handleStartChat(&Command{Cmd: "start_chat", ReqID: "sc-1", Phone: "+55 (11) 91111-1111"})
	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 2 {
		t.Fatalf("expected 2 NDJSON lines from start_chat, got %d:\n%s", len(lines), out.String())
	}
	var chatBatch ChatsBatchEvent
	if err := json.Unmarshal([]byte(lines[0]), &chatBatch); err != nil || len(chatBatch.Chats) != 1 || chatBatch.Chats[0].JID != pnA.String() || chatBatch.Chats[0].Name != "Zoe Saved" {
		t.Fatalf("unexpected start_chat chats_batch: %s", lines[0])
	}
	var startAck AckEvent
	if err := json.Unmarshal([]byte(lines[1]), &startAck); err != nil || !startAck.OK || startAck.ReqID != "sc-1" || startAck.JID != pnA.String() {
		t.Fatalf("unexpected start_chat ack: %s", lines[1])
	}

	out.Reset()
	app.handleStartChat(&Command{Cmd: "start_chat", ReqID: "sc-bad", Phone: "123"})
	var badAck AckEvent
	if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &badAck); err != nil || badAck.OK || badAck.ReqID != "sc-bad" {
		t.Fatalf("expected failure ack for short phone, got %q", out.String())
	}
}

func TestPassiveCallLogAndStatusUpdateEvents(t *testing.T) {
	var out bytes.Buffer
	app, cli, cleanup := openTestAppWithDeviceStore(t, &out)
	defer cleanup()

	ctx := context.Background()
	callerPN := types.NewJID("5511933333333", types.DefaultUserServer)
	callerLID := types.NewJID("99887766554433", types.HiddenUserServer)
	_ = cli.Store.Contacts.PutContactName(ctx, callerPN, "Palmito", "Palmito")

	// Passive CallOffer with video child node & LID creator
	out.Reset()
	app.handleEvent(&events.CallOffer{
		BasicCallMeta: types.BasicCallMeta{
			From:           callerLID,
			Timestamp:      time.Unix(1700002000, 0),
			CallCreator:    callerLID,
			CallCreatorAlt: callerPN,
			CallID:         "CALL-VID-1",
		},
		CallRemoteMeta: types.CallRemoteMeta{},
		Data: &binary.Node{
			Tag:     "offer",
			Content: []binary.Node{{Tag: "video"}},
		},
	})
	var callEvt CallLogEvent
	if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &callEvt); err != nil {
		t.Fatalf("unmarshal call_log: %v (raw=%q)", err, out.String())
	}
	if callEvt.Evt != "call_log" || callEvt.CallID != "CALL-VID-1" || callEvt.CallerJID != callerPN.String() || callEvt.CallerName != "Palmito" || !callEvt.IsVideo || callEvt.IsGroup {
		t.Fatalf("unexpected call_log event: %+v", callEvt)
	}

	// Passive CallOfferNotice for group audio call
	out.Reset()
	app.handleEvent(&events.CallOfferNotice{
		BasicCallMeta: types.BasicCallMeta{
			From:        callerPN,
			Timestamp:   time.Unix(1700002050, 0),
			CallCreator: callerPN,
			CallID:      "CALL-GRP-2",
		},
		Media: "audio",
		Type:  "group",
	})
	var grpCall CallLogEvent
	if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &grpCall); err != nil {
		t.Fatalf("unmarshal group call_log: %v (raw=%q)", err, out.String())
	}
	if grpCall.CallID != "CALL-GRP-2" || grpCall.IsVideo || !grpCall.IsGroup {
		t.Fatalf("unexpected group call_log: %+v", grpCall)
	}

	// Passive status@broadcast message -> status_update
	out.Reset()
	statusChat := types.NewJID("status", types.BroadcastServer)
	app.handleEvent(&events.Message{
		Info: types.MessageInfo{
			MessageSource: types.MessageSource{
				Chat:      statusChat,
				Sender:    callerLID,
				SenderAlt: callerPN,
			},
			ID:        "STATUS-1",
			Timestamp: time.Unix(1700003000, 0),
			PushName:  "PalmitoPush",
		},
		Message: &waE2E.Message{
			ImageMessage: &waE2E.ImageMessage{
				Caption: proto.String("Coffee break"),
			},
		},
	})
	var stEvt StatusUpdateEvent
	if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &stEvt); err != nil {
		t.Fatalf("unmarshal status_update: %v (raw=%q)", err, out.String())
	}
	if stEvt.Evt != "status_update" || stEvt.StatusID != "STATUS-1" || stEvt.SenderJID != callerPN.String() || stEvt.SenderName != "Palmito" || stEvt.Text != "Coffee break" {
		t.Fatalf("unexpected status_update event: %+v", stEvt)
	}
}

func TestPTTDurationAndWaveformEncodingOnSendMedia(t *testing.T) {
	raw := []byte(`{"cmd":"send_media","req_id":"ptt-1","chat_jid":"5511888888888@s.whatsapp.net","file_path":"/tmp/voice.ogg","mime":"audio/ogg; codecs=opus","ptt":true,"duration_sec":17,"waveform":[-5,0,42,100,300]}`)
	cmd, err := ReadCommand(raw)
	if err != nil {
		t.Fatalf("ReadCommand(send_media ptt): %v", err)
	}
	if !cmd.PTT || cmd.DurationSec != 17 || len(cmd.Waveform) != 5 {
		t.Fatalf("unexpected parsed send_media ptt fields: %+v", cmd)
	}

	uploadResp := whatsmeow.UploadResponse{
		URL:           "https://mmg.whatsapp.net/v/t62.7117-24/abc",
		DirectPath:    "/v/t62.7117-24/abc",
		MediaKey:      []byte("12345678901234567890123456789012"),
		FileEncSHA256: []byte("enc"),
		FileSHA256:    []byte("sha"),
		FileLength:    4096,
	}
	aud := buildOutgoingAudioMessage(uploadResp, cmd.Mime, cmd, nil)
	if !aud.GetPTT() || aud.GetSeconds() != 17 || aud.GetMimetype() != "audio/ogg; codecs=opus" {
		t.Fatalf("unexpected AudioMessage fields: %+v", aud)
	}
	wantWave := []byte{0, 0, 42, 100, 255}
	if !bytes.Equal(aud.GetWaveform(), wantWave) {
		t.Fatalf("AudioMessage.Waveform = %v, want %v", aud.GetWaveform(), wantWave)
	}
}

func TestOutgoingImageMessageMetadataAndThumbnail(t *testing.T) {
	src := image.NewNRGBA(image.Rect(0, 0, 640, 320))
	for y := 0; y < 320; y++ {
		for x := 0; x < 640; x++ {
			src.SetNRGBA(x, y, color.NRGBA{R: 37, G: 211, B: 102, A: 200})
		}
	}
	var pngBuf bytes.Buffer
	if err := png.Encode(&pngBuf, src); err != nil {
		t.Fatalf("png.Encode: %v", err)
	}

	w, h, thumb := extractImageMetadataAndThumbnail(pngBuf.Bytes())
	if w != 640 || h != 320 {
		t.Fatalf("got dimensions %dx%d, want 640x320", w, h)
	}
	if len(thumb) == 0 {
		t.Fatalf("expected non-empty JPEGThumbnail for PNG image")
	}
	thumbCfg, err := jpeg.DecodeConfig(bytes.NewReader(thumb))
	if err != nil {
		t.Fatalf("JPEGThumbnail is not valid JPEG: %v", err)
	}
	if thumbCfg.Width != 160 || thumbCfg.Height != 80 {
		t.Fatalf("got thumbnail dimensions %dx%d, want 160x80", thumbCfg.Width, thumbCfg.Height)
	}

	uploadResp := whatsmeow.UploadResponse{
		URL:           "https://mmg.whatsapp.net/v/t62.7118-24/img",
		DirectPath:    "/v/t62.7118-24/img",
		MediaKey:      []byte("12345678901234567890123456789012"),
		FileEncSHA256: []byte("enc"),
		FileSHA256:    []byte("sha"),
		FileLength:    uint64(pngBuf.Len()),
	}
	cmd := &Command{Caption: "Screenshot test"}
	imgMsg := buildOutgoingImageMessage(uploadResp, "image/png", w, h, thumb, cmd, nil)
	if imgMsg.GetWidth() != 640 || imgMsg.GetHeight() != 320 {
		t.Fatalf("ImageMessage dimensions = %dx%d, want 640x320", imgMsg.GetWidth(), imgMsg.GetHeight())
	}
	if imgMsg.GetMimetype() != "image/png" || imgMsg.GetCaption() != "Screenshot test" {
		t.Fatalf("unexpected ImageMessage mime/caption: %q / %q", imgMsg.GetMimetype(), imgMsg.GetCaption())
	}
	if len(imgMsg.GetJPEGThumbnail()) != len(thumb) || imgMsg.GetMediaKeyTimestamp() <= 0 {
		t.Fatalf("expected JPEGThumbnail and MediaKeyTimestamp populated on ImageMessage")
	}
	if isWhatsAppDisplayableImageMime("image/tiff") || !isWhatsAppDisplayableImageMime("image/png") {
		t.Fatalf("unexpected displayable image mime classification")
	}
}
