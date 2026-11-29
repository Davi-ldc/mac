package main

import (
	"runtime/debug"
	"strings"
	"time"

	"go.mau.fi/whatsmeow/appstate"
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

func resolveConversationJID(conv *waHistorySync.Conversation, resolveJID func(jid string) string) (string, bool) {
	if conv == nil {
		return "", false
	}
	rawID := strings.TrimSpace(conv.GetID())
	if rawID == "" || rawID == "status@broadcast" {
		return "", false
	}
	chatJID := normalizeJIDString(rawID)
	if pn := strings.TrimSpace(conv.GetPnJID()); pn != "" && isLIDJIDString(chatJID) {
		chatJID = normalizeJIDString(pn)
	} else if resolveJID != nil {
		if resolved := resolveJID(chatJID); resolved != "" {
			chatJID = resolved
		}
	}
	if chatJID == "" || chatJID == "status@broadcast" {
		return "", false
	}
	return chatJID, true
}

func extractConversationMeta(
	conv *waHistorySync.Conversation,
	nowMs int64,
	pushNames map[string]string,
	lookupContact func(jid string) string,
	resolveJID func(jid string) string,
) (ChatRecord, bool) {
	chatJID, ok := resolveConversationJID(conv, resolveJID)
	if !ok {
		return ChatRecord{}, false
	}
	isGroup := strings.HasSuffix(chatJID, "@"+types.GroupServer)

	origID := normalizeJIDString(conv.GetID())
	lidID := normalizeJIDString(conv.GetLidJID())

	var name string
	if !isGroup && lookupContact != nil {
		name = lookupContact(chatJID)
		if name == "" && origID != "" && origID != chatJID {
			name = lookupContact(origID)
		}
		if name == "" && lidID != "" && lidID != chatJID && lidID != origID {
			name = lookupContact(lidID)
		}
	}
	if name == "" {
		name = conv.GetName()
	}
	if name == "" {
		name = conv.GetDisplayName()
	}
	if name == "" && lookupContact != nil {
		name = lookupContact(chatJID)
	}
	if name == "" {
		name = pushNames[chatJID]
		if name == "" && origID != "" {
			name = pushNames[origID]
		}
		if name == "" && lidID != "" {
			name = pushNames[lidID]
		}
	}

	lastTsMs := normalizeTimestampMs(conv.GetLastMsgTimestamp())
	if lastTsMs == 0 {
		lastTsMs = normalizeTimestampMs(conv.GetConversationTimestamp())
	}

	var lastMsgID string
	var lastMsgText string
	var lastMsgKind string
	var lastMsgSenderJID string
	var lastMsgPushName string
	var lastMsgFromMe bool
	var lastMsgStatus string
	var newestMsgTs int64

	for _, hmsg := range conv.GetMessages() {
		if hmsg == nil {
			continue
		}
		wm := hmsg.GetMessage()
		if wm == nil {
			continue
		}
		if ts := normalizeTimestampMs(wm.GetMessageTimestamp()); ts <= 0 || ts < newestMsgTs {
			continue
		}
		id, summary, kind, status, senderJID, pushName, fromMe, tsMs, valid := summarizeWebMessageForChat(wm)
		if !valid {
			continue
		}
		newestMsgTs = tsMs
		lastMsgID = id
		lastMsgKind = kind
		lastMsgSenderJID = senderJID
		lastMsgPushName = pushName
		lastMsgFromMe = fromMe
		lastMsgStatus = status
		if summary != "" {
			lastMsgText = summary
		}
	}

	if lastTsMs == 0 && newestMsgTs > 0 {
		lastTsMs = newestMsgTs
	}

	var lastMsgSenderName string
	if isGroup && !lastMsgFromMe && lastMsgID != "" {
		origSender := lastMsgSenderJID
		resolvedSender := origSender
		if resolveJID != nil && resolvedSender != "" {
			if r := resolveJID(resolvedSender); r != "" {
				resolvedSender = r
			}
		}
		if lookupContact != nil {
			if resolvedSender != "" {
				lastMsgSenderName = lookupContact(resolvedSender)
			}
			if lastMsgSenderName == "" && origSender != "" && origSender != resolvedSender {
				lastMsgSenderName = lookupContact(origSender)
			}
		}
		if lastMsgSenderName == "" {
			lastMsgSenderName = lastMsgPushName
		}
		if lastMsgSenderName == "" && pushNames != nil {
			if resolvedSender != "" {
				lastMsgSenderName = pushNames[resolvedSender]
			}
			if lastMsgSenderName == "" && origSender != "" {
				lastMsgSenderName = pushNames[origSender]
			}
		}
	}

	pinned := conv.GetPinned() > 0
	muteEndMs := normalizeMuteEndMs(conv.GetMuteEndTime())
	isMuted := muteEndMs < 0 || muteEndMs > nowMs
	if !isMuted {
		muteEndMs = 0
	}

	return ChatRecord{
		JID:               chatJID,
		Name:              name,
		IsGroup:           isGroup,
		UnreadCount:       intPtr(int(conv.GetUnreadCount())),
		Pinned:            boolPtr(pinned),
		Archived:          boolPtr(conv.GetArchived()),
		Muted:             boolPtr(isMuted),
		MutedUntilMs:      int64Ptr(muteEndMs),
		LastMsgID:         lastMsgID,
		LastMsgTsMs:       lastTsMs,
		LastMsgText:       lastMsgText,
		LastMsgFromMe:     lastMsgFromMe,
		LastMsgStatus:     lastMsgStatus,
		LastMsgSenderName: lastMsgSenderName,
		LastMsgKind:       lastMsgKind,
	}, true
}

// processHistorySync streams a WhatsApp HistorySync payload in two lightweight passes:
// Pass 1 emits chats_batch (chunks of 50) without retaining message arrays so chat rows exist first;
// Pass 2 streams messages_batch (chunks of 200) and reactions immediately with O(200) peak heap.
func processHistorySync(
	hs *waHistorySync.HistorySync,
	selfJID string,
	emitter *Emitter,
	lookupContact func(jid string) string,
	resolveJID ...func(jid string) string,
) {
	if hs == nil {
		return
	}

	var baseResolver func(string) string
	if len(resolveJID) > 0 {
		baseResolver = resolveJID[0]
	}

	lidToPN := make(map[string]string)
	for _, m := range hs.GetPhoneNumberToLidMappings() {
		if m == nil {
			continue
		}
		lid := normalizeJIDString(m.GetLidJID())
		pn := normalizeJIDString(m.GetPnJID())
		if lid != "" && pn != "" {
			lidToPN[lid] = pn
		}
	}
	for _, conv := range hs.GetConversations() {
		if conv == nil {
			continue
		}
		pn := normalizeJIDString(conv.GetPnJID())
		if pn == "" {
			continue
		}
		if lid := normalizeJIDString(conv.GetLidJID()); lid != "" {
			lidToPN[lid] = pn
		}
		if id := normalizeJIDString(conv.GetID()); isLIDJIDString(id) {
			lidToPN[id] = pn
		}
	}

	combinedResolve := func(raw string) string {
		norm := normalizeJIDString(raw)
		if norm == "" {
			return ""
		}
		if pn, ok := lidToPN[norm]; ok && pn != "" {
			return pn
		}
		if baseResolver != nil {
			if resolved := baseResolver(norm); resolved != "" {
				if resolved != norm {
					lidToPN[norm] = resolved
				}
				return resolved
			}
		}
		return norm
	}

	pushNames := make(map[string]string, len(hs.GetPushnames()))
	for _, pn := range hs.GetPushnames() {
		if pn == nil || pn.GetID() == "" || pn.GetPushname() == "" {
			continue
		}
		id := combinedResolve(pn.GetID())
		pushNames[id] = pn.GetPushname()
	}

	convs := hs.GetConversations()
	nowMs := time.Now().UnixMilli()

	// Pass 1: emit all chats in chunks of ChatsBatchSize (50) without retaining message arrays.
	chatBatch := make([]ChatRecord, 0, ChatsBatchSize)
	for _, conv := range convs {
		chat, ok := extractConversationMeta(conv, nowMs, pushNames, lookupContact, combinedResolve)
		if !ok {
			continue
		}
		chatBatch = append(chatBatch, chat)
		if len(chatBatch) >= ChatsBatchSize {
			emitter.EmitChatsBatch(chatBatch)
			clear(chatBatch)
			chatBatch = chatBatch[:0]
		}
	}
	if len(chatBatch) > 0 {
		emitter.EmitChatsBatch(chatBatch)
		clear(chatBatch)
		chatBatch = chatBatch[:0]
	}

	// Pass 2: stream messages in bounded chunks of MessagesBatchSize (200) and emit reactions immediately.
	msgBatch := make([]MessageRecord, 0, MessagesBatchSize)
	for _, conv := range convs {
		chatJID, ok := resolveConversationJID(conv, combinedResolve)
		if !ok {
			continue
		}
		for _, hmsg := range conv.GetMessages() {
			if hmsg == nil || hmsg.GetMessage() == nil {
				continue
			}
			rec, rxns := extractWebMessage(chatJID, hmsg.GetMessage(), selfJID, pushNames, lookupContact, combinedResolve)
			if rec != nil {
				msgBatch = append(msgBatch, *rec)
				if len(msgBatch) >= MessagesBatchSize {
					emitter.EmitMessagesBatch(msgBatch)
					clear(msgBatch)
					msgBatch = msgBatch[:0]
				}
			}
			for _, rxn := range rxns {
				_ = emitter.WriteEvent(rxn)
			}
		}
	}
	if len(msgBatch) > 0 {
		emitter.EmitMessagesBatch(msgBatch)
		clear(msgBatch)
		msgBatch = msgBatch[:0]
	}
}

// extractEventMessage converts a real-time events.Message into either a MessageRecord or ReactionEvent.
func extractEventMessage(
	evt *events.Message,
	selfJID string,
	lookupContact func(jid string) string,
	resolveJID ...func(jid string) string,
) (*MessageRecord, *ReactionEvent) {
	if evt == nil {
		return nil, nil
	}
	var resolver func(string) string
	if len(resolveJID) > 0 {
		resolver = resolveJID[0]
	}

	chat := evt.Info.Chat.ToNonAD()
	if isLIDServer(chat.Server) && !evt.Info.IsGroup {
		if evt.Info.IsFromMe && !evt.Info.RecipientAlt.IsEmpty() && evt.Info.RecipientAlt.Server == types.DefaultUserServer {
			chat = evt.Info.RecipientAlt.ToNonAD()
		} else if !evt.Info.IsFromMe && !evt.Info.SenderAlt.IsEmpty() && evt.Info.SenderAlt.Server == types.DefaultUserServer {
			chat = evt.Info.SenderAlt.ToNonAD()
		}
	}
	chatJID := chat.String()
	if isLIDServer(chat.Server) && resolver != nil {
		if resolved := resolver(chatJID); resolved != "" {
			chatJID = resolved
		}
	}
	if chatJID == "" || chatJID == "status@broadcast" {
		return nil, nil
	}

	var senderJID string
	origSenderJID := evt.Info.Sender.ToNonAD().String()
	if evt.Info.IsFromMe && selfJID != "" {
		senderJID = selfJID
	} else {
		sender := evt.Info.Sender.ToNonAD()
		if isLIDServer(sender.Server) && !evt.Info.SenderAlt.IsEmpty() && evt.Info.SenderAlt.Server == types.DefaultUserServer {
			sender = evt.Info.SenderAlt.ToNonAD()
		}
		senderJID = sender.String()
		if isLIDServer(sender.Server) && resolver != nil {
			if resolved := resolver(senderJID); resolved != "" {
				senderJID = resolved
			}
		}
	}

	var senderName string
	if lookupContact != nil {
		senderName = lookupContact(senderJID)
		if senderName == "" && origSenderJID != "" && origSenderJID != senderJID {
			senderName = lookupContact(origSenderJID)
		}
	}
	if senderName == "" {
		senderName = evt.Info.PushName
	}
	tsMs := evt.Info.Timestamp.UnixMilli()

	msg := evt.Message
	if msg == nil {
		msg = evt.RawMessage
	}
	content := extractMessageContent(msg)
	if content.Skip {
		return nil, nil
	}

	if content.Kind == "reaction" {
		if content.TargetID == "" {
			return nil, nil
		}
		return nil, &ReactionEvent{
			Evt:       "reaction",
			ChatJID:   chatJID,
			TargetID:  content.TargetID,
			SenderJID: senderJID,
			Emoji:     content.Text,
			FromMe:    evt.Info.IsFromMe,
			TsMs:      tsMs,
		}
	}

	recID := evt.Info.ID
	if (content.Kind == "revoked" || content.Edited) && content.TargetID != "" {
		recID = content.TargetID
	}
	edited := content.Edited || evt.IsEdit
	recTsMs := tsMs
	if edited {
		// Preserve original message timestamp in SQLite on edits instead of jumping to the bottom.
		recTsMs = 0
	}

	status := "delivered"
	if evt.Info.IsFromMe {
		status = "sent"
	}

	replySenderName := resolveReplySenderName(content.ReplySenderJID, selfJID, nil, lookupContact, resolver)

	rec := &MessageRecord{
		ID:              recID,
		ChatJID:         chatJID,
		SenderJID:       senderJID,
		SenderName:      senderName,
		FromMe:          evt.Info.IsFromMe,
		TsMs:            recTsMs,
		Kind:            content.Kind,
		Text:            content.Text,
		Caption:         content.Caption,
		ReplyToID:       content.ReplyToID,
		ReplySenderName: replySenderName,
		ReplyPreview:    content.ReplyPreview,
		Media:           content.Media,
		ThumbB64:        content.ThumbB64,
		ExtraJSON:       content.ExtraJSON,
		Status:          status,
		Edited:          edited,
		Forwarded:       content.Forwarded,
		TargetID:        content.TargetID,
	}
	return rec, nil
}

func extractStatusUpdateEvent(
	evt *events.Message,
	selfJID string,
	lookupContact func(jid string) string,
	resolveJID func(jid string) string,
) *StatusUpdateEvent {
	if evt == nil || evt.Info.Chat.ToNonAD().String() != "status@broadcast" {
		return nil
	}
	msg := evt.Message
	if msg == nil {
		msg = evt.RawMessage
	}
	content := extractMessageContent(msg)
	if content.Skip || content.Kind == "reaction" || content.Kind == "revoked" {
		return nil
	}

	origSender := evt.Info.Sender.ToNonAD().String()
	var senderJID string
	if evt.Info.IsFromMe && selfJID != "" {
		senderJID = selfJID
	} else {
		sender := evt.Info.Sender.ToNonAD()
		if isLIDServer(sender.Server) && !evt.Info.SenderAlt.IsEmpty() && evt.Info.SenderAlt.Server == types.DefaultUserServer {
			sender = evt.Info.SenderAlt.ToNonAD()
		}
		senderJID = sender.String()
		if isLIDServer(sender.Server) && resolveJID != nil {
			if resolved := resolveJID(senderJID); resolved != "" {
				senderJID = resolved
			}
		}
	}
	if senderJID == "" {
		return nil
	}

	var senderName string
	if lookupContact != nil {
		senderName = lookupContact(senderJID)
		if senderName == "" && origSender != "" && origSender != senderJID {
			senderName = lookupContact(origSender)
		}
	}
	if senderName == "" {
		senderName = evt.Info.PushName
	}

	tsMs := evt.Info.Timestamp.UnixMilli()
	if tsMs <= 0 {
		tsMs = time.Now().UnixMilli()
	}

	return &StatusUpdateEvent{
		Evt:        "status_update",
		StatusID:   evt.Info.ID,
		SenderJID:  senderJID,
		SenderName: senderName,
		Text:       extractContentPreviewText(content),
		TsMs:       tsMs,
	}
}

func resolveCallCaller(
	meta types.BasicCallMeta,
	lookupContact func(jid string) string,
	resolveJID func(jid string) string,
) (callerJID, callerName string) {
	rawCaller := meta.CallCreator
	if rawCaller.IsEmpty() {
		rawCaller = meta.From
	}
	origJID := rawCaller.ToNonAD().String()
	caller := rawCaller.ToNonAD()
	if isLIDServer(caller.Server) && !meta.CallCreatorAlt.IsEmpty() && meta.CallCreatorAlt.Server == types.DefaultUserServer {
		caller = meta.CallCreatorAlt.ToNonAD()
	}
	callerJID = caller.String()
	if isLIDServer(caller.Server) && resolveJID != nil {
		if resolved := resolveJID(callerJID); resolved != "" {
			callerJID = resolved
		}
	}
	if lookupContact != nil {
		callerName = lookupContact(callerJID)
		if callerName == "" && origJID != "" && origJID != callerJID {
			callerName = lookupContact(origJID)
		}
	}
	return callerJID, callerName
}

func extractCallOfferEvent(
	evt *events.CallOffer,
	lookupContact func(jid string) string,
	resolveJID func(jid string) string,
) *CallLogEvent {
	if evt == nil || evt.CallID == "" {
		return nil
	}
	callerJID, callerName := resolveCallCaller(evt.BasicCallMeta, lookupContact, resolveJID)
	if callerJID == "" {
		return nil
	}
	var isVideo bool
	if evt.Data != nil {
		if _, ok := evt.Data.GetOptionalChildByTag("video"); ok {
			isVideo = true
		} else if strings.EqualFold(evt.Data.AttrGetter().OptionalString("media"), "video") {
			isVideo = true
		}
	}
	isGroup := !evt.GroupJID.IsEmpty() || evt.From.Server == types.GroupServer
	tsMs := evt.Timestamp.UnixMilli()
	if tsMs <= 0 {
		tsMs = time.Now().UnixMilli()
	}
	return &CallLogEvent{
		Evt:        "call_log",
		CallID:     evt.CallID,
		CallerJID:  callerJID,
		CallerName: callerName,
		IsVideo:    isVideo,
		IsGroup:    isGroup,
		TsMs:       tsMs,
	}
}

func extractCallOfferNoticeEvent(
	evt *events.CallOfferNotice,
	lookupContact func(jid string) string,
	resolveJID func(jid string) string,
) *CallLogEvent {
	if evt == nil || evt.CallID == "" {
		return nil
	}
	callerJID, callerName := resolveCallCaller(evt.BasicCallMeta, lookupContact, resolveJID)
	if callerJID == "" {
		return nil
	}
	isVideo := strings.EqualFold(evt.Media, "video")
	isGroup := strings.EqualFold(evt.Type, "group") || !evt.GroupJID.IsEmpty() || evt.From.Server == types.GroupServer
	tsMs := evt.Timestamp.UnixMilli()
	if tsMs <= 0 {
		tsMs = time.Now().UnixMilli()
	}
	return &CallLogEvent{
		Evt:        "call_log",
		CallID:     evt.CallID,
		CallerJID:  callerJID,
		CallerName: callerName,
		IsVideo:    isVideo,
		IsGroup:    isGroup,
		TsMs:       tsMs,
	}
}

// handleEvent dispatches whatsmeow events into NDJSON stdout events.
func (a *App) handleEvent(rawEvt any) {
	switch evt := rawEvt.(type) {
	case *events.Connected:
		a.markCurrentQRReady()

		a.mu.RLock()
		cli := a.client
		a.mu.RUnlock()

		var selfJID, pushName string
		if cli != nil && cli.Store != nil {
			if cli.Store.ID != nil {
				selfJID = cli.Store.ID.ToNonAD().String()
			}
			pushName = cli.Store.PushName
		}
		a.emitter.EmitState("connected", selfJID, pushName, "")
		// Off the event handler: the first read of the settings is a request of its own.
		a.goTracked(func() {
			cli, _, sCtx, _, release, err := a.acquireSession()
			if err != nil {
				return
			}
			defer release()
			if settings, err := cli.TryFetchPrivacySettings(sCtx, false); err == nil {
				a.hidesReadReceipts.Store(settings.ReadReceipts == types.PrivacySettingNone)
			}
		})

		if cli != nil {
			a.goTracked(func() {
				sCli, _, sCtx, _, release, err := a.acquireSession()
				if err != nil {
					return
				}
				defer release()
				if err := sCli.SendPresence(sCtx, types.PresenceAvailable); err != nil {
					a.log.Warnf("SendPresence(available) failed: %v", err)
				}
				a.pushKnownChats(sCtx, sCli)
			})
		}

	case *events.Disconnected:
		a.emitter.EmitState("disconnected", "", "", "")

	case *events.LoggedOut:
		reason := evt.PermanentDisconnectDescription()
		a.mu.RLock()
		hasClient := a.client != nil
		a.mu.RUnlock()
		if hasClient {
			// Run off whatsmeow's event goroutine so Disconnect/Close cannot deadlock.
			a.goTracked(func() { a.handleExternalLoggedOut(reason) })
		} else {
			a.handleExternalLoggedOut(reason)
		}

	case *events.StreamReplaced:
		a.emitter.EmitState("stream_replaced", "", "", evt.PermanentDisconnectDescription())

	case *events.ConnectFailure:
		a.emitter.EmitState("error", "", "", evt.PermanentDisconnectDescription())

	case *events.HistorySync:
		a.cacheHistorySyncLIDs(evt.Data)
		processHistorySync(evt.Data, a.selfJIDString(), a.emitter, a.lookupContactName, a.resolveJIDString)
		debug.FreeOSMemory()

	case *events.Message:
		a.cacheMessageEventLIDs(evt)
		if evt.Info.Chat.ToNonAD().String() == "status@broadcast" {
			if st := extractStatusUpdateEvent(evt, a.selfJIDString(), a.lookupContactName, a.resolveJIDString); st != nil {
				_ = a.emitter.WriteEvent(*st)
			}
			return
		}
		rec, rxn := extractEventMessage(evt, a.selfJIDString(), a.lookupContactName, a.resolveJIDString)
		if rxn != nil {
			_ = a.emitter.WriteEvent(*rxn)
			return
		}
		if rec == nil {
			return
		}
		if rec.Edited && rec.TargetID != "" {
			editText := rec.Text
			if editText == "" {
				editText = rec.Caption
			}
			_ = a.emitter.WriteEvent(MessageEditEvent{
				Evt:         "message_edit",
				ChatJID:     rec.ChatJID,
				TargetMsgID: rec.TargetID,
				Text:        editText,
				TsMs:        evt.Info.Timestamp.UnixMilli(),
			})
			return
		}
		_ = a.emitter.WriteEvent(MessageEvent{
			Evt:     "message",
			Message: *rec,
		})

	case *events.Star:
		chatJID := a.resolveJID(evt.ChatJID)
		if chatJID == "" || evt.MessageID == "" || evt.Action == nil {
			return
		}
		_ = a.emitter.WriteEvent(StarEvent{
			Evt:     "star",
			ChatJID: chatJID,
			MsgID:   evt.MessageID,
			Starred: evt.Action.GetStarred(),
		})

	case *events.AppState:
		if sa := evt.GetStickerAction(); sa != nil {
			isFavIdx := len(evt.Index) > 0 && evt.Index[0] == appstate.IndexFavoriteSticker
			if isFavIdx || sa.GetDirectPath() != "" {
				fileSHA := strings.TrimSpace(sa.GetImageHash())
				if fileSHA == "" && len(evt.Index) > 1 {
					fileSHA = strings.TrimSpace(evt.Index[1])
				}
				encSHA := encodeB64(sa.GetFileEncSHA256())
				stickerID := encSHA
				if stickerID == "" {
					stickerID = fileSHA
				}
				if stickerID != "" {
					mimeType := strings.TrimSpace(sa.GetMimetype())
					if mimeType == "" {
						mimeType = "image/webp"
					}
					rec := StickerRecord{
						StickerID:        stickerID,
						Favorite:         sa.GetIsFavorite(),
						IsAnimated:       sa.GetIsLottie(),
						Mime:             mimeType,
						Width:            sa.GetWidth(),
						Height:           sa.GetHeight(),
						FileLen:          sa.GetFileLength(),
						DirectPath:       sa.GetDirectPath(),
						MediaKeyB64:      encodeB64(sa.GetMediaKey()),
						FileEncSHA256B64: encSHA,
						FileSHA256B64:    fileSHA,
						TsMs:             evt.GetTimestamp(),
					}
					if a.stickerFullSync.Load() {
						a.stickerBatchMu.Lock()
						a.stickerBatch = append(a.stickerBatch, rec)
						a.stickerBatchMu.Unlock()
					} else {
						_ = a.emitter.WriteEvent(StickersSyncEvent{
							Evt:      "stickers_sync",
							Stickers: []StickerRecord{rec},
						})
					}
				}
			}
		}

	case *events.CallOffer:
		a.cacheLIDMapping(evt.CallCreator, evt.CallCreatorAlt)
		if callEvt := extractCallOfferEvent(evt, a.lookupContactName, a.resolveJIDString); callEvt != nil {
			_ = a.emitter.WriteEvent(*callEvt)
		}

	case *events.CallOfferNotice:
		a.cacheLIDMapping(evt.CallCreator, evt.CallCreatorAlt)
		if callEvt := extractCallOfferNoticeEvent(evt, a.lookupContactName, a.resolveJIDString); callEvt != nil {
			_ = a.emitter.WriteEvent(*callEvt)
		}

	case *events.PrivacySettings:
		if evt.ReadReceiptsChanged {
			a.hidesReadReceipts.Store(evt.NewSettings.ReadReceipts == types.PrivacySettingNone)
		}

	case *events.Receipt:
		chatJID := a.resolveJID(evt.Chat)
		if evt.Type == types.ReceiptTypeReadSelf {
			if chatJID != "" {
				_ = a.emitter.WriteEvent(ReadSelfEvent{
					Evt:     "read_self",
					ChatJID: chatJID,
				})
			}
			return
		}
		status := mapReceiptType(evt.Type)
		// Groups keep their read ticks whatever the setting, as on WhatsApp's own clients.
		if evt.Type == types.ReceiptTypeRead && !evt.IsGroup && a.hidesReadReceipts.Load() {
			status = "delivered"
		}
		if status == "" || len(evt.MessageIDs) == 0 {
			return
		}
		msgIDs := make([]string, len(evt.MessageIDs))
		for i, id := range evt.MessageIDs {
			msgIDs[i] = string(id)
		}
		_ = a.emitter.WriteEvent(ReceiptEvent{
			Evt:       "receipt",
			ChatJID:   chatJID,
			SenderJID: a.resolveJID(evt.Sender),
			MsgIDs:    msgIDs,
			Status:    status,
			TsMs:      evt.Timestamp.UnixMilli(),
		})

	case *events.DeleteForMe:
		chatJID := a.resolveJID(evt.ChatJID)
		if chatJID == "" || evt.MessageID == "" {
			return
		}
		_ = a.emitter.WriteEvent(DeleteForMeEvent{
			Evt:     "delete_for_me",
			ChatJID: chatJID,
			MsgID:   evt.MessageID,
		})

	case *events.ChatPresence:
		state := "paused"
		if evt.State == types.ChatPresenceComposing {
			if evt.Media == types.ChatPresenceMediaAudio {
				state = "recording"
			} else {
				state = "composing"
			}
		}
		_ = a.emitter.WriteEvent(PresenceEvent{
			Evt:       "presence",
			ChatJID:   a.resolveJID(evt.Chat),
			SenderJID: a.resolveJID(evt.Sender),
			State:     state,
		})

	case *events.Presence:
		jid := a.resolveJID(evt.From)
		state := "online"
		if evt.Unavailable {
			state = "offline"
		}
		var lastSeenMs int64
		if !evt.LastSeen.IsZero() {
			lastSeenMs = evt.LastSeen.UnixMilli()
		}
		_ = a.emitter.WriteEvent(PresenceEvent{
			Evt:        "presence",
			ChatJID:    jid,
			SenderJID:  jid,
			State:      state,
			LastSeenMs: lastSeenMs,
		})

	case *events.PushName:
		jid := a.resolveJID(evt.JID)
		name := a.lookupSavedContactName(evt.JID.ToNonAD().String())
		if name == "" {
			name = evt.NewPushName
		}
		if jid != "" && name != "" {
			a.emitter.EmitChatsBatch([]ChatRecord{{
				JID:  jid,
				Name: name,
			}})
		}

	case *events.Contact:
		jid := a.resolveJID(evt.JID)
		if jid == "" || evt.Action == nil {
			return
		}
		name := evt.Action.GetFullName()
		if name == "" {
			name = evt.Action.GetFirstName()
		}
		if name == "" {
			name = a.lookupContactName(evt.JID.ToNonAD().String())
		}
		if name != "" {
			a.emitter.EmitChatsBatch([]ChatRecord{{
				JID:  jid,
				Name: name,
			}})
		}

	case *events.Pin:
		if evt.FromFullSync && a.stickerFullSync.Load() {
			return
		}
		jid := a.resolveJID(evt.JID)
		if jid == "" || evt.Action == nil {
			return
		}
		a.emitter.EmitChatsBatch([]ChatRecord{{
			JID:     jid,
			IsGroup: evt.JID.Server == types.GroupServer,
			Pinned:  boolPtr(evt.Action.GetPinned()),
		}})

	case *events.Mute:
		if evt.FromFullSync && a.stickerFullSync.Load() {
			return
		}
		jid := a.resolveJID(evt.JID)
		if jid == "" || evt.Action == nil {
			return
		}
		var mutedUntil int64
		var isMuted bool
		if evt.Action.GetMuted() {
			endTs := evt.Action.GetMuteEndTimestamp()
			if endTs <= 0 {
				mutedUntil = -1
				isMuted = true
			} else {
				mutedUntil = normalizeTimestampMs(uint64(endTs))
				isMuted = mutedUntil > time.Now().UnixMilli()
			}
		}
		a.emitter.EmitChatsBatch([]ChatRecord{{
			JID:          jid,
			IsGroup:      evt.JID.Server == types.GroupServer,
			Muted:        boolPtr(isMuted),
			MutedUntilMs: int64Ptr(mutedUntil),
		}})

	case *events.Archive:
		if evt.FromFullSync && a.stickerFullSync.Load() {
			return
		}
		jid := a.resolveJID(evt.JID)
		if jid == "" || evt.Action == nil {
			return
		}
		a.emitter.EmitChatsBatch([]ChatRecord{{
			JID:      jid,
			IsGroup:  evt.JID.Server == types.GroupServer,
			Archived: boolPtr(evt.Action.GetArchived()),
		}})

	case *events.MarkChatAsRead:
		if evt.FromFullSync && a.stickerFullSync.Load() {
			return
		}
		jid := a.resolveJID(evt.JID)
		if jid == "" || evt.Action == nil {
			return
		}
		unread := 1
		if evt.Action.GetRead() {
			unread = 0
		}
		a.emitter.EmitChatsBatch([]ChatRecord{{
			JID:         jid,
			IsGroup:     evt.JID.Server == types.GroupServer,
			UnreadCount: intPtr(unread),
		}})

	case *events.GroupInfo:
		jid := evt.JID.ToNonAD().String()
		if jid == "" {
			return
		}
		rec := ChatRecord{JID: jid, IsGroup: true}
		changed := false
		if evt.Name != nil && evt.Name.Name != "" {
			rec.Name = evt.Name.Name
			changed = true
		}
		if evt.Topic != nil {
			rec.Topic = evt.Topic.Topic
			changed = true
		}
		if changed {
			a.emitter.EmitChatsBatch([]ChatRecord{rec})
		}

	case *events.JoinedGroup:
		jid := evt.JID.ToNonAD().String()
		if jid == "" {
			return
		}
		a.cacheGroupParticipantLIDs(&evt.GroupInfo)
		rec := buildGroupChatRecord(&evt.GroupInfo, a.selfJIDString(), a.lookupContactName, a.resolveJIDString, maxBatchGroupParticipants)
		a.emitter.EmitChatsBatch([]ChatRecord{rec})
	}
}
