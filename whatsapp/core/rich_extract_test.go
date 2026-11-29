package main

import (
	"bytes"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"strings"
	"testing"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"google.golang.org/protobuf/proto"
)

func TestRichMessageExtractionAndWebPInspection(t *testing.T) {
	t.Run("ContactMessage parses vCard phones, WAID, emails, and org", func(t *testing.T) {
		vcard := "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Maria Silva\r\nORG:Clad Inc.;\r\nTEL;type=CELL;waid=5511999998888:+55 11 99999-8888\r\nEMAIL:maria@clad.test\r\nEND:VCARD"
		msg := &waE2E.Message{
			ContactMessage: &waE2E.ContactMessage{
				DisplayName: proto.String("Maria Silva"),
				Vcard:       proto.String(vcard),
			},
		}
		got := extractMessageContent(msg)
		if got.Kind != "contact" {
			t.Fatalf("expected kind=contact, got %q", got.Kind)
		}
		if !strings.Contains(got.Text, "Maria Silva") || !strings.Contains(got.Text, "+55 11 99999-8888") {
			t.Fatalf("unexpected contact text: %q", got.Text)
		}
		var payload struct {
			Contacts []parsedVCardContact `json:"contacts"`
		}
		if err := json.Unmarshal([]byte(got.ExtraJSON), &payload); err != nil {
			t.Fatalf("unmarshal extra_json: %v", err)
		}
		if len(payload.Contacts) != 1 || payload.Contacts[0].WAID != "5511999998888" || payload.Contacts[0].Org != "Clad Inc." {
			t.Fatalf("unexpected parsed vcard contact: %+v", payload.Contacts)
		}
		if len(payload.Contacts[0].Emails) != 1 || payload.Contacts[0].Emails[0] != "maria@clad.test" {
			t.Fatalf("expected email maria@clad.test, got %+v", payload.Contacts[0].Emails)
		}
	})

	t.Run("ContactsArrayMessage extracts all shared contacts instead of skipping", func(t *testing.T) {
		msg := &waE2E.Message{
			ContactsArrayMessage: &waE2E.ContactsArrayMessage{
				DisplayName: proto.String("Team Contacts"),
				Contacts: []*waE2E.ContactMessage{
					{DisplayName: proto.String("Alice"), Vcard: proto.String("BEGIN:VCARD\nFN:Alice\nTEL;waid=5511111111111:+55 11 1111-1111\nEND:VCARD")},
					{DisplayName: proto.String("Bob"), Vcard: proto.String("BEGIN:VCARD\nFN:Bob\nTEL:+55 21 2222-2222\nEND:VCARD")},
				},
			},
		}
		got := extractMessageContent(msg)
		if got.Skip || got.Kind != "contact" {
			t.Fatalf("expected non-skipped contact kind, got skip=%v kind=%q", got.Skip, got.Kind)
		}
		var payload struct {
			DisplayName string               `json:"display_name"`
			Contacts    []parsedVCardContact `json:"contacts"`
		}
		if err := json.Unmarshal([]byte(got.ExtraJSON), &payload); err != nil {
			t.Fatalf("unmarshal extra_json: %v", err)
		}
		if len(payload.Contacts) != 2 || payload.Contacts[0].Name != "Alice" || payload.Contacts[1].Name != "Bob" {
			t.Fatalf("unexpected contacts array: %+v", payload.Contacts)
		}
	})

	t.Run("Location, Poll, ExtendedText link preview, and animated Sticker extract structured metadata and thumbnails", func(t *testing.T) {
		fakeThumb := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10}
		loc := extractMessageContent(&waE2E.Message{
			LocationMessage: &waE2E.LocationMessage{
				DegreesLatitude:  proto.Float64(-23.55052),
				DegreesLongitude: proto.Float64(-46.63331),
				Name:             proto.String("Paulista"),
				Address:          proto.String("Av. Paulista, SP"),
				JPEGThumbnail:    fakeThumb,
			},
		})
		if loc.Kind != "location" || loc.ThumbB64 == "" || !strings.Contains(loc.ExtraJSON, "Paulista") {
			t.Fatalf("unexpected location extraction: %+v", loc)
		}

		poll := extractMessageContent(&waE2E.Message{
			PollCreationMessageV3: &waE2E.PollCreationMessage{
				Name:                   proto.String("Dinner?"),
				SelectableOptionsCount: proto.Uint32(1),
				Options: []*waE2E.PollCreationMessage_Option{
					{OptionName: proto.String("Pizza")},
					{OptionName: proto.String("Sushi")},
				},
			},
		})
		if poll.Kind != "poll" || !strings.Contains(poll.ExtraJSON, "Pizza") || !strings.Contains(poll.ExtraJSON, "Sushi") {
			t.Fatalf("unexpected poll extraction: %+v", poll)
		}

		link := extractMessageContent(&waE2E.Message{
			ExtendedTextMessage: &waE2E.ExtendedTextMessage{
				Text:          proto.String("Check https://example.com"),
				MatchedText:   proto.String("https://example.com"),
				Title:         proto.String("Example Domain"),
				Description:   proto.String("Illustrative examples"),
				JPEGThumbnail: fakeThumb,
			},
		})
		if link.Kind != "text" || link.ThumbB64 == "" || !strings.Contains(link.ExtraJSON, "Example Domain") {
			t.Fatalf("unexpected link preview extraction: %+v", link)
		}

		stk := extractMessageContent(&waE2E.Message{
			StickerMessage: &waE2E.StickerMessage{
				Mimetype:     proto.String("image/webp"),
				Width:        proto.Uint32(512),
				Height:       proto.Uint32(512),
				IsAnimated:   proto.Bool(true),
				PngThumbnail: fakeThumb,
				DirectPath:   proto.String("/mms/sticker/abc"),
			},
		})
		if stk.Kind != "sticker" || stk.Media == nil || !stk.Media.IsAnimated || stk.ThumbB64 == "" {
			t.Fatalf("unexpected animated sticker extraction: %+v", stk)
		}
	})

	t.Run("inspectWebPSticker parses VP8X animated header dimensions and animation flag", func(t *testing.T) {
		buf := make([]byte, 30)
		copy(buf[0:4], "RIFF")
		copy(buf[8:12], "WEBP")
		copy(buf[12:16], "VP8X")
		buf[20] = 0x02 // ANIM bit
		// width = 512 => 511 = 0x01FF, height = 512 => 511 = 0x01FF
		buf[24], buf[25], buf[26] = 0xFF, 0x01, 0x00
		buf[27], buf[28], buf[29] = 0xFF, 0x01, 0x00
		w, h, anim := inspectWebPSticker(buf)
		if w != 512 || h != 512 || !anim {
			t.Fatalf("expected (512, 512, true), got (%d, %d, %v)", w, h, anim)
		}
	})

	t.Run("encodeWebPSticker produces compact valid 512x512 VP8L WebP from PNG", func(t *testing.T) {
		// Create a multi-color transparent gradient + shape PNG (tests both median-cut >256 colors and alpha).
		src := image.NewNRGBA(image.Rect(0, 0, 300, 200))
		for y := 20; y < 180; y++ {
			for x := 30; x < 270; x++ {
				src.SetNRGBA(x, y, color.NRGBA{
					R: uint8((x * 255) / 270),
					G: uint8((y * 255) / 180),
					B: uint8(((x + y) * 255) / 450),
					A: 255,
				})
			}
		}
		var pngBuf bytes.Buffer
		if err := png.Encode(&pngBuf, src); err != nil {
			t.Fatalf("png encode: %v", err)
		}
		webp, w, h, err := encodeWebPSticker(pngBuf.Bytes())
		if err != nil {
			t.Fatalf("encodeWebPSticker failed: %v", err)
		}
		if w != 512 || h != 512 {
			t.Fatalf("expected 512x512, got %dx%d", w, h)
		}
		if len(webp) < 25 || string(webp[0:4]) != "RIFF" || string(webp[8:12]) != "WEBP" || string(webp[12:16]) != "VP8L" {
			t.Fatalf("invalid RIFF/WEBP/VP8L header: %x", webp[:min(24, len(webp))])
		}
		if len(webp) > 100*1024 {
			t.Fatalf("sticker webp too large for WhatsApp limit: %d bytes", len(webp))
		}
		iw, ih, anim := inspectWebPSticker(webp)
		if iw != 512 || ih != 512 || anim {
			t.Fatalf("inspectWebPSticker returned (%d, %d, %v), want (512, 512, false)", iw, ih, anim)
		}
	})
}
