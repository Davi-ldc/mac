package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"image"
	"image/color"
	_ "image/gif"
	"image/jpeg"
	_ "image/png"
	"mime"
	"net/http"
	"path/filepath"
	"runtime/debug"
	"strings"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"google.golang.org/protobuf/proto"
)

const (
	maxImageThumbDecodePixels = 20_000_000
	outgoingImageThumbMaxDim  = 160
)

func isWhatsAppDisplayableImageMime(cleanMime string) bool {
	switch cleanMime {
	case "image/jpeg", "image/jpg", "image/png", "image/webp", "image/gif":
		return true
	default:
		return false
	}
}

func encodeJPEGThumbnail(src image.Image, maxDim int) []byte {
	bounds := src.Bounds()
	srcW := bounds.Dx()
	srcH := bounds.Dy()
	if srcW <= 0 || srcH <= 0 || maxDim <= 0 {
		return nil
	}

	dstW, dstH := srcW, srcH
	if srcW > maxDim || srcH > maxDim {
		if srcW >= srcH {
			dstW = maxDim
			dstH = (srcH*maxDim + srcW/2) / srcW
		} else {
			dstH = maxDim
			dstW = (srcW*maxDim + srcH/2) / srcH
		}
		if dstW < 1 {
			dstW = 1
		}
		if dstH < 1 {
			dstH = 1
		}
	}

	dst := image.NewRGBA(image.Rect(0, 0, dstW, dstH))
	for y := 0; y < dstH; y++ {
		sy := bounds.Min.Y + (y*srcH)/dstH
		for x := 0; x < dstW; x++ {
			sx := bounds.Min.X + (x*srcW)/dstW
			r, g, b, a := src.At(sx, sy).RGBA()
			// Composite over white so transparent PNGs produce a clean JPEG preview.
			if a < 0xFFFF {
				inv := 0xFFFF - a
				r += inv
				g += inv
				b += inv
			}
			dst.SetRGBA(x, y, color.RGBA{
				R: uint8(r >> 8),
				G: uint8(g >> 8),
				B: uint8(b >> 8),
				A: 0xFF,
			})
		}
	}

	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, dst, &jpeg.Options{Quality: 60}); err != nil {
		return nil
	}
	return buf.Bytes()
}

func extractImageMetadataAndThumbnail(data []byte) (width uint32, height uint32, thumb []byte) {
	if len(data) == 0 {
		return 0, 0, nil
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || cfg.Width <= 0 || cfg.Height <= 0 {
		return 0, 0, nil
	}
	width = uint32(cfg.Width)
	height = uint32(cfg.Height)
	if int64(cfg.Width)*int64(cfg.Height) > maxImageThumbDecodePixels {
		return width, height, nil
	}
	src, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return width, height, nil
	}
	thumb = encodeJPEGThumbnail(src, outgoingImageThumbMaxDim)
	src = nil
	return width, height, thumb
}

func buildOutgoingImageMessage(
	uploadResp whatsmeow.UploadResponse,
	mimeType string,
	width uint32,
	height uint32,
	jpegThumb []byte,
	cmd *Command,
	ctxInfo *waE2E.ContextInfo,
) *waE2E.ImageMessage {
	img := &waE2E.ImageMessage{
		URL:               proto.String(uploadResp.URL),
		DirectPath:        proto.String(uploadResp.DirectPath),
		MediaKey:          uploadResp.MediaKey,
		FileEncSHA256:     uploadResp.FileEncSHA256,
		FileSHA256:        uploadResp.FileSHA256,
		FileLength:        proto.Uint64(uploadResp.FileLength),
		Mimetype:          proto.String(mimeType),
		MediaKeyTimestamp: proto.Int64(time.Now().Unix()),
		ContextInfo:       ctxInfo,
	}
	if width > 0 {
		img.Width = proto.Uint32(width)
	}
	if height > 0 {
		img.Height = proto.Uint32(height)
	}
	if len(jpegThumb) > 0 {
		img.JPEGThumbnail = jpegThumb
	}
	if cmd != nil && cmd.Caption != "" {
		img.Caption = proto.String(cmd.Caption)
	}
	return img
}

func intSliceToBytes(vals []int) []byte {
	if len(vals) == 0 {
		return nil
	}
	out := make([]byte, len(vals))
	for i, v := range vals {
		if v < 0 {
			v = 0
		} else if v > 255 {
			v = 255
		}
		out[i] = byte(v)
	}
	return out
}

func buildForwardedContextInfo() *waE2E.ContextInfo {
	return &waE2E.ContextInfo{
		IsForwarded:     proto.Bool(true),
		ForwardingScore: proto.Uint32(1),
	}
}

func buildOutgoingAudioMessage(
	uploadResp whatsmeow.UploadResponse,
	mimeType string,
	cmd *Command,
	ctxInfo *waE2E.ContextInfo,
) *waE2E.AudioMessage {
	aud := &waE2E.AudioMessage{
		URL:           proto.String(uploadResp.URL),
		DirectPath:    proto.String(uploadResp.DirectPath),
		MediaKey:      uploadResp.MediaKey,
		FileEncSHA256: uploadResp.FileEncSHA256,
		FileSHA256:    uploadResp.FileSHA256,
		FileLength:    proto.Uint64(uploadResp.FileLength),
		Mimetype:      proto.String(mimeType),
		PTT:           proto.Bool(cmd.PTT),
		ContextInfo:   ctxInfo,
	}
	if cmd.DurationSec > 0 {
		aud.Seconds = proto.Uint32(uint32(cmd.DurationSec))
	}
	if len(cmd.Waveform) > 0 {
		aud.Waveform = intSliceToBytes(cmd.Waveform)
	}
	return aud
}

func inspectWebPSticker(data []byte) (width uint32, height uint32, isAnimated bool) {
	if len(data) < 30 || string(data[0:4]) != "RIFF" || string(data[8:12]) != "WEBP" {
		return 512, 512, false
	}
	chunk := string(data[12:16])
	switch chunk {
	case "VP8X":
		flags := data[20]
		isAnimated = (flags & 0x02) != 0
		w := uint32(data[24]) | uint32(data[25])<<8 | uint32(data[26])<<16
		h := uint32(data[27]) | uint32(data[28])<<8 | uint32(data[29])<<16
		return w + 1, h + 1, isAnimated
	case "VP8 ":
		if len(data) >= 30 && data[23] == 0x9d && data[24] == 0x01 && data[25] == 0x2a {
			w := uint32(data[26]) | uint32(data[27])<<8
			h := uint32(data[28]) | uint32(data[29])<<8
			return w & 0x3FFF, h & 0x3FFF, false
		}
	case "VP8L":
		if len(data) >= 25 && data[20] == 0x2f {
			bits := uint32(data[21]) | uint32(data[22])<<8 | uint32(data[23])<<16 | uint32(data[24])<<24
			return (bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1, false
		}
	}
	return 512, 512, false
}

// SendMedia uploads a local file (TOCTOU-safe single open) and sends it as image, sticker, video, audio/ptt, or document.
func (m *MediaManager) SendMedia(ctx context.Context, client *whatsmeow.Client, emitter *Emitter, cmd *Command) {
	chatJID, err := parseJID(cmd.ChatJID)
	if err != nil {
		emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("invalid chat_jid: %v", err))
		return
	}
	ctxInfo := buildReplyContextInfo(cmd.ReplyToID, cmd.ReplySenderJID, cmd.ReplyText)
	// Fast path: re-sending a synced favorite/recent sticker directly from WhatsApp CDN metadata when no local file exists yet.
	if strings.TrimSpace(cmd.FilePath) == "" && (cmd.IsSticker || strings.EqualFold(cmd.MediaType, "sticker")) && cmd.Media != nil {
		med := cmd.Media
		mediaKey, err1 := decodeOptionalB64(med.MediaKeyB64)
		encSHA, err2 := decodeOptionalB64(med.FileEncSHA256B64)
		fileSHA, err3 := decodeOptionalB64(med.FileSHA256B64)
		if err1 != nil || err2 != nil || err3 != nil || strings.TrimSpace(med.DirectPath) == "" || len(mediaKey) == 0 {
			emitter.EmitAck(cmd.ReqID, false, "", 0, "invalid sticker media descriptor")
			return
		}
		mimeType := strings.TrimSpace(med.Mime)
		if mimeType == "" {
			mimeType = "image/webp"
		}
		w, h := med.Width, med.Height
		if w == 0 {
			w = 512
		}
		if h == 0 {
			h = 512
		}
		stk := &waE2E.StickerMessage{
			DirectPath:        proto.String(med.DirectPath),
			MediaKey:          mediaKey,
			FileEncSHA256:     encSHA,
			FileSHA256:        fileSHA,
			FileLength:        proto.Uint64(med.FileLen),
			Mimetype:          proto.String(mimeType),
			Width:             proto.Uint32(w),
			Height:            proto.Uint32(h),
			IsAnimated:        proto.Bool(med.IsAnimated || cmd.IsAnimated),
			MediaKeyTimestamp: proto.Int64(time.Now().Unix()),
			StickerSentTS:     proto.Int64(time.Now().UnixMilli()),
			ContextInfo:       ctxInfo,
		}
		resp, sendErr := client.SendMessage(ctx, chatJID, &waE2E.Message{StickerMessage: stk})
		if sendErr != nil {
			emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("send sticker: %v", sendErr))
			return
		}
		_ = emitter.WriteEvent(AckEvent{
			Evt:              "ack",
			ReqID:            cmd.ReqID,
			OK:               true,
			MsgID:            resp.ID,
			TsMs:             resp.Timestamp.UnixMilli(),
			DirectPath:       med.DirectPath,
			MediaKeyB64:      med.MediaKeyB64,
			FileEncSHA256B64: med.FileEncSHA256B64,
			FileSHA256B64:    med.FileSHA256B64,
			FileLength:       med.FileLen,
		})
		return
	}
	m.sendUploadedMedia(ctx, client, emitter, cmd, chatJID, ctxInfo)
}

func (m *MediaManager) sendUploadedMedia(
	ctx context.Context,
	client *whatsmeow.Client,
	emitter *Emitter,
	cmd *Command,
	chatJID types.JID,
	ctxInfo *waE2E.ContextInfo,
) {
	absPath, data, err := readUploadFile(cmd.FilePath)
	if err != nil {
		emitter.EmitAck(cmd.ReqID, false, "", 0, err.Error())
		return
	}
	defer func() {
		data = nil
		debug.FreeOSMemory()
	}()

	mimeType := strings.TrimSpace(cmd.Mime)
	if mimeType == "" {
		mimeType = detectMimeType(absPath, data)
	}
	cleanMime := strings.ToLower(mimeType)
	if idx := strings.IndexByte(cleanMime, ';'); idx >= 0 {
		cleanMime = strings.TrimSpace(cleanMime[:idx])
	}

	isSticker := cmd.IsSticker || strings.EqualFold(strings.TrimSpace(cmd.MediaType), "sticker") || cleanMime == "image/webp"
	var waMediaType whatsmeow.MediaType
	switch {
	case isSticker || isWhatsAppDisplayableImageMime(cleanMime):
		waMediaType = whatsmeow.MediaImage
	case strings.HasPrefix(cleanMime, "video/"):
		waMediaType = whatsmeow.MediaVideo
	case strings.HasPrefix(cleanMime, "audio/"):
		waMediaType = whatsmeow.MediaAudio
	default:
		waMediaType = whatsmeow.MediaDocument
	}

	var imgW, imgH uint32
	var imgThumb []byte
	var isAnimated bool
	if isSticker {
		isAlreadyWebP := len(data) >= 12 && string(data[0:4]) == "RIFF" && string(data[8:12]) == "WEBP"
		if !isAlreadyWebP {
			converted, cw, ch, convErr := encodeWebPSticker(data)
			if convErr != nil {
				emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("convert sticker to webp: %v", convErr))
				return
			}
			data = converted
			imgW, imgH, isAnimated = cw, ch, false
			mimeType = "image/webp"
		} else {
			imgW, imgH, isAnimated = inspectWebPSticker(data)
			if cmd.IsAnimated {
				isAnimated = true
			}
			if mimeType == "" || cleanMime == "application/octet-stream" {
				mimeType = "image/webp"
			}
		}
	} else if waMediaType == whatsmeow.MediaImage {
		imgW, imgH, imgThumb = extractImageMetadataAndThumbnail(data)
	}

	uploadResp, err := client.Upload(ctx, data, waMediaType)
	data = nil
	if err != nil {
		emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("upload media: %v", err))
		return
	}

	var msg *waE2E.Message
	switch {
	case isSticker:
		stk := &waE2E.StickerMessage{
			URL:               proto.String(uploadResp.URL),
			DirectPath:        proto.String(uploadResp.DirectPath),
			MediaKey:          uploadResp.MediaKey,
			FileEncSHA256:     uploadResp.FileEncSHA256,
			FileSHA256:        uploadResp.FileSHA256,
			FileLength:        proto.Uint64(uploadResp.FileLength),
			Mimetype:          proto.String(mimeType),
			Width:             proto.Uint32(imgW),
			Height:            proto.Uint32(imgH),
			IsAnimated:        proto.Bool(isAnimated),
			MediaKeyTimestamp: proto.Int64(time.Now().Unix()),
			StickerSentTS:     proto.Int64(time.Now().UnixMilli()),
			ContextInfo:       ctxInfo,
		}
		msg = &waE2E.Message{StickerMessage: stk}

	case waMediaType == whatsmeow.MediaImage:
		msg = &waE2E.Message{ImageMessage: buildOutgoingImageMessage(uploadResp, mimeType, imgW, imgH, imgThumb, cmd, ctxInfo)}

	case waMediaType == whatsmeow.MediaVideo:
		vid := &waE2E.VideoMessage{
			URL:           proto.String(uploadResp.URL),
			DirectPath:    proto.String(uploadResp.DirectPath),
			MediaKey:      uploadResp.MediaKey,
			FileEncSHA256: uploadResp.FileEncSHA256,
			FileSHA256:    uploadResp.FileSHA256,
			FileLength:    proto.Uint64(uploadResp.FileLength),
			Mimetype:      proto.String(mimeType),
			ContextInfo:   ctxInfo,
		}
		if cmd.Caption != "" {
			vid.Caption = proto.String(cmd.Caption)
		}
		msg = &waE2E.Message{VideoMessage: vid}

	case waMediaType == whatsmeow.MediaAudio:
		msg = &waE2E.Message{AudioMessage: buildOutgoingAudioMessage(uploadResp, mimeType, cmd, ctxInfo)}

	default:
		fileName := strings.TrimSpace(cmd.FileName)
		if fileName == "" {
			fileName = filepath.Base(absPath)
		}
		doc := &waE2E.DocumentMessage{
			URL:           proto.String(uploadResp.URL),
			DirectPath:    proto.String(uploadResp.DirectPath),
			MediaKey:      uploadResp.MediaKey,
			FileEncSHA256: uploadResp.FileEncSHA256,
			FileSHA256:    uploadResp.FileSHA256,
			FileLength:    proto.Uint64(uploadResp.FileLength),
			Mimetype:      proto.String(mimeType),
			FileName:      proto.String(fileName),
			Title:         proto.String(fileName),
			ContextInfo:   ctxInfo,
		}
		if cmd.Caption != "" {
			doc.Caption = proto.String(cmd.Caption)
		}
		msg = &waE2E.Message{DocumentMessage: doc}
	}

	resp, err := client.SendMessage(ctx, chatJID, msg)
	if err != nil {
		emitter.EmitAck(cmd.ReqID, false, "", 0, fmt.Sprintf("send media: %v", err))
		return
	}

	_ = emitter.WriteEvent(AckEvent{
		Evt:              "ack",
		ReqID:            cmd.ReqID,
		OK:               true,
		MsgID:            resp.ID,
		TsMs:             resp.Timestamp.UnixMilli(),
		DirectPath:       uploadResp.DirectPath,
		MediaKeyB64:      encodeB64(uploadResp.MediaKey),
		FileEncSHA256B64: encodeB64(uploadResp.FileEncSHA256),
		FileSHA256B64:    encodeB64(uploadResp.FileSHA256),
		FileLength:       uploadResp.FileLength,
	})
}

func buildForwardMessage(cmd *Command) (*waE2E.Message, error) {
	ctxInfo := buildForwardedContextInfo()

	if cmd.Media != nil && (strings.TrimSpace(cmd.Media.DirectPath) != "" || strings.TrimSpace(cmd.Media.MediaKeyB64) != "") {
		med := cmd.Media
		mediaKey, err := decodeOptionalB64(med.MediaKeyB64)
		if err != nil {
			return nil, fmt.Errorf("invalid media_key_b64: %w", err)
		}
		encSHA, err := decodeOptionalB64(med.FileEncSHA256B64)
		if err != nil {
			return nil, fmt.Errorf("invalid file_enc_sha256_b64: %w", err)
		}
		fileSHA, err := decodeOptionalB64(med.FileSHA256B64)
		if err != nil {
			return nil, fmt.Errorf("invalid file_sha256_b64: %w", err)
		}

		caption := cmd.Caption
		mediaType := strings.ToLower(strings.TrimSpace(med.MediaType))
		switch mediaType {
		case "image", "photo":
			img := &waE2E.ImageMessage{
				DirectPath:    proto.String(med.DirectPath),
				MediaKey:      mediaKey,
				FileEncSHA256: encSHA,
				FileSHA256:    fileSHA,
				FileLength:    proto.Uint64(med.FileLen),
				Mimetype:      proto.String(med.Mime),
				Width:         proto.Uint32(med.Width),
				Height:        proto.Uint32(med.Height),
				ContextInfo:   ctxInfo,
			}
			if caption != "" {
				img.Caption = proto.String(caption)
			}
			return &waE2E.Message{ImageMessage: img}, nil

		case "video":
			vid := &waE2E.VideoMessage{
				DirectPath:    proto.String(med.DirectPath),
				MediaKey:      mediaKey,
				FileEncSHA256: encSHA,
				FileSHA256:    fileSHA,
				FileLength:    proto.Uint64(med.FileLen),
				Mimetype:      proto.String(med.Mime),
				Width:         proto.Uint32(med.Width),
				Height:        proto.Uint32(med.Height),
				Seconds:       proto.Uint32(med.DurationSec),
				ContextInfo:   ctxInfo,
			}
			if caption != "" {
				vid.Caption = proto.String(caption)
			}
			return &waE2E.Message{VideoMessage: vid}, nil

		case "audio", "ptt":
			aud := &waE2E.AudioMessage{
				DirectPath:    proto.String(med.DirectPath),
				MediaKey:      mediaKey,
				FileEncSHA256: encSHA,
				FileSHA256:    fileSHA,
				FileLength:    proto.Uint64(med.FileLen),
				Mimetype:      proto.String(med.Mime),
				Seconds:       proto.Uint32(med.DurationSec),
				PTT:           proto.Bool(med.PTT || mediaType == "ptt"),
				Waveform:      intSliceToBytes(med.Waveform),
				ContextInfo:   ctxInfo,
			}
			return &waE2E.Message{AudioMessage: aud}, nil

		case "sticker":
			stk := &waE2E.StickerMessage{
				DirectPath:    proto.String(med.DirectPath),
				MediaKey:      mediaKey,
				FileEncSHA256: encSHA,
				FileSHA256:    fileSHA,
				FileLength:    proto.Uint64(med.FileLen),
				Mimetype:      proto.String(med.Mime),
				Width:         proto.Uint32(med.Width),
				Height:        proto.Uint32(med.Height),
				ContextInfo:   ctxInfo,
			}
			return &waE2E.Message{StickerMessage: stk}, nil

		default:
			fileName := med.FileName
			if fileName == "" {
				fileName = cmd.FileName
			}
			doc := &waE2E.DocumentMessage{
				DirectPath:    proto.String(med.DirectPath),
				MediaKey:      mediaKey,
				FileEncSHA256: encSHA,
				FileSHA256:    fileSHA,
				FileLength:    proto.Uint64(med.FileLen),
				Mimetype:      proto.String(med.Mime),
				FileName:      proto.String(fileName),
				Title:         proto.String(fileName),
				ContextInfo:   ctxInfo,
			}
			if caption != "" {
				doc.Caption = proto.String(caption)
			}
			return &waE2E.Message{DocumentMessage: doc}, nil
		}
	}

	if cmd.Text != "" {
		return &waE2E.Message{
			ExtendedTextMessage: &waE2E.ExtendedTextMessage{
				Text:        proto.String(cmd.Text),
				ContextInfo: ctxInfo,
			},
		}, nil
	}
	return nil, errors.New("forward_message requires text, media, or file_path")
}

func detectMimeType(filePath string, data []byte) string {
	if ext := filepath.Ext(filePath); ext != "" {
		if t := mime.TypeByExtension(ext); t != "" {
			return t
		}
	}
	if len(data) > 0 {
		return http.DetectContentType(data)
	}
	return "application/octet-stream"
}
