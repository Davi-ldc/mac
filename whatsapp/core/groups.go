package main

import (
	"context"
	"fmt"
	"sort"
	"strings"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

const maxBatchGroupParticipants = 64

// cacheLIDMapping records a verified LID -> phone-number JID pair in memory.
func (a *App) cacheLIDMapping(lid, pn types.JID) {
	if lid.IsEmpty() || pn.IsEmpty() {
		return
	}
	normLID := lid.ToNonAD()
	normPN := pn.ToNonAD()
	if !isLIDServer(normLID.Server) || normPN.Server != types.DefaultUserServer {
		return
	}
	if normLID.User == "" || normPN.User == "" {
		return
	}
	a.lidMu.Lock()
	if a.lidMap == nil {
		a.lidMap = make(map[string]string)
	}
	a.lidMap[normLID.String()] = normPN.String()
	a.lidMu.Unlock()
}

func (a *App) cacheLIDString(lidRaw, pnRaw string) {
	lid, err1 := types.ParseJID(strings.TrimSpace(lidRaw))
	pn, err2 := types.ParseJID(strings.TrimSpace(pnRaw))
	if err1 != nil || err2 != nil {
		return
	}
	a.cacheLIDMapping(lid, pn)
}

func isLIDJIDString(jidStr string) bool {
	return strings.HasSuffix(jidStr, "@"+types.HiddenUserServer) || strings.HasSuffix(jidStr, "@"+types.HostedLIDServer)
}

func (a *App) lookupCachedLID(lidStr string) string {
	a.lidMu.RLock()
	pn := a.lidMap[lidStr]
	a.lidMu.RUnlock()
	return pn
}

func (a *App) cacheHistorySyncLIDs(hs *waHistorySync.HistorySync) {
	if hs == nil {
		return
	}
	for _, m := range hs.GetPhoneNumberToLidMappings() {
		if m != nil {
			a.cacheLIDString(m.GetLidJID(), m.GetPnJID())
		}
	}
	for _, conv := range hs.GetConversations() {
		if conv == nil {
			continue
		}
		pn := conv.GetPnJID()
		if pn == "" {
			continue
		}
		if lid := conv.GetLidJID(); lid != "" {
			a.cacheLIDString(lid, pn)
		}
		if id := normalizeJIDString(conv.GetID()); isLIDJIDString(id) {
			a.cacheLIDString(id, pn)
		}
	}
}

func (a *App) cacheMessageEventLIDs(evt *events.Message) {
	if evt == nil {
		return
	}
	if isLIDServer(evt.Info.Sender.Server) && evt.Info.SenderAlt.Server == types.DefaultUserServer {
		a.cacheLIDMapping(evt.Info.Sender, evt.Info.SenderAlt)
	}
	if isLIDServer(evt.Info.Chat.Server) && !evt.Info.IsGroup {
		if evt.Info.IsFromMe && evt.Info.RecipientAlt.Server == types.DefaultUserServer {
			a.cacheLIDMapping(evt.Info.Chat, evt.Info.RecipientAlt)
		} else if !evt.Info.IsFromMe && evt.Info.SenderAlt.Server == types.DefaultUserServer {
			a.cacheLIDMapping(evt.Info.Chat, evt.Info.SenderAlt)
		}
	}
}

func (a *App) selfJIDString() string {
	a.mu.RLock()
	cli := a.client
	a.mu.RUnlock()
	if cli == nil || cli.Store == nil || cli.Store.ID == nil {
		return ""
	}
	return cli.Store.ID.ToNonAD().String()
}

func (a *App) resolveJID(jid types.JID) string {
	if jid.IsEmpty() {
		return ""
	}
	norm := jid.ToNonAD()
	if isLIDServer(norm.Server) {
		if cached := a.lookupCachedLID(norm.String()); cached != "" {
			return cached
		}
		a.mu.RLock()
		cli := a.client
		sCtx := a.sessionCtx
		a.mu.RUnlock()
		if sCtx == nil {
			sCtx = a.ctx
		}
		if cli != nil && cli.Store != nil && cli.Store.LIDs != nil {
			if pn, err := cli.Store.LIDs.GetPNForLID(sCtx, norm); err == nil && !pn.IsEmpty() {
				a.cacheLIDMapping(norm, pn)
				return pn.ToNonAD().String()
			}
		}
	}
	return norm.String()
}

func (a *App) resolveJIDString(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return ""
	}
	parsed, err := types.ParseJID(trimmed)
	if err != nil {
		return trimmed
	}
	return a.resolveJID(parsed)
}

// savedContactName returns only address-book / business names (never PushName).
func savedContactName(info types.ContactInfo) string {
	switch {
	case info.FullName != "":
		return info.FullName
	case info.FirstName != "":
		return info.FirstName
	case info.BusinessName != "":
		return info.BusinessName
	default:
		return ""
	}
}

func bestContactName(info types.ContactInfo) string {
	if saved := savedContactName(info); saved != "" {
		return saved
	}
	return info.PushName
}

func (a *App) getContactInfo(jidStr string) (types.ContactInfo, bool) {
	a.mu.RLock()
	cli := a.client
	sCtx := a.sessionCtx
	a.mu.RUnlock()
	if sCtx == nil {
		sCtx = a.ctx
	}
	if cli == nil || cli.Store == nil || cli.Store.Contacts == nil {
		return types.ContactInfo{}, false
	}
	jid, err := types.ParseJID(strings.TrimSpace(jidStr))
	if err != nil || jid.IsEmpty() {
		return types.ContactInfo{}, false
	}
	info, err := cli.Store.Contacts.GetContact(sCtx, jid.ToNonAD())
	if err != nil || !info.Found {
		return types.ContactInfo{}, false
	}
	return info, true
}

// lookupSavedContactName resolves LID -> PN first and queries both resolved and original JIDs,
// returning only FullName > FirstName > BusinessName (never PushName).
func (a *App) lookupSavedContactName(jidStr string) string {
	normOrig := normalizeJIDString(jidStr)
	if normOrig == "" {
		return ""
	}
	resolved := a.resolveJIDString(normOrig)
	if resolved != "" {
		if info, ok := a.getContactInfo(resolved); ok {
			if name := savedContactName(info); name != "" {
				return name
			}
		}
	}
	if normOrig != resolved {
		if info, ok := a.getContactInfo(normOrig); ok {
			if name := savedContactName(info); name != "" {
				return name
			}
		}
	}
	return ""
}

// lookupContactName resolves LID -> PN first and prefers saved contact names across both
// resolved PN and original JID before falling back to PushName.
func (a *App) lookupContactName(jidStr string) string {
	normOrig := normalizeJIDString(jidStr)
	if normOrig == "" {
		return ""
	}
	resolved := a.resolveJIDString(normOrig)

	var resolvedInfo, origInfo types.ContactInfo
	var hasResolved, hasOrig bool
	if resolved != "" {
		resolvedInfo, hasResolved = a.getContactInfo(resolved)
		if hasResolved {
			if name := savedContactName(resolvedInfo); name != "" {
				return name
			}
		}
	}
	if normOrig != resolved {
		origInfo, hasOrig = a.getContactInfo(normOrig)
		if hasOrig {
			if name := savedContactName(origInfo); name != "" {
				return name
			}
		}
	}
	if hasResolved && resolvedInfo.PushName != "" {
		return resolvedInfo.PushName
	}
	if hasOrig && origInfo.PushName != "" {
		return origInfo.PushName
	}
	return ""
}

func phoneFromJIDString(jidStr string) string {
	jid, err := types.ParseJID(strings.TrimSpace(jidStr))
	if err != nil || jid.Server != types.DefaultUserServer || jid.User == "" {
		return ""
	}
	return jid.User
}

func (a *App) cacheGroupParticipantLIDs(g *types.GroupInfo) {
	if g == nil {
		return
	}
	if !g.OwnerJID.IsEmpty() && !g.OwnerPN.IsEmpty() {
		a.cacheLIDMapping(g.OwnerJID, g.OwnerPN)
	}
	for _, p := range g.Participants {
		if !p.LID.IsEmpty() && !p.PhoneNumber.IsEmpty() {
			a.cacheLIDMapping(p.LID, p.PhoneNumber)
		}
		if isLIDServer(p.JID.Server) && !p.PhoneNumber.IsEmpty() {
			a.cacheLIDMapping(p.JID, p.PhoneNumber)
		}
		if !p.LID.IsEmpty() && p.JID.Server == types.DefaultUserServer {
			a.cacheLIDMapping(p.LID, p.JID)
		}
	}
}

func buildGroupChatRecord(
	g *types.GroupInfo,
	selfJID string,
	lookupContact func(jid string) string,
	resolveJID func(jid string) string,
	maxParticipants int,
) ChatRecord {
	rec := ChatRecord{
		JID:         g.JID.ToNonAD().String(),
		Name:        g.Name,
		IsGroup:     true,
		Topic:       g.Topic,
		IsCommunity: boolPtr(g.IsParent),
	}
	if !g.LinkedParentJID.IsEmpty() {
		rec.LinkedParentJID = g.LinkedParentJID.ToNonAD().String()
	}

	if len(g.Participants) == 0 {
		return rec
	}

	limit := len(g.Participants)
	if maxParticipants > 0 && limit > maxParticipants {
		limit = maxParticipants
	}
	participants := make([]GroupParticipantRecord, 0, limit)
	for i := 0; i < limit; i++ {
		p := g.Participants[i]
		var primaryJID string
		var lidJID string
		if !p.LID.IsEmpty() {
			lidJID = p.LID.ToNonAD().String()
		}
		switch {
		case !p.PhoneNumber.IsEmpty() && p.PhoneNumber.Server == types.DefaultUserServer:
			primaryJID = p.PhoneNumber.ToNonAD().String()
		case !p.JID.IsEmpty() && p.JID.Server == types.DefaultUserServer:
			primaryJID = p.JID.ToNonAD().String()
		case !p.JID.IsEmpty():
			primaryJID = p.JID.ToNonAD().String()
			if resolveJID != nil {
				if resolved := resolveJID(primaryJID); resolved != "" {
					primaryJID = resolved
				}
			}
		case lidJID != "":
			primaryJID = lidJID
			if resolveJID != nil {
				if resolved := resolveJID(primaryJID); resolved != "" {
					primaryJID = resolved
				}
			}
		}
		if primaryJID == "" {
			continue
		}

		var name string
		if selfJID != "" && primaryJID == selfJID {
			name = "You"
		} else {
			if lookupContact != nil {
				name = lookupContact(primaryJID)
				if name == "" && lidJID != "" && lidJID != primaryJID {
					name = lookupContact(lidJID)
				}
			}
			if name == "" {
				name = p.DisplayName
			}
			if name == "" {
				if phone := phoneFromJIDString(primaryJID); phone != "" {
					name = "+" + phone
				}
			}
		}

		participants = append(participants, GroupParticipantRecord{
			JID:     primaryJID,
			Name:    name,
			Phone:   phoneFromJIDString(primaryJID),
			IsAdmin: p.IsAdmin || p.IsSuperAdmin,
		})
	}
	rec.Participants = participants
	return rec
}

// pushKnownChats caches participant LID->PN pairs across joined groups and emits group metadata
// (title, topic, community hierarchy, capped participant list) without flooding chats_batch with
// empty 1:1 address-book contacts.
func (a *App) pushKnownChats(ctx context.Context, cli *whatsmeow.Client) {
	if cli == nil || cli.Store == nil {
		return
	}

	groups, err := cli.GetJoinedGroups(ctx)
	if err != nil {
		a.log.Warnf("GetJoinedGroups failed: %v", err)
		return
	}

	for _, g := range groups {
		a.cacheGroupParticipantLIDs(g)
	}

	selfJID := a.selfJIDString()
	batch := make([]ChatRecord, 0, ChatsBatchSize)
	flush := func() {
		if len(batch) > 0 {
			a.emitter.EmitChatsBatch(batch)
			clear(batch)
			batch = batch[:0]
		}
	}

	for _, g := range groups {
		if g == nil || g.JID.User == "" {
			continue
		}
		batch = append(batch, buildGroupChatRecord(g, selfJID, a.lookupContactName, a.resolveJIDString, maxBatchGroupParticipants))
		if len(batch) >= ChatsBatchSize {
			flush()
		}
	}
	flush()
}

func (a *App) handleGetGroupInfo(cmd *Command) {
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
	info, err := cli.GetGroupInfo(sCtx, chatJID)
	if err != nil {
		a.log.Warnf("get_group_info(%s) failed: %v", chatJID, err)
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	a.cacheGroupParticipantLIDs(info)
	rec := buildGroupChatRecord(info, a.selfJIDString(), a.lookupContactName, a.resolveJIDString, 0)
	a.emitter.EmitChatsBatch([]ChatRecord{rec})
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, "", time.Now().UnixMilli(), "")
	}
}

func isDirectContactJID(jid types.JID) bool {
	if jid.IsEmpty() || jid.User == "" {
		return false
	}
	switch jid.Server {
	case types.DefaultUserServer, types.HiddenUserServer, types.HostedLIDServer:
		return true
	default:
		return false
	}
}

func collectSortedContacts(all map[types.JID]types.ContactInfo, resolveJID func(string) string) []ContactRecord {
	type mergedContact struct {
		rec     ContactRecord
		isSaved bool
	}
	byJID := make(map[string]mergedContact, len(all))

	for rawJID, info := range all {
		if !isDirectContactJID(rawJID) {
			continue
		}
		norm := rawJID.ToNonAD().String()
		if norm == "status@broadcast" {
			continue
		}
		resolved := norm
		if resolveJID != nil {
			if r := resolveJID(norm); r != "" {
				resolved = r
			}
		}
		saved := savedContactName(info)
		name := saved
		isSaved := saved != ""
		if name == "" {
			name = info.PushName
		}
		if name == "" {
			continue
		}
		phone := phoneFromJIDString(resolved)
		if existing, ok := byJID[resolved]; ok {
			if existing.isSaved && !isSaved {
				continue
			}
			if existing.isSaved == isSaved && existing.rec.Name != "" && len(existing.rec.Name) >= len(name) {
				if existing.rec.Phone == "" && phone != "" {
					existing.rec.Phone = phone
					byJID[resolved] = existing
				}
				continue
			}
		}
		byJID[resolved] = mergedContact{
			rec: ContactRecord{
				JID:   resolved,
				Name:  name,
				Phone: phone,
			},
			isSaved: isSaved,
		}
	}

	out := make([]ContactRecord, 0, len(byJID))
	for _, mc := range byJID {
		out = append(out, mc.rec)
	}
	sort.Slice(out, func(i, j int) bool {
		li := strings.ToLower(out[i].Name)
		lj := strings.ToLower(out[j].Name)
		if li != lj {
			return li < lj
		}
		return out[i].JID < out[j].JID
	})
	return out
}

func (a *App) handleListContacts(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	defer release()

	if cli.Store == nil || cli.Store.Contacts == nil {
		_ = a.emitter.WriteEvent(ContactsListEvent{
			Evt:      "contacts_list",
			ReqID:    cmd.ReqID,
			Contacts: []ContactRecord{},
		})
		return
	}

	all, err := cli.Store.Contacts.GetAllContacts(sCtx)
	if err != nil {
		a.log.Warnf("list_contacts failed: %v", err)
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	contacts := collectSortedContacts(all, a.resolveJIDString)
	_ = a.emitter.WriteEvent(ContactsListEvent{
		Evt:      "contacts_list",
		ReqID:    cmd.ReqID,
		Contacts: contacts,
	})
}

func (a *App) handleStartChat(cmd *Command) {
	cli, _, sCtx, _, release, err := a.acquireSession()
	if err != nil {
		a.emitCmdFailure(cmd, err.Error())
		return
	}
	defer release()

	digits := cleanPhoneNumber(cmd.Phone)
	if len(digits) < 7 {
		a.emitCmdFailure(cmd, "invalid phone number")
		return
	}

	resolvedJID := digits + "@" + types.DefaultUserServer
	if cli.IsConnected() {
		resp, checkErr := cli.IsOnWhatsApp(sCtx, []string{"+" + digits})
		if checkErr != nil {
			a.log.Warnf("IsOnWhatsApp(+%s) failed (%v); falling back to direct JID", digits, checkErr)
		} else if len(resp) > 0 {
			if !resp[0].IsIn {
				a.emitCmdFailure(cmd, "phone number is not registered on WhatsApp")
				return
			}
			if !resp[0].JID.IsEmpty() {
				resolvedJID = a.resolveJID(resp[0].JID)
			}
		}
	}

	name := a.lookupContactName(resolvedJID)
	a.emitter.EmitChatsBatch([]ChatRecord{{
		JID:     resolvedJID,
		Name:    name,
		IsGroup: false,
	}})
	_ = a.emitter.WriteEvent(AckEvent{
		Evt:   "ack",
		ReqID: cmd.ReqID,
		OK:    true,
		MsgID: resolvedJID,
		JID:   resolvedJID,
		TsMs:  time.Now().UnixMilli(),
	})
}

func (a *App) handleFavoriteChat(cmd *Command) {
	if _, err := parseJID(cmd.ChatJID); err != nil {
		a.emitCmdFailure(cmd, fmt.Sprintf("invalid chat_jid: %v", err))
		return
	}
	// whatsmeow does not expose an incremental per-chat favorite appstate mutation;
	// keep favorite state cleanly local-first and acknowledge without error.
	if cmd.ReqID != "" {
		a.emitter.EmitAck(cmd.ReqID, true, "", time.Now().UnixMilli(), "")
	}
}
