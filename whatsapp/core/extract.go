package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"math"
	"strings"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/proto/waWeb"
	"go.mau.fi/whatsmeow/types"
)

const maxInlineThumbBytes = 48 * 1024

// extractedContent holds the parsed payload of a waE2E.Message.
type extractedContent struct {
	Kind           string
	Text           string
	Caption        string
	ReplyToID      string
	ReplySenderJID string
	ReplyPreview   string
	Media          *MediaMeta
	ThumbB64       string
	ExtraJSON      string
	Edited         bool
	Forwarded      bool
	TargetID       string
	Skip           bool
}

func encodeThumbB64(b []byte) string {
	if len(b) == 0 || len(b) > maxInlineThumbBytes {
		return ""
	}
	return base64.StdEncoding.EncodeToString(b)
}

func marshalExtraJSON(v any) string {
	b, err := json.Marshal(v)
	if err != nil || len(b) == 0 {
		return ""
	}
	return string(b)
}

type parsedVCardContact struct {
	Name   string   `json:"name"`
	Phones []string `json:"phones,omitempty"`
	Emails []string `json:"emails,omitempty"`
	Org    string   `json:"org,omitempty"`
	WAID   string   `json:"waid,omitempty"`
	VCard  string   `json:"vcard,omitempty"`
}

func parseVCardContact(displayName, vcard string) parsedVCardContact {
	c := parsedVCardContact{
		Name:  strings.TrimSpace(displayName),
		VCard: strings.TrimSpace(vcard),
	}
	if len(c.VCard) > 16*1024 {
		c.VCard = c.VCard[:16*1024]
	}
	phoneSeen := map[string]bool{}
	emailSeen := map[string]bool{}

	// Unfold RFC 6350 continuation lines (CRLF + space/tab).
	normalized := strings.ReplaceAll(vcard, "\r\n", "\n")
	normalized = strings.ReplaceAll(normalized, "\r", "\n")
	normalized = strings.ReplaceAll(normalized, "\n ", "")
	normalized = strings.ReplaceAll(normalized, "\n\t", "")

	for _, rawLine := range strings.Split(normalized, "\n") {
		line := strings.TrimSpace(rawLine)
		if line == "" {
			continue
		}
		colonIdx := strings.IndexByte(line, ':')
		if colonIdx <= 0 {
			continue
		}
		left := line[:colonIdx]
		val := strings.TrimSpace(line[colonIdx+1:])
		if val == "" {
			continue
		}
		parts := strings.Split(left, ";")
		prop := strings.ToUpper(strings.TrimSpace(parts[0]))
		if dot := strings.LastIndexByte(prop, '.'); dot >= 0 {
			prop = prop[dot+1:]
		}
		switch prop {
		case "FN":
			if c.Name == "" {
				c.Name = val
			}
		case "N":
			if c.Name == "" {
				nParts := strings.Split(val, ";")
				var first, last string
				if len(nParts) > 1 {
					first = strings.TrimSpace(nParts[1])
				}
				if len(nParts) > 0 {
					last = strings.TrimSpace(nParts[0])
				}
				full := strings.TrimSpace(first + " " + last)
				if full != "" {
					c.Name = full
				}
			}
		case "TEL":
			for _, param := range parts[1:] {
				upper := strings.ToUpper(strings.TrimSpace(param))
				if strings.HasPrefix(upper, "WAID=") {
					waid := strings.TrimSpace(param[5:])
					if waid != "" && c.WAID == "" {
						c.WAID = waid
					}
				}
			}
			cleanPhone := strings.TrimPrefix(val, "tel:")
			cleanPhone = strings.TrimSpace(cleanPhone)
			if cleanPhone != "" && !phoneSeen[cleanPhone] {
				phoneSeen[cleanPhone] = true
				c.Phones = append(c.Phones, cleanPhone)
			}
		case "EMAIL":
			if !emailSeen[val] {
				emailSeen[val] = true
				c.Emails = append(c.Emails, val)
			}
		case "ORG":
			org := strings.TrimSpace(strings.TrimRight(val, ";"))
			if org != "" && c.Org == "" {
				c.Org = org
			}
		}
	}
	if c.Name == "" {
		if len(c.Phones) > 0 {
			c.Name = c.Phones[0]
		} else {
			c.Name = "Contact"
		}
	}
	return c
}

func formatContactsArrayText(arr *waE2E.ContactsArrayMessage) string {
	if arr == nil {
		return "[Contacts]"
	}
	if dn := strings.TrimSpace(arr.GetDisplayName()); dn != "" {
		return dn
	}
	list := arr.GetContacts()
	if len(list) == 0 {
		return "[Contacts]"
	}
	first := strings.TrimSpace(list[0].GetDisplayName())
	if first == "" {
		first = "Contact"
	}
	if len(list) == 1 {
		return first
	}
	return fmt.Sprintf("%s and %d other contacts", first, len(list)-1)
}

func isForwardedContext(ctxInfo *waE2E.ContextInfo) bool {
	if ctxInfo == nil {
		return false
	}
	return ctxInfo.GetIsForwarded() || ctxInfo.GetForwardingScore() > 0
}

func extractContentPreviewText(content extractedContent) string {
	if content.Text != "" {
		return content.Text
	}
	if content.Caption != "" {
		return content.Caption
	}
	switch content.Kind {
	case "image":
		return "[Photo]"
	case "video":
		return "[Video]"
	case "ptt":
		return "[Voice message]"
	case "audio":
		return "[Audio]"
	case "sticker":
		return "[Sticker]"
	case "document":
		return "[Document]"
	case "contact":
		return "[Contact]"
	case "location":
		return "[Location]"
	case "poll":
		return "[Poll]"
	default:
		return ""
	}
}

// unwrapMessage unwraps WhatsApp container messages (DeviceSent, Ephemeral, ViewOnce, Edited, etc.).
func unwrapMessage(raw *waE2E.Message) (inner *waE2E.Message, isViewOnce bool, isEdit bool) {
	msg := raw
	for depth := 0; msg != nil && depth < 12; depth++ {
		switch {
		case msg.GetDeviceSentMessage().GetMessage() != nil:
			msg = msg.GetDeviceSentMessage().GetMessage()
		case msg.GetBotInvokeMessage().GetMessage() != nil:
			msg = msg.GetBotInvokeMessage().GetMessage()
		case msg.GetEphemeralMessage().GetMessage() != nil:
			msg = msg.GetEphemeralMessage().GetMessage()
		case msg.GetViewOnceMessage().GetMessage() != nil:
			isViewOnce = true
			msg = msg.GetViewOnceMessage().GetMessage()
		case msg.GetViewOnceMessageV2().GetMessage() != nil:
			isViewOnce = true
			msg = msg.GetViewOnceMessageV2().GetMessage()
		case msg.GetViewOnceMessageV2Extension().GetMessage() != nil:
			isViewOnce = true
			msg = msg.GetViewOnceMessageV2Extension().GetMessage()
		case msg.GetSpoilerMessage().GetMessage() != nil:
			msg = msg.GetSpoilerMessage().GetMessage()
		case msg.GetGroupMentionedMessage().GetMessage() != nil:
			msg = msg.GetGroupMentionedMessage().GetMessage()
		case msg.GetAudioStickerMessage().GetMessage() != nil:
			msg = msg.GetAudioStickerMessage().GetMessage()
		case msg.GetLottieStickerMessage().GetMessage() != nil:
			msg = msg.GetLottieStickerMessage().GetMessage()
		case msg.GetDocumentWithCaptionMessage().GetMessage() != nil:
			msg = msg.GetDocumentWithCaptionMessage().GetMessage()
		case msg.GetEditedMessage().GetMessage() != nil:
			isEdit = true
			msg = msg.GetEditedMessage().GetMessage()
		default:
			return msg, isViewOnce, isEdit
		}
	}
	return msg, isViewOnce, isEdit
}

func formatLocationText(loc *waE2E.LocationMessage) string {
	label := loc.GetName()
	if label == "" {
		label = loc.GetAddress()
	}
	text := fmt.Sprintf("Location: %.6f, %.6f", loc.GetDegreesLatitude(), loc.GetDegreesLongitude())
	if label != "" {
		return label + " (" + text + ")"
	}
	return text
}

func formatContactText(contact *waE2E.ContactMessage) string {
	name := contact.GetDisplayName()
	if name == "" {
		name = "Contact"
	}
	return "[Contact] " + name
}

func extractMessageContent(raw *waE2E.Message) extractedContent {
	if raw == nil {
		return extractedContent{Skip: true}
	}
	msg, _, isEdit := unwrapMessage(raw)
	if msg == nil {
		return extractedContent{Skip: true}
	}

	if pm := msg.GetProtocolMessage(); pm != nil {
		switch pm.GetType() {
		case waE2E.ProtocolMessage_REVOKE:
			return extractedContent{
				Kind:     "revoked",
				TargetID: pm.GetKey().GetID(),
			}
		case waE2E.ProtocolMessage_MESSAGE_EDIT:
			inner := extractMessageContent(pm.GetEditedMessage())
			if inner.Skip {
				return extractedContent{Skip: true}
			}
			inner.Edited = true
			inner.TargetID = pm.GetKey().GetID()
			return inner
		default:
			return extractedContent{Skip: true}
		}
	}

	if rm := msg.GetReactionMessage(); rm != nil {
		return extractedContent{
			Kind:     "reaction",
			Text:     rm.GetText(),
			TargetID: rm.GetKey().GetID(),
		}
	}

	if msg.Conversation != nil {
		return extractedContent{
			Kind:   "text",
			Text:   msg.GetConversation(),
			Edited: isEdit,
		}
	}

	if ext := msg.GetExtendedTextMessage(); ext != nil {
		ci := ext.GetContextInfo()
		replyID, replySender, replyPrev := extractContextReply(ci)
		var extra string
		title := strings.TrimSpace(ext.GetTitle())
		desc := strings.TrimSpace(ext.GetDescription())
		matched := strings.TrimSpace(ext.GetMatchedText())
		if title != "" || desc != "" {
			extra = marshalExtraJSON(map[string]any{
				"link_title": title,
				"link_desc":  desc,
				"link_url":   matched,
			})
		}
		return extractedContent{
			Kind:           "text",
			Text:           ext.GetText(),
			ReplyToID:      replyID,
			ReplySenderJID: replySender,
			ReplyPreview:   replyPrev,
			ThumbB64:       encodeThumbB64(ext.GetJPEGThumbnail()),
			ExtraJSON:      extra,
			Edited:         isEdit,
			Forwarded:      isForwardedContext(ci),
		}
	}

	if img := msg.GetImageMessage(); img != nil {
		ci := img.GetContextInfo()
		replyID, replySender, replyPrev := extractContextReply(ci)
		return extractedContent{
			Kind:           "image",
			Caption:        img.GetCaption(),
			ReplyToID:      replyID,
			ReplySenderJID: replySender,
			ReplyPreview:   replyPrev,
			ThumbB64:       encodeThumbB64(img.GetJPEGThumbnail()),
			Edited:         isEdit,
			Forwarded:      isForwardedContext(ci),
			Media: &MediaMeta{
				MediaType:        "image",
				Mime:             img.GetMimetype(),
				FileLen:          img.GetFileLength(),
				Width:            img.GetWidth(),
				Height:           img.GetHeight(),
				DirectPath:       img.GetDirectPath(),
				MediaKeyB64:      encodeB64(img.GetMediaKey()),
				FileEncSHA256B64: encodeB64(img.GetFileEncSHA256()),
				FileSHA256B64:    encodeB64(img.GetFileSHA256()),
			},
		}
	}

	if vid := msg.GetVideoMessage(); vid != nil {
		ci := vid.GetContextInfo()
		replyID, replySender, replyPrev := extractContextReply(ci)
		return extractedContent{
			Kind:           "video",
			Caption:        vid.GetCaption(),
			ReplyToID:      replyID,
			ReplySenderJID: replySender,
			ReplyPreview:   replyPrev,
			ThumbB64:       encodeThumbB64(vid.GetJPEGThumbnail()),
			Edited:         isEdit,
			Forwarded:      isForwardedContext(ci),
			Media: &MediaMeta{
				MediaType:        "video",
				Mime:             vid.GetMimetype(),
				FileLen:          vid.GetFileLength(),
				Width:            vid.GetWidth(),
				Height:           vid.GetHeight(),
				DurationSec:      vid.GetSeconds(),
				DirectPath:       vid.GetDirectPath(),
				MediaKeyB64:      encodeB64(vid.GetMediaKey()),
				FileEncSHA256B64: encodeB64(vid.GetFileEncSHA256()),
				FileSHA256B64:    encodeB64(vid.GetFileSHA256()),
			},
		}
	}

	if aud := msg.GetAudioMessage(); aud != nil {
		ci := aud.GetContextInfo()
		replyID, replySender, replyPrev := extractContextReply(ci)
		kind := "audio"
		if aud.GetPTT() {
			kind = "ptt"
		}
		return extractedContent{
			Kind:           kind,
			ReplyToID:      replyID,
			ReplySenderJID: replySender,
			ReplyPreview:   replyPrev,
			Edited:         isEdit,
			Forwarded:      isForwardedContext(ci),
			Media: &MediaMeta{
				MediaType:        "audio",
				Mime:             aud.GetMimetype(),
				FileLen:          aud.GetFileLength(),
				DurationSec:      aud.GetSeconds(),
				PTT:              aud.GetPTT(),
				Waveform:         bytesToIntSlice(aud.GetWaveform()),
				DirectPath:       aud.GetDirectPath(),
				MediaKeyB64:      encodeB64(aud.GetMediaKey()),
				FileEncSHA256B64: encodeB64(aud.GetFileEncSHA256()),
				FileSHA256B64:    encodeB64(aud.GetFileSHA256()),
			},
		}
	}

	if stk := msg.GetStickerMessage(); stk != nil {
		ci := stk.GetContextInfo()
		replyID, replySender, replyPrev := extractContextReply(ci)
		return extractedContent{
			Kind:           "sticker",
			ReplyToID:      replyID,
			ReplySenderJID: replySender,
			ReplyPreview:   replyPrev,
			ThumbB64:       encodeThumbB64(stk.GetPngThumbnail()),
			Forwarded:      isForwardedContext(ci),
			Media: &MediaMeta{
				MediaType:        "sticker",
				Mime:             stk.GetMimetype(),
				FileLen:          stk.GetFileLength(),
				Width:            stk.GetWidth(),
				Height:           stk.GetHeight(),
				IsAnimated:       stk.GetIsAnimated(),
				DirectPath:       stk.GetDirectPath(),
				MediaKeyB64:      encodeB64(stk.GetMediaKey()),
				FileEncSHA256B64: encodeB64(stk.GetFileEncSHA256()),
				FileSHA256B64:    encodeB64(stk.GetFileSHA256()),
			},
		}
	}

	if doc := msg.GetDocumentMessage(); doc != nil {
		ci := doc.GetContextInfo()
		replyID, replySender, replyPrev := extractContextReply(ci)
		fileName := doc.GetFileName()
		if fileName == "" {
			fileName = doc.GetTitle()
		}
		return extractedContent{
			Kind:           "document",
			Text:           fileName,
			Caption:        doc.GetCaption(),
			ReplyToID:      replyID,
			ReplySenderJID: replySender,
			ReplyPreview:   replyPrev,
			ThumbB64:       encodeThumbB64(doc.GetJPEGThumbnail()),
			Edited:         isEdit,
			Forwarded:      isForwardedContext(ci),
			Media: &MediaMeta{
				MediaType:        "document",
				Mime:             doc.GetMimetype(),
				FileName:         fileName,
				FileLen:          doc.GetFileLength(),
				DirectPath:       doc.GetDirectPath(),
				MediaKeyB64:      encodeB64(doc.GetMediaKey()),
				FileEncSHA256B64: encodeB64(doc.GetFileEncSHA256()),
				FileSHA256B64:    encodeB64(doc.GetFileSHA256()),
			},
		}
	}

	if loc := msg.GetLocationMessage(); loc != nil {
		ci := loc.GetContextInfo()
		replyID, replySender, replyPrev := extractContextReply(ci)
		extra := marshalExtraJSON(map[string]any{
			"lat":     loc.GetDegreesLatitude(),
			"lng":     loc.GetDegreesLongitude(),
			"name":    loc.GetName(),
			"address": loc.GetAddress(),
			"url":     loc.GetURL(),
			"live":    false,
		})
		return extractedContent{
			Kind:           "location",
			Text:           formatLocationText(loc),
			ReplyToID:      replyID,
			ReplySenderJID: replySender,
			ReplyPreview:   replyPrev,
			ThumbB64:       encodeThumbB64(loc.GetJPEGThumbnail()),
			ExtraJSON:      extra,
			Forwarded:      isForwardedContext(ci),
		}
	}

	if live := msg.GetLiveLocationMessage(); live != nil {
		ci := live.GetContextInfo()
		replyID, replySender, replyPrev := extractContextReply(ci)
		caption := strings.TrimSpace(live.GetCaption())
		text := fmt.Sprintf("Live Location: %.6f, %.6f", live.GetDegreesLatitude(), live.GetDegreesLongitude())
		if caption != "" {
			text = caption + " (" + text + ")"
		}
		extra := marshalExtraJSON(map[string]any{
			"lat":     live.GetDegreesLatitude(),
			"lng":     live.GetDegreesLongitude(),
			"name":    caption,
			"address": "",
			"url":     "",
			"live":    true,
		})
		return extractedContent{
			Kind:           "location",
			Text:           text,
			Caption:        caption,
			ReplyToID:      replyID,
			ReplySenderJID: replySender,
			ReplyPreview:   replyPrev,
			ThumbB64:       encodeThumbB64(live.GetJPEGThumbnail()),
			ExtraJSON:      extra,
			Forwarded:      isForwardedContext(ci),
		}
	}

	if contact := msg.GetContactMessage(); contact != nil {
		ci := contact.GetContextInfo()
		replyID, replySender, replyPrev := extractContextReply(ci)
		parsed := parseVCardContact(contact.GetDisplayName(), contact.GetVcard())
		extra := marshalExtraJSON(map[string]any{
			"contacts": []parsedVCardContact{parsed},
		})
		text := parsed.Name
		if len(parsed.Phones) > 0 && parsed.Phones[0] != parsed.Name {
			text = parsed.Name + " · " + parsed.Phones[0]
		}
		return extractedContent{
			Kind:           "contact",
			Text:           text,
			ReplyToID:      replyID,
			ReplySenderJID: replySender,
			ReplyPreview:   replyPrev,
			ExtraJSON:      extra,
			Forwarded:      isForwardedContext(ci),
		}
	}

	if arr := msg.GetContactsArrayMessage(); arr != nil {
		ci := arr.GetContextInfo()
		replyID, replySender, replyPrev := extractContextReply(ci)
		rawContacts := arr.GetContacts()
		parsedList := make([]parsedVCardContact, 0, len(rawContacts))
		for _, cm := range rawContacts {
			if cm == nil {
				continue
			}
			parsedList = append(parsedList, parseVCardContact(cm.GetDisplayName(), cm.GetVcard()))
		}
		if len(parsedList) == 0 {
			parsedList = append(parsedList, parsedVCardContact{Name: formatContactsArrayText(arr)})
		}
		extra := marshalExtraJSON(map[string]any{
			"display_name": strings.TrimSpace(arr.GetDisplayName()),
			"contacts":     parsedList,
		})
		return extractedContent{
			Kind:           "contact",
			Text:           formatContactsArrayText(arr),
			ReplyToID:      replyID,
			ReplySenderJID: replySender,
			ReplyPreview:   replyPrev,
			ExtraJSON:      extra,
			Forwarded:      isForwardedContext(ci),
		}
	}

	if poll := msg.GetPollCreationMessage(); poll != nil {
		return extractPollContent(poll, isEdit)
	}
	if poll := msg.GetPollCreationMessageV2(); poll != nil {
		return extractPollContent(poll, isEdit)
	}
	if poll := msg.GetPollCreationMessageV3(); poll != nil {
		return extractPollContent(poll, isEdit)
	}

	if msg.GetSenderKeyDistributionMessage() != nil {
		return extractedContent{Skip: true}
	}

	return extractedContent{Skip: true}
}

func extractPollContent(poll *waE2E.PollCreationMessage, isEdit bool) extractedContent {
	ci := poll.GetContextInfo()
	replyID, replySender, replyPrev := extractContextReply(ci)
	opts := make([]string, 0, len(poll.GetOptions()))
	for _, o := range poll.GetOptions() {
		if o != nil && strings.TrimSpace(o.GetOptionName()) != "" {
			opts = append(opts, strings.TrimSpace(o.GetOptionName()))
		}
	}
	extra := marshalExtraJSON(map[string]any{
		"name":             strings.TrimSpace(poll.GetName()),
		"options":          opts,
		"selectable_count": poll.GetSelectableOptionsCount(),
	})
	return extractedContent{
		Kind:           "poll",
		Text:           strings.TrimSpace(poll.GetName()),
		ReplyToID:      replyID,
		ReplySenderJID: replySender,
		ReplyPreview:   replyPrev,
		ExtraJSON:      extra,
		Edited:         isEdit,
		Forwarded:      isForwardedContext(ci),
	}
}

func extractContextReply(ctxInfo *waE2E.ContextInfo) (stanzaID, participantJID, preview string) {
	if ctxInfo == nil {
		return "", "", ""
	}
	return ctxInfo.GetStanzaID(), normalizeJIDString(ctxInfo.GetParticipant()), extractQuotedPreview(ctxInfo.GetQuotedMessage())
}

func resolveReplySenderName(
	participantJID string,
	selfJID string,
	pushNames map[string]string,
	lookupContact func(jid string) string,
	resolveJID func(jid string) string,
) string {
	if participantJID == "" {
		return ""
	}
	jid := participantJID
	if resolveJID != nil {
		if resolved := resolveJID(jid); resolved != "" {
			jid = resolved
		}
	}
	if selfJID != "" && jid == selfJID {
		return "You"
	}
	if lookupContact != nil {
		if name := lookupContact(jid); name != "" {
			return name
		}
		if jid != participantJID {
			if name := lookupContact(participantJID); name != "" {
				return name
			}
		}
	}
	if pushNames != nil {
		if name := pushNames[jid]; name != "" {
			return name
		}
		if name := pushNames[participantJID]; name != "" {
			return name
		}
	}
	return jid
}

func extractQuotedPreview(quoted *waE2E.Message) string {
	if quoted == nil {
		return ""
	}
	inner, _, _ := unwrapMessage(quoted)
	if inner == nil {
		return ""
	}
	switch {
	case inner.Conversation != nil:
		return truncatePreview(inner.GetConversation())
	case inner.GetExtendedTextMessage() != nil:
		return truncatePreview(inner.GetExtendedTextMessage().GetText())
	case inner.GetImageMessage() != nil:
		if cap := inner.GetImageMessage().GetCaption(); cap != "" {
			return truncatePreview(cap)
		}
		return "[Photo]"
	case inner.GetVideoMessage() != nil:
		if cap := inner.GetVideoMessage().GetCaption(); cap != "" {
			return truncatePreview(cap)
		}
		return "[Video]"
	case inner.GetAudioMessage() != nil:
		if inner.GetAudioMessage().GetPTT() {
			return "[Voice message]"
		}
		return "[Audio]"
	case inner.GetStickerMessage() != nil:
		return "[Sticker]"
	case inner.GetDocumentMessage() != nil:
		if name := inner.GetDocumentMessage().GetFileName(); name != "" {
			return truncatePreview("[Document] " + name)
		}
		return "[Document]"
	case inner.GetLocationMessage() != nil, inner.GetLiveLocationMessage() != nil:
		return "[Location]"
	case inner.GetContactMessage() != nil:
		return formatContactText(inner.GetContactMessage())
	case inner.GetContactsArrayMessage() != nil:
		return truncatePreview("[Contact] " + formatContactsArrayText(inner.GetContactsArrayMessage()))
	case inner.GetPollCreationMessage() != nil:
		return truncatePreview("[Poll] " + inner.GetPollCreationMessage().GetName())
	case inner.GetPollCreationMessageV2() != nil:
		return truncatePreview("[Poll] " + inner.GetPollCreationMessageV2().GetName())
	case inner.GetPollCreationMessageV3() != nil:
		return truncatePreview("[Poll] " + inner.GetPollCreationMessageV3().GetName())
	default:
		return ""
	}
}

func truncatePreview(s string) string {
	s = strings.TrimSpace(strings.ReplaceAll(s, "\n", " "))
	runes := []rune(s)
	if len(runes) > 120 {
		return string(runes[:120]) + "…"
	}
	return s
}

func encodeB64(b []byte) string {
	if len(b) == 0 {
		return ""
	}
	return base64.StdEncoding.EncodeToString(b)
}

func bytesToIntSlice(b []byte) []int {
	if len(b) == 0 {
		return nil
	}
	out := make([]int, len(b))
	for i, v := range b {
		out[i] = int(v)
	}
	return out
}

func normalizeJIDString(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	parsed, err := types.ParseJID(raw)
	if err != nil {
		return raw
	}
	return parsed.ToNonAD().String()
}

func isLIDServer(server string) bool {
	return server == types.HiddenUserServer || server == types.HostedLIDServer
}

func normalizeTimestampMs(ts uint64) int64 {
	if ts == 0 {
		return 0
	}
	if ts < 1_000_000_000_000 {
		return int64(ts) * 1000
	}
	return int64(ts)
}

func normalizeMuteEndMs(endTime uint64) int64 {
	if endTime == 0 {
		return 0
	}
	// WhatsApp represents "muted forever" with ^uint64(0), int64(-1), or ^uint32(0).
	if int64(endTime) < 0 || endTime == math.MaxUint32 {
		return -1
	}
	return normalizeTimestampMs(endTime)
}

// mapWebMessageStatus maps an optional WebMessageInfo.Status pointer.
// Because WebMessageInfo_ERROR has protobuf enum value 0, a nil pointer must NEVER map to "error".
func mapWebMessageStatus(st *waWeb.WebMessageInfo_Status, fromMe bool) string {
	if st == nil {
		if fromMe {
			return "sent"
		}
		return "delivered"
	}
	switch *st {
	case waWeb.WebMessageInfo_ERROR:
		return "error"
	case waWeb.WebMessageInfo_PENDING:
		return "pending"
	case waWeb.WebMessageInfo_SERVER_ACK:
		return "sent"
	case waWeb.WebMessageInfo_DELIVERY_ACK:
		return "delivered"
	case waWeb.WebMessageInfo_READ:
		return "read"
	case waWeb.WebMessageInfo_PLAYED:
		return "played"
	default:
		if fromMe {
			return "sent"
		}
		return "delivered"
	}
}

func mapReceiptType(rt types.ReceiptType) string {
	switch rt {
	case types.ReceiptTypeDelivered:
		return "delivered"
	case types.ReceiptTypeSender:
		// Sender receipts are sent to our own other devices and do not indicate recipient delivery.
		return ""
	case types.ReceiptTypeRead:
		return "read"
	case types.ReceiptTypeReadSelf:
		// Handled separately as a read_self event to clear local unread_count.
		return ""
	case types.ReceiptTypePlayed, types.ReceiptTypePlayedSelf:
		return "played"
	default:
		return ""
	}
}

// formatSystemStubText formats a system stub enum cleanly without leaking raw MessageStubParameters (JIDs/JSON).
func formatSystemStubText(stubType waWeb.WebMessageInfo_StubType) string {
	switch stubType {
	case waWeb.WebMessageInfo_GROUP_CREATE:
		return "Group created"
	case waWeb.WebMessageInfo_GROUP_CHANGE_SUBJECT:
		return "Group subject changed"
	case waWeb.WebMessageInfo_GROUP_CHANGE_ICON:
		return "Group icon changed"
	case waWeb.WebMessageInfo_GROUP_CHANGE_INVITE_LINK:
		return "Group invite link changed"
	case waWeb.WebMessageInfo_GROUP_CHANGE_DESCRIPTION:
		return "Group description changed"
	case waWeb.WebMessageInfo_GROUP_CHANGE_RESTRICT:
		return "Group settings changed"
	case waWeb.WebMessageInfo_GROUP_CHANGE_ANNOUNCE:
		return "Group messaging settings changed"
	case waWeb.WebMessageInfo_GROUP_PARTICIPANT_ADD:
		return "Participant added"
	case waWeb.WebMessageInfo_GROUP_PARTICIPANT_REMOVE:
		return "Participant removed"
	case waWeb.WebMessageInfo_GROUP_PARTICIPANT_PROMOTE:
		return "Participant made admin"
	case waWeb.WebMessageInfo_GROUP_PARTICIPANT_DEMOTE:
		return "Participant removed as admin"
	case waWeb.WebMessageInfo_GROUP_PARTICIPANT_INVITE:
		return "Participant joined via invite link"
	case waWeb.WebMessageInfo_GROUP_PARTICIPANT_LEAVE:
		return "Participant left"
	case waWeb.WebMessageInfo_GROUP_PARTICIPANT_CHANGE_NUMBER:
		return "Participant changed phone number"
	case waWeb.WebMessageInfo_E2E_IDENTITY_CHANGED:
		return "Security code changed"
	case waWeb.WebMessageInfo_E2E_ENCRYPTED, waWeb.WebMessageInfo_E2E_ENCRYPTED_NOW:
		return "Messages are end-to-end encrypted"
	case waWeb.WebMessageInfo_CALL_MISSED_VOICE:
		return "Missed voice call"
	case waWeb.WebMessageInfo_CALL_MISSED_VIDEO:
		return "Missed video call"
	case waWeb.WebMessageInfo_CALL_MISSED_GROUP_VOICE:
		return "Missed group voice call"
	case waWeb.WebMessageInfo_CALL_MISSED_GROUP_VIDEO:
		return "Missed group video call"
	default:
		name := strings.ReplaceAll(strings.ToLower(stubType.String()), "_", " ")
		if name == "" {
			return "System message"
		}
		return strings.ToUpper(name[:1]) + name[1:]
	}
}

// extractWebMessage converts a HistorySync WebMessageInfo into a MessageRecord and/or ReactionEvents.
func extractWebMessage(
	chatJID string,
	wm *waWeb.WebMessageInfo,
	selfJID string,
	pushNames map[string]string,
	lookupContact func(jid string) string,
	resolveJID func(jid string) string,
) (*MessageRecord, []ReactionEvent) {
	if wm == nil || wm.GetKey() == nil || wm.GetKey().GetID() == "" {
		return nil, nil
	}
	msgID := wm.GetKey().GetID()
	fromMe := wm.GetKey().GetFromMe()
	tsMs := normalizeTimestampMs(wm.GetMessageTimestamp())
	status := mapWebMessageStatus(wm.Status, fromMe)

	senderJID := chatJID
	if fromMe && selfJID != "" {
		senderJID = selfJID
	} else if p := wm.GetParticipant(); p != "" {
		senderJID = normalizeJIDString(p)
	} else if p := wm.GetKey().GetParticipant(); p != "" {
		senderJID = normalizeJIDString(p)
	}
	origSenderJID := senderJID
	if resolveJID != nil && senderJID != "" {
		if resolved := resolveJID(senderJID); resolved != "" {
			senderJID = resolved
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
		senderName = wm.GetPushName()
	}
	if senderName == "" && pushNames != nil {
		senderName = pushNames[senderJID]
		if senderName == "" && origSenderJID != "" {
			senderName = pushNames[origSenderJID]
		}
	}

	var reactions []ReactionEvent
	for _, r := range wm.GetReactions() {
		if r == nil || r.GetKey() == nil {
			continue
		}
		rFromMe := r.GetKey().GetFromMe()
		rSender := chatJID
		if rFromMe && selfJID != "" {
			rSender = selfJID
		} else if p := r.GetKey().GetParticipant(); p != "" {
			rSender = normalizeJIDString(p)
		}
		if resolveJID != nil && rSender != "" {
			if resolved := resolveJID(rSender); resolved != "" {
				rSender = resolved
			}
		}
		rTs := r.GetSenderTimestampMS()
		if rTs == 0 {
			rTs = tsMs
		}
		reactions = append(reactions, ReactionEvent{
			Evt:       "reaction",
			ChatJID:   chatJID,
			TargetID:  msgID,
			SenderJID: rSender,
			Emoji:     r.GetText(),
			FromMe:    rFromMe,
			TsMs:      rTs,
		})
	}

	// System stub message without an E2E message payload.
	if wm.GetMessage() == nil {
		stubType := wm.GetMessageStubType()
		if stubType == 0 || stubType == waWeb.WebMessageInfo_CIPHERTEXT {
			return nil, reactions
		}
		if stubType == waWeb.WebMessageInfo_REVOKE {
			return &MessageRecord{
				ID:         msgID,
				ChatJID:    chatJID,
				SenderJID:  senderJID,
				SenderName: senderName,
				FromMe:     fromMe,
				TsMs:       tsMs,
				Kind:       "revoked",
				Status:     status,
			}, reactions
		}
		return &MessageRecord{
			ID:         msgID,
			ChatJID:    chatJID,
			SenderJID:  senderJID,
			SenderName: senderName,
			FromMe:     fromMe,
			TsMs:       tsMs,
			Kind:       "system",
			Text:       formatSystemStubText(stubType),
			Status:     status,
		}, reactions
	}

	content := extractMessageContent(wm.GetMessage())
	if content.Skip {
		return nil, reactions
	}

	if content.Kind == "reaction" {
		if content.TargetID != "" {
			reactions = append(reactions, ReactionEvent{
				Evt:       "reaction",
				ChatJID:   chatJID,
				TargetID:  content.TargetID,
				SenderJID: senderJID,
				Emoji:     content.Text,
				FromMe:    fromMe,
				TsMs:      tsMs,
			})
		}
		return nil, reactions
	}

	recID := msgID
	if (content.Kind == "revoked" || content.Edited) && content.TargetID != "" {
		recID = content.TargetID
	}
	recTsMs := tsMs
	if content.Edited {
		// Preserve original message timestamp in SQLite on edits instead of jumping to the bottom.
		recTsMs = 0
	}

	replySenderName := resolveReplySenderName(content.ReplySenderJID, selfJID, pushNames, lookupContact, resolveJID)

	rec := &MessageRecord{
		ID:              recID,
		ChatJID:         chatJID,
		SenderJID:       senderJID,
		SenderName:      senderName,
		FromMe:          fromMe,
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
		Edited:          content.Edited,
		Forwarded:       content.Forwarded,
		TargetID:        content.TargetID,
	}
	return rec, reactions
}

// summarizeWebMessageForChat extracts only the last-message preview fields needed for Pass 1
// ChatRecord summaries without allocating MediaMeta, base64 strings, waveforms, or reactions.
func summarizeWebMessageForChat(wm *waWeb.WebMessageInfo) (id, summary, kind, status, senderJID, pushName string, fromMe bool, tsMs int64, ok bool) {
	if wm == nil || wm.GetKey() == nil || wm.GetKey().GetID() == "" {
		return "", "", "", "", "", "", false, 0, false
	}
	tsMs = normalizeTimestampMs(wm.GetMessageTimestamp())
	if tsMs <= 0 {
		return "", "", "", "", "", "", false, 0, false
	}
	id = wm.GetKey().GetID()
	fromMe = wm.GetKey().GetFromMe()
	status = mapWebMessageStatus(wm.Status, fromMe)
	pushName = wm.GetPushName()
	if !fromMe {
		if p := wm.GetParticipant(); p != "" {
			senderJID = normalizeJIDString(p)
		} else if p := wm.GetKey().GetParticipant(); p != "" {
			senderJID = normalizeJIDString(p)
		}
	}

	if wm.GetMessage() == nil {
		stubType := wm.GetMessageStubType()
		if stubType == 0 || stubType == waWeb.WebMessageInfo_CIPHERTEXT {
			return "", "", "", "", "", "", false, 0, false
		}
		if stubType == waWeb.WebMessageInfo_REVOKE {
			return id, "This message was deleted", "revoked", status, senderJID, pushName, fromMe, tsMs, true
		}
		return id, truncatePreview(formatSystemStubText(stubType)), "system", status, senderJID, pushName, fromMe, tsMs, true
	}

	inner, _, isEdit := unwrapMessage(wm.GetMessage())
	if inner == nil || isEdit {
		return "", "", "", "", "", "", false, 0, false
	}
	if pm := inner.GetProtocolMessage(); pm != nil {
		if pm.GetType() == waE2E.ProtocolMessage_REVOKE {
			if targetID := pm.GetKey().GetID(); targetID != "" {
				id = targetID
			}
			return id, "This message was deleted", "revoked", status, senderJID, pushName, fromMe, tsMs, true
		}
		return "", "", "", "", "", "", false, 0, false
	}
	if inner.GetReactionMessage() != nil {
		return "", "", "", "", "", "", false, 0, false
	}

	switch {
	case inner.Conversation != nil:
		return id, truncatePreview(inner.GetConversation()), "text", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetExtendedTextMessage() != nil:
		return id, truncatePreview(inner.GetExtendedTextMessage().GetText()), "text", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetImageMessage() != nil:
		if cap := inner.GetImageMessage().GetCaption(); cap != "" {
			return id, truncatePreview(cap), "image", status, senderJID, pushName, fromMe, tsMs, true
		}
		return id, "[Photo]", "image", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetVideoMessage() != nil:
		if cap := inner.GetVideoMessage().GetCaption(); cap != "" {
			return id, truncatePreview(cap), "video", status, senderJID, pushName, fromMe, tsMs, true
		}
		return id, "[Video]", "video", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetAudioMessage() != nil:
		if inner.GetAudioMessage().GetPTT() {
			return id, "[Voice message]", "ptt", status, senderJID, pushName, fromMe, tsMs, true
		}
		return id, "[Audio]", "audio", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetStickerMessage() != nil:
		return id, "[Sticker]", "sticker", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetDocumentMessage() != nil:
		doc := inner.GetDocumentMessage()
		name := doc.GetFileName()
		if name == "" {
			name = doc.GetTitle()
		}
		if name != "" {
			return id, truncatePreview(name), "document", status, senderJID, pushName, fromMe, tsMs, true
		}
		return id, "[Document]", "document", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetLocationMessage() != nil:
		return id, truncatePreview(formatLocationText(inner.GetLocationMessage())), "location", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetLiveLocationMessage() != nil:
		return id, truncatePreview("[Live Location] " + inner.GetLiveLocationMessage().GetCaption()), "location", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetContactMessage() != nil:
		return id, truncatePreview(formatContactText(inner.GetContactMessage())), "contact", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetContactsArrayMessage() != nil:
		return id, truncatePreview("[Contact] " + formatContactsArrayText(inner.GetContactsArrayMessage())), "contact", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetPollCreationMessage() != nil:
		return id, truncatePreview("[Poll] " + inner.GetPollCreationMessage().GetName()), "poll", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetPollCreationMessageV2() != nil:
		return id, truncatePreview("[Poll] " + inner.GetPollCreationMessageV2().GetName()), "poll", status, senderJID, pushName, fromMe, tsMs, true
	case inner.GetPollCreationMessageV3() != nil:
		return id, truncatePreview("[Poll] " + inner.GetPollCreationMessageV3().GetName()), "poll", status, senderJID, pushName, fromMe, tsMs, true
	default:
		return "", "", "", "", "", "", false, 0, false
	}
}
