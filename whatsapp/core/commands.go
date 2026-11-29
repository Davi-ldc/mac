package main

import (
	"context"
	"errors"
	"fmt"
	"runtime"
	"runtime/debug"
	"strings"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/appstate"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/proto/waSyncAction"
	"go.mau.fi/whatsmeow/types"
	"google.golang.org/protobuf/proto"
)

func (a *App) dispatch(cmd *Command) {
	switch cmd.Cmd {
	case "ping":
		a.emitter.EmitPong()
	case "start":
		a.handleStart(cmd)
	case "reconnect":
		a.goTracked(func() { a.handleReconnect(cmd) })
	case "logout":
		a.goTracked(func() { a.handleLogout(cmd) })
	case "trim":
		a.goTracked(func() { a.handleTrim(cmd) })
	case "pair_phone":
		a.goTracked(func() { a.handlePairPhone(cmd) })
	case "send_text":
		a.goTracked(func() { a.handleSendText(cmd) })
	case "send_reaction":
		a.goTracked(func() { a.handleSendReaction(cmd) })
	case "send_media":
		a.goTracked(func() { a.handleSendMedia(cmd) })
	case "mark_read":
		a.goTracked(func() { a.handleMarkRead(cmd) })
	case "set_presence":
		a.goTracked(func() { a.handleSetPresence(cmd) })
	case "subscribe_presence":
		a.goTracked(func() { a.handleSubscribePresence(cmd) })
	case "pin_chat":
		a.goTracked(func() { a.handlePinChat(cmd) })
	case "mute_chat":
		a.goTracked(func() { a.handleMuteChat(cmd) })
	case "archive_chat":
		a.goTracked(func() { a.handleArchiveChat(cmd) })
	case "fetch_avatar":
		a.goTracked(func() { a.handleFetchAvatar(cmd) })
	case "download_media":
		a.goTracked(func() { a.handleDownloadMedia(cmd) })
	case "delete_message":
		a.goTracked(func() { a.handleDeleteMessage(cmd) })
	case "edit_message":
		a.goTracked(func() { a.handleEditMessage(cmd) })
	case "star_message":
		a.goTracked(func() { a.handleStarMessage(cmd) })
	case "forward_message":
		a.goTracked(func() { a.handleForwardMessage(cmd) })
	case "favorite_chat":
		a.goTracked(func() { a.handleFavoriteChat(cmd) })
	case "favorite_sticker":
		a.goTracked(func() { a.handleFavoriteSticker(cmd) })
	case "remove_recent_sticker":
		a.goTracked(func() { a.handleRemoveRecentSticker(cmd) })
	case "sync_stickers":
		a.goTracked(func() { a.handleSyncStickers(cmd) })
	case "get_group_info":
		a.goTracked(func() { a.handleGetGroupInfo(cmd) })
	case "list_contacts":
		a.goTracked(func() { a.handleListContacts(cmd) })
	case "start_chat":
		a.goTracked(func() { a.handleStartChat(cmd) })
	default:
		if cmd.ReqID != "" {
			a.emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("unknown command: %s", cmd.Cmd))
		} else {
			a.emitter.EmitError(cmd.Cmd, "", fmt.Sprintf("unknown command: %s", cmd.Cmd))
		}
	}
}

func (a *App) handleTrim(cmd *Command) {
	a.mu.Lock()
	db := a.sqlDB
	sCtx := a.sessionCtx
	var release func()
	if !a.shuttingDown && db != nil {
		if sCtx == nil {
			sCtx = a.ctx
		}
		a.sessionWG.Add(1)
		release = func() { a.sessionWG.Done() }
	} else {
		db = nil
	}
	a.mu.Unlock()

	if db != nil {
		func() {
			defer release()
			trimCtx, cancel := context.WithTimeout(sCtx, 5*time.Second)
			defer cancel()
			if _, err := db.ExecContext(trimCtx, "PRAGMA wal_checkpoint(PASSIVE)"); err != nil {
				a.log.Warnf("trim wal_checkpoint failed: %v", err)
			}
			if _, err := db.ExecContext(trimCtx, "PRAGMA shrink_memory"); err != nil {
				a.log.Warnf("trim shrink_memory failed: %v", err)
			}
		}()
	}

	runtime.GC()
	debug.FreeOSMemory()

	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, "", time.Now().UnixMilli(), "")
	}
}

func (a *App) handleReconnect(cmd *Command) {
	a.mu.RLock()
	shuttingDown := a.shuttingDown
	started := a.started
	cli := a.client
	savedDir := a.dataDir
	a.mu.RUnlock()

	if shuttingDown {
		return
	}
	if !started || cli == nil {
		dir := strings.TrimSpace(cmd.DataDir)
		if dir == "" {
			dir = savedDir
		}
		if dir != "" {
			a.handleStart(&Command{Cmd: "start", DataDir: dir})
		}
		return
	}
	if cli.IsConnected() {
		return
	}
	a.emitter.EmitState("connecting", "", "", "")
	if err := cli.Connect(); err != nil {
		a.emitter.EmitState("disconnected", "", "", fmt.Sprintf("reconnect: %v", err))
	}
}

func (a *App) handlePairPhone(cmd *Command) {
	cli, _, sCtx, qrReadyCh, release, err := a.acquireSession()
	if err != nil {
		_ = a.emitter.WriteEvent(PairCodeEvent{Evt: "pair_code", Error: err.Error()})
		return
	}
	defer release()

	phone := cleanPhoneNumber(cmd.Phone)
	if phone == "" {
		_ = a.emitter.WriteEvent(PairCodeEvent{Evt: "pair_code", Error: "invalid phone number"})
		return
	}

	// Wait briefly for the websocket/QR handshake to become ready before requesting a pair code.
	if qrReadyCh != nil {
		timer := time.NewTimer(pairPhoneReadyTimeout)
		select {
		case <-qrReadyCh:
			timer.Stop()
		case <-sCtx.Done():
			timer.Stop()
			_ = a.emitter.WriteEvent(PairCodeEvent{Evt: "pair_code", Error: "session closed"})
			return
		case <-timer.C:
		}
	}

	if !cli.IsConnected() {
		if err := cli.Connect(); err != nil {
			_ = a.emitter.WriteEvent(PairCodeEvent{Evt: "pair_code", Error: fmt.Sprintf("connect: %v", err)})
			return
		}
	}
	code, err := cli.PairPhone(sCtx, phone, true, whatsmeow.PairClientSafari, "Safari (macOS)")
	if err != nil {
		_ = a.emitter.WriteEvent(PairCodeEvent{Evt: "pair_code", Error: err.Error()})
		return
	}
	_ = a.emitter.WriteEvent(PairCodeEvent{
		Evt:  "pair_code",
		Code: code,
	})
}

func (a *App) handleSendText(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	defer release()

	chatJID, err := parseJID(cmd.ChatJID)
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("invalid chat_jid: %v", err))
		return
	}
	if cmd.Text == "" {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, "text is required")
		return
	}

	msg := buildTextMessage(cmd.Text, cmd.ReplyToID, cmd.ReplySenderJID, cmd.ReplyText)
	resp, err := cli.SendMessage(sCtx, chatJID, msg)
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	a.emitter.EmitAck(cmd.ReqID, true, resp.ID, resp.Timestamp.UnixMilli(), "")
}

func (a *App) handleSendReaction(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	defer release()

	chatJID, err := parseJID(cmd.ChatJID)
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("invalid chat_jid: %v", err))
		return
	}
	if strings.TrimSpace(cmd.TargetID) == "" {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, "target_id is required")
		return
	}
	senderJID := types.EmptyJID
	if strings.TrimSpace(cmd.SenderJID) != "" {
		senderJID, err = parseJID(cmd.SenderJID)
		if err != nil {
			a.emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("invalid sender_jid: %v", err))
			return
		}
	}

	msg := cli.BuildReaction(chatJID, senderJID, cmd.TargetID, cmd.Emoji)
	resp, err := cli.SendMessage(sCtx, chatJID, msg)
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	a.emitter.EmitAck(cmd.ReqID, true, resp.ID, resp.Timestamp.UnixMilli(), "")
}

func (a *App) handleSendMedia(cmd *Command) {
	cli, media, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	defer release()

	media.SendMedia(sCtx, cli, a.emitter, cmd)
}

func (a *App) handleMarkRead(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	defer release()

	chatJID, err := parseJID(cmd.ChatJID)
	if err != nil {
		a.emitCmdFailure(cmd, fmt.Sprintf("invalid chat_jid: %v", err))
		return
	}

	ids := make([]types.MessageID, 0, len(cmd.MsgIDs))
	for _, id := range cmd.MsgIDs {
		if trimmed := strings.TrimSpace(id); trimmed != "" {
			ids = append(ids, types.MessageID(trimmed))
		}
	}

	// Manual chat mark-as-read with no specific message IDs syncs via app state.
	if len(ids) == 0 {
		if err := cli.SendAppState(sCtx, appstate.BuildMarkChatAsRead(chatJID, true, time.Now(), nil)); err != nil {
			a.log.Warnf("SendAppState(MarkChatAsRead) failed for %s: %v", chatJID, err)
			a.emitCmdFailure(cmd, err.Error())
			return
		}
		if cmd.ReqID != "" {
			a.emitter.EmitAck(cmd.ReqID, true, "", time.Now().UnixMilli(), "")
		}
		return
	}

	senderJID := types.EmptyJID
	if strings.TrimSpace(cmd.SenderJID) != "" {
		senderJID, err = parseJID(cmd.SenderJID)
		if err != nil {
			a.emitCmdFailure(cmd, fmt.Sprintf("invalid sender_jid: %v", err))
			return
		}
	}

	if err := cli.MarkRead(sCtx, ids, time.Now(), chatJID, senderJID); err != nil {
		a.log.Warnf("MarkRead failed for %s: %v", chatJID, err)
		if cmd.ReqID != "" {
			a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		}
		return
	}
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, "", time.Now().UnixMilli(), "")
	}
}

func (a *App) handlePinChat(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	defer release()

	chatJID, err := parseJID(cmd.ChatJID)
	if err != nil {
		a.emitCmdFailure(cmd, fmt.Sprintf("invalid chat_jid: %v", err))
		return
	}
	if err := cli.SendAppState(sCtx, appstate.BuildPin(chatJID, cmd.Pinned)); err != nil {
		a.log.Warnf("pin_chat(%s, %v) failed: %v", chatJID, cmd.Pinned, err)
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, "", time.Now().UnixMilli(), "")
	}
}

func (a *App) handleMuteChat(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	defer release()

	chatJID, err := parseJID(cmd.ChatJID)
	if err != nil {
		a.emitCmdFailure(cmd, fmt.Sprintf("invalid chat_jid: %v", err))
		return
	}
	var patch appstate.PatchInfo
	if !cmd.Muted {
		patch = appstate.BuildMute(chatJID, false, 0)
	} else if cmd.MutedUntilMs > 0 {
		endMs := normalizeTimestampMs(uint64(cmd.MutedUntilMs))
		patch = appstate.BuildMuteAbs(chatJID, true, &endMs)
	} else {
		// Duration 0 mutes indefinitely (-1) in whatsmeow appstate.BuildMute.
		patch = appstate.BuildMute(chatJID, true, 0)
	}
	if err := cli.SendAppState(sCtx, patch); err != nil {
		a.log.Warnf("mute_chat(%s, %v) failed: %v", chatJID, cmd.Muted, err)
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, "", time.Now().UnixMilli(), "")
	}
}

func (a *App) handleArchiveChat(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	defer release()

	chatJID, err := parseJID(cmd.ChatJID)
	if err != nil {
		a.emitCmdFailure(cmd, fmt.Sprintf("invalid chat_jid: %v", err))
		return
	}
	if err := cli.SendAppState(sCtx, appstate.BuildArchive(chatJID, cmd.Archived, time.Now(), nil)); err != nil {
		a.log.Warnf("archive_chat(%s, %v) failed: %v", chatJID, cmd.Archived, err)
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, "", time.Now().UnixMilli(), "")
	}
}

func resolvePresenceTargetJID(cmd *Command) (types.JID, error) {
	raw := strings.TrimSpace(cmd.ChatJID)
	if raw == "" {
		raw = strings.TrimSpace(cmd.JID)
	}
	return parseJID(raw)
}

func (a *App) handleSubscribePresence(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	defer release()

	chatJID, err := resolvePresenceTargetJID(cmd)
	if err != nil {
		a.emitCmdFailure(cmd, fmt.Sprintf("invalid chat_jid: %v", err))
		return
	}
	if err := cli.SubscribePresence(sCtx, chatJID); err != nil {
		a.log.Warnf("subscribe_presence(%s) failed: %v", chatJID, err)
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, "", time.Now().UnixMilli(), "")
	}
}

func (a *App) emitCmdFailure(cmd *Command, errMsg string) {
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, errMsg)
	} else {
		a.emitter.EmitError(cmd.Cmd, "", errMsg)
	}
}

func (a *App) handleSetPresence(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitter.EmitError(cmd.Cmd, cmd.ReqID, err.Error())
		return
	}
	defer release()

	switch strings.ToLower(strings.TrimSpace(cmd.State)) {
	case "available":
		err = cli.SendPresence(sCtx, types.PresenceAvailable)
	case "unavailable":
		err = cli.SendPresence(sCtx, types.PresenceUnavailable)
	case "composing", "recording", "paused":
		var chatJID types.JID
		chatJID, err = parseJID(cmd.ChatJID)
		if err == nil {
			switch strings.ToLower(strings.TrimSpace(cmd.State)) {
			case "composing":
				err = cli.SendChatPresence(sCtx, chatJID, types.ChatPresenceComposing, types.ChatPresenceMediaText)
			case "recording":
				err = cli.SendChatPresence(sCtx, chatJID, types.ChatPresenceComposing, types.ChatPresenceMediaAudio)
			case "paused":
				err = cli.SendChatPresence(sCtx, chatJID, types.ChatPresencePaused, types.ChatPresenceMediaText)
			}
		}
	default:
		err = fmt.Errorf("invalid presence state: %q", cmd.State)
	}

	if err != nil {
		a.log.Warnf("set_presence(%s) failed: %v", cmd.State, err)
		a.emitter.EmitError(cmd.Cmd, cmd.ReqID, err.Error())
	}
}

func (a *App) handleFetchAvatar(cmd *Command) {
	cli, media, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		_ = a.emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: cmd.JID, Error: err.Error()})
		return
	}
	defer release()

	media.FetchAvatar(sCtx, cli, a.emitter, cmd.JID)
}

func (a *App) handleDownloadMedia(cmd *Command) {
	cli, media, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		_ = a.emitter.WriteEvent(MediaReadyEvent{Evt: "media_ready", MsgID: cmd.MsgID, ChatJID: cmd.ChatJID, Error: err.Error()})
		return
	}
	defer release()

	media.DownloadMedia(sCtx, cli, a.emitter, cmd)
}

func buildDeleteMessageForMePatch(chatJID, senderJID types.JID, msgID string, fromMe bool, tsMs int64) appstate.PatchInfo {
	isFromMe := "0"
	if fromMe {
		isFromMe = "1"
	}
	senderIdx := "0"
	if !fromMe && chatJID.Server == types.GroupServer && !senderJID.IsEmpty() && senderJID.User != chatJID.User {
		senderIdx = senderJID.ToNonAD().String()
	}
	tsSec := tsMs / 1000
	if tsSec <= 0 {
		tsSec = time.Now().Unix()
	}
	return appstate.PatchInfo{
		Type: appstate.WAPatchRegularHigh,
		Mutations: []appstate.MutationInfo{{
			Index:   []string{appstate.IndexDeleteMessageForMe, chatJID.ToNonAD().String(), msgID, isFromMe, senderIdx},
			Version: 3,
			Value: &waSyncAction.SyncActionValue{
				DeleteMessageForMeAction: &waSyncAction.DeleteMessageForMeAction{
					DeleteMedia:      proto.Bool(true),
					MessageTimestamp: proto.Int64(tsSec),
				},
			},
		}},
	}
}

func (a *App) handleDeleteMessage(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	defer release()

	chatJID, err := parseJID(cmd.ChatJID)
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("invalid chat_jid: %v", err))
		return
	}
	targetID := strings.TrimSpace(cmd.TargetID)
	if targetID == "" {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, "target_id is required")
		return
	}

	senderJID := types.EmptyJID
	if strings.TrimSpace(cmd.SenderJID) != "" {
		senderJID, err = parseJID(cmd.SenderJID)
		if err != nil {
			a.emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("invalid sender_jid: %v", err))
			return
		}
	}

	if !cmd.ForEveryone {
		selfJID := a.selfJIDString()
		fromMe := cmd.FromMe || (selfJID != "" && !senderJID.IsEmpty() && senderJID.ToNonAD().String() == selfJID)
		patch := buildDeleteMessageForMePatch(chatJID, senderJID, targetID, fromMe, cmd.TsMs)
		if err := cli.SendAppState(sCtx, patch); err != nil {
			a.log.Warnf("SendAppState(deleteMessageForMe) failed for %s/%s: %v", chatJID, targetID, err)
		}
		a.emitter.EmitAck(cmd.ReqID, true, targetID, time.Now().UnixMilli(), "")
		return
	}

	revokeMsg := cli.BuildRevoke(chatJID, senderJID, targetID)
	resp, err := cli.SendMessage(sCtx, chatJID, revokeMsg)
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	a.emitter.EmitAck(cmd.ReqID, true, resp.ID, resp.Timestamp.UnixMilli(), "")
}

func (a *App) handleEditMessage(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	defer release()

	chatJID, err := parseJID(cmd.ChatJID)
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("invalid chat_jid: %v", err))
		return
	}
	msgID := strings.TrimSpace(cmd.MsgID)
	if msgID == "" {
		msgID = strings.TrimSpace(cmd.TargetID)
	}
	if msgID == "" {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, "msg_id is required")
		return
	}
	if cmd.Text == "" {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, "text is required")
		return
	}

	editMsg := cli.BuildEdit(chatJID, types.MessageID(msgID), &waE2E.Message{
		Conversation: proto.String(cmd.Text),
	})
	resp, err := cli.SendMessage(sCtx, chatJID, editMsg)
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	a.emitter.EmitAck(cmd.ReqID, true, resp.ID, resp.Timestamp.UnixMilli(), "")
}

func (a *App) handleStarMessage(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	defer release()

	chatJID, err := parseJID(cmd.ChatJID)
	if err != nil {
		a.emitCmdFailure(cmd, fmt.Sprintf("invalid chat_jid: %v", err))
		return
	}
	msgID := strings.TrimSpace(cmd.MsgID)
	if msgID == "" {
		msgID = strings.TrimSpace(cmd.TargetID)
	}
	if msgID == "" {
		a.emitCmdFailure(cmd, "msg_id is required")
		return
	}
	senderJID := types.EmptyJID
	if strings.TrimSpace(cmd.SenderJID) != "" {
		senderJID, err = parseJID(cmd.SenderJID)
		if err != nil {
			a.emitCmdFailure(cmd, fmt.Sprintf("invalid sender_jid: %v", err))
			return
		}
	}

	patch := appstate.BuildStar(chatJID, senderJID, types.MessageID(msgID), cmd.FromMe, cmd.Starred)
	if err := cli.SendAppState(sCtx, patch); err != nil {
		a.log.Warnf("star_message(%s/%s, %v) failed: %v", chatJID, msgID, cmd.Starred, err)
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, msgID, time.Now().UnixMilli(), "")
	}
}

func (a *App) handleForwardMessage(cmd *Command) {
	cli, media, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	defer release()

	targetRaw := strings.TrimSpace(cmd.ToChatJID)
	if targetRaw == "" {
		targetRaw = strings.TrimSpace(cmd.ChatJID)
	}
	toChatJID, err := parseJID(targetRaw)
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("invalid to_chat_jid: %v", err))
		return
	}

	if strings.TrimSpace(cmd.FilePath) != "" && media != nil {
		media.sendUploadedMedia(sCtx, cli, a.emitter, cmd, toChatJID, buildForwardedContextInfo())
		return
	}

	msg, err := buildForwardMessage(cmd)
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	resp, err := cli.SendMessage(sCtx, toChatJID, msg)
	if err != nil {
		a.emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	a.emitter.EmitAck(cmd.ReqID, true, resp.ID, resp.Timestamp.UnixMilli(), "")
}

func (a *App) handleLogout(cmd *Command) {
	a.teardownAndLogout(true, "user_logout")
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, "", time.Now().UnixMilli(), "")
	}
}

func (a *App) handleSyncStickers(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	defer release()

	a.stickerSyncMu.Lock()
	defer a.stickerSyncMu.Unlock()

	a.stickerBatchMu.Lock()
	a.stickerBatch = nil
	a.stickerBatchMu.Unlock()

	prevEmit := cli.EmitAppStateEventsOnFullSync
	cli.EmitAppStateEventsOnFullSync = true
	a.stickerFullSync.Store(true)

	// IndexFavoriteSticker lives in WhatsApp's regular_low app-state collection.
	fetchErr := cli.FetchAppState(sCtx, appstate.WAPatchRegularLow, true, false)

	a.stickerFullSync.Store(false)
	cli.EmitAppStateEventsOnFullSync = prevEmit

	a.stickerBatchMu.Lock()
	batch := a.stickerBatch
	a.stickerBatch = nil
	a.stickerBatchMu.Unlock()

	if len(batch) > 0 {
		_ = a.emitter.WriteEvent(StickersSyncEvent{
			Evt:      "stickers_sync",
			Stickers: batch,
		})
	}

	if fetchErr != nil {
		a.log.Warnf("sync_stickers FetchAppState(regular_low) failed: %v", fetchErr)
		a.emitCmdFailure(cmd, fetchErr.Error())
		return
	}
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, "", time.Now().UnixMilli(), "")
	}
}

func (a *App) handleFavoriteSticker(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	defer release()

	fileSHA := strings.TrimSpace(cmd.FileSHA256B64)
	if fileSHA == "" {
		fileSHA = strings.TrimSpace(cmd.StickerID)
	}
	if fileSHA == "" {
		a.emitCmdFailure(cmd, "sticker_id or file_sha256_b64 is required")
		return
	}
	mediaKey, _ := decodeOptionalB64(cmd.MediaKeyB64)
	encSHA, _ := decodeOptionalB64(cmd.FileEncSHA256B64)
	mimeType := strings.TrimSpace(cmd.Mime)
	if mimeType == "" {
		mimeType = "image/webp"
	}
	w, h := cmd.Width, cmd.Height
	if w == 0 {
		w = 512
	}
	if h == 0 {
		h = 512
	}
	nowMs := time.Now().UnixMilli()
	action := &waSyncAction.StickerAction{
		FileEncSHA256: encSHA,
		MediaKey:      mediaKey,
		Mimetype:      proto.String(mimeType),
		Width:         proto.Uint32(w),
		Height:        proto.Uint32(h),
		DirectPath:    proto.String(cmd.DirectPath),
		FileLength:    proto.Uint64(cmd.FileLen),
		IsFavorite:    proto.Bool(cmd.Favorite),
		ImageHash:     proto.String(fileSHA),
	}
	patch := appstate.PatchInfo{
		Type: appstate.WAPatchRegularLow,
		Mutations: []appstate.MutationInfo{{
			Index:   []string{appstate.IndexFavoriteSticker, fileSHA},
			Version: 7,
			Value: &waSyncAction.SyncActionValue{
				Timestamp:     proto.Int64(nowMs),
				StickerAction: action,
			},
		}},
	}
	if err := cli.SendAppState(sCtx, patch); err != nil {
		a.log.Warnf("favorite_sticker(%s, %v) failed: %v", fileSHA, cmd.Favorite, err)
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, fileSHA, nowMs, "")
	}
}

func (a *App) handleRemoveRecentSticker(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	defer release()

	fileSHA := strings.TrimSpace(cmd.FileSHA256B64)
	if fileSHA == "" {
		fileSHA = strings.TrimSpace(cmd.StickerID)
	}
	if fileSHA == "" {
		a.emitCmdFailure(cmd, "sticker_id or file_sha256_b64 is required")
		return
	}
	nowMs := time.Now().UnixMilli()
	patch := appstate.PatchInfo{
		Type: appstate.WAPatchRegularLow,
		Mutations: []appstate.MutationInfo{{
			Index:   []string{appstate.IndexRemoveRecentSticker, fileSHA},
			Version: 7,
			Value: &waSyncAction.SyncActionValue{
				Timestamp: proto.Int64(nowMs),
				RemoveRecentStickerAction: &waSyncAction.RemoveRecentStickerAction{
					LastStickerSentTS: proto.Int64(nowMs),
				},
			},
		}},
	}
	if err := cli.SendAppState(sCtx, patch); err != nil {
		a.log.Warnf("remove_recent_sticker(%s) failed: %v", fileSHA, err)
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, fileSHA, nowMs, "")
	}
}

func parseJID(raw string) (types.JID, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return types.EmptyJID, errors.New("empty jid")
	}
	jid, err := types.ParseJID(trimmed)
	if err != nil {
		return types.EmptyJID, err
	}
	if jid.User == "" || jid.Server == "" {
		return types.EmptyJID, fmt.Errorf("incomplete jid: %q", raw)
	}
	return jid, nil
}

func cleanPhoneNumber(raw string) string {
	var b strings.Builder
	for i := 0; i < len(raw); i++ {
		ch := raw[i]
		if ch >= '0' && ch <= '9' {
			b.WriteByte(ch)
		}
	}
	return b.String()
}

func buildReplyContextInfo(replyToID, replySenderJID, replyText string) *waE2E.ContextInfo {
	if strings.TrimSpace(replyToID) == "" {
		return nil
	}
	ci := &waE2E.ContextInfo{
		StanzaID: proto.String(strings.TrimSpace(replyToID)),
	}
	if strings.TrimSpace(replySenderJID) != "" {
		ci.Participant = proto.String(normalizeJIDString(replySenderJID))
	}
	if replyText != "" {
		ci.QuotedMessage = &waE2E.Message{
			Conversation: proto.String(replyText),
		}
	}
	return ci
}

func buildTextMessage(text, replyToID, replySenderJID, replyText string) *waE2E.Message {
	if strings.TrimSpace(replyToID) != "" {
		return &waE2E.Message{
			ExtendedTextMessage: &waE2E.ExtendedTextMessage{
				Text:        proto.String(text),
				ContextInfo: buildReplyContextInfo(replyToID, replySenderJID, replyText),
			},
		}
	}
	return &waE2E.Message{
		Conversation: proto.String(text),
	}
}
