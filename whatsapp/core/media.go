package main

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"go.mau.fi/whatsmeow"
	"golang.org/x/sys/unix"
)

const (
	maxConcurrentDownloads    = 4
	maxConcurrentAvatars      = 4
	maxUploadFileBytes        = 100 * 1024 * 1024 // 100 MiB safety cap
	maxDownloadFileBytes      = 100 * 1024 * 1024 // 100 MiB safety cap
	maxEncryptedOverheadBytes = 64                // PKCS7 padding (<=16) + 10-byte HMAC + margin
	maxAvatarBytes            = 10 * 1024 * 1024  // 10 MiB safety cap
	avatarCacheTTL            = 24 * time.Hour
	maxAvatarRedirects        = 3
	quarantineXattrName       = "com.apple.quarantine"
)

// allowedMediaExts is the strict safe extension allowlist for downloaded media files.
var allowedMediaExts = map[string]struct{}{
	".jpg": {}, ".jpeg": {}, ".png": {}, ".webp": {}, ".gif": {}, ".heic": {},
	".mp4": {}, ".mov": {}, ".webm": {},
	".ogg": {}, ".opus": {}, ".mp3": {}, ".m4a": {}, ".wav": {}, ".aac": {},
	".pdf": {}, ".txt": {}, ".csv": {},
	".doc": {}, ".docx": {}, ".xls": {}, ".xlsx": {}, ".ppt": {}, ".pptx": {},
	".zip": {}, ".vcf": {}, ".ics": {},
}

var mimeToSafeExt = map[string]string{
	"image/jpeg":       ".jpg",
	"image/jpg":        ".jpg",
	"image/png":        ".png",
	"image/webp":       ".webp",
	"image/gif":        ".gif",
	"image/heic":       ".heic",
	"image/heif":       ".heic",
	"video/mp4":        ".mp4",
	"video/quicktime":  ".mov",
	"video/webm":       ".webm",
	"audio/ogg":        ".ogg",
	"audio/opus":       ".opus",
	"audio/mpeg":       ".mp3",
	"audio/mp3":        ".mp3",
	"audio/mp4":        ".m4a",
	"audio/m4a":        ".m4a",
	"audio/x-m4a":      ".m4a",
	"audio/wav":        ".wav",
	"audio/x-wav":      ".wav",
	"audio/aac":        ".aac",
	"application/pdf":  ".pdf",
	"text/plain":       ".txt",
	"text/csv":         ".csv",
	"application/msword": ".doc",
	"application/vnd.openxmlformats-officedocument.wordprocessingml.document": ".docx",
	"application/vnd.ms-excel": ".xls",
	"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": ".xlsx",
	"application/vnd.ms-powerpoint": ".ppt",
	"application/vnd.openxmlformats-officedocument.presentationml.presentation": ".pptx",
	"application/zip":              ".zip",
	"application/x-zip-compressed": ".zip",
	"text/vcard":                   ".vcf",
	"text/x-vcard":                 ".vcf",
	"text/calendar":                ".ics",
}

// mediaInflightKey uniquely identifies a message across chats to avoid cross-chat ID collisions.
func mediaInflightKey(chatJID, msgID string) string {
	return normalizeJIDString(chatJID) + "\x00" + strings.TrimSpace(msgID)
}

// MediaManager coordinates bounded-concurrency downloads, avatar fetches, and uploads.
type MediaManager struct {
	dataDir    string
	avatarsDir string
	filesDir   string
	httpClient *http.Client

	downloadSem chan struct{}
	avatarSem   chan struct{}

	inflightMu     sync.Mutex
	avatarInflight map[string]struct{}
	mediaInflight  map[string]struct{}
}

func NewMediaManager(dataDir string) (*MediaManager, error) {
	absDataDir, err := filepath.Abs(filepath.Clean(dataDir))
	if err != nil {
		return nil, fmt.Errorf("resolve data_dir: %w", err)
	}
	mediaDir := filepath.Join(absDataDir, "media")
	avatarsDir := filepath.Join(mediaDir, "avatars")
	filesDir := filepath.Join(mediaDir, "files")
	if err := os.MkdirAll(avatarsDir, 0o700); err != nil {
		return nil, fmt.Errorf("create avatars dir: %w", err)
	}
	if err := os.MkdirAll(filesDir, 0o700); err != nil {
		return nil, fmt.Errorf("create media files dir: %w", err)
	}
	_ = os.Chmod(mediaDir, 0o700)
	_ = os.Chmod(avatarsDir, 0o700)
	_ = os.Chmod(filesDir, 0o700)

	if resolved, err := filepath.EvalSymlinks(absDataDir); err == nil {
		absDataDir = resolved
	}
	if resolved, err := filepath.EvalSymlinks(avatarsDir); err == nil {
		avatarsDir = resolved
	}
	if resolved, err := filepath.EvalSymlinks(filesDir); err == nil {
		filesDir = resolved
	}

	httpClient := &http.Client{
		Timeout: 30 * time.Second,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) > maxAvatarRedirects {
				return errors.New("too many avatar redirects")
			}
			return validateAvatarURL(req.URL)
		},
	}

	return &MediaManager{
		dataDir:        absDataDir,
		avatarsDir:     avatarsDir,
		filesDir:       filesDir,
		httpClient:     httpClient,
		downloadSem:    make(chan struct{}, maxConcurrentDownloads),
		avatarSem:      make(chan struct{}, maxConcurrentAvatars),
		avatarInflight: make(map[string]struct{}),
		mediaInflight:  make(map[string]struct{}),
	}, nil
}

func isAllowedAvatarHost(host string) bool {
	h := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
	for _, suffix := range []string{".whatsapp.net", ".fbcdn.net", ".cdninstagram.com"} {
		if strings.HasSuffix(h, suffix) && len(h) > len(suffix) {
			return true
		}
	}
	return false
}

func validateAvatarURL(u *url.URL) error {
	if u == nil {
		return errors.New("empty avatar url")
	}
	if !strings.EqualFold(u.Scheme, "https") {
		return fmt.Errorf("disallowed avatar url scheme: %q", u.Scheme)
	}
	if p := u.Port(); p != "" && p != "443" {
		return fmt.Errorf("disallowed avatar url port: %q", p)
	}
	if !isAllowedAvatarHost(u.Hostname()) {
		return fmt.Errorf("disallowed avatar host: %q", u.Hostname())
	}
	return nil
}

// SafeAvatarFilename returns a deterministic, filesystem-safe filename for a chat/contact JID.
func SafeAvatarFilename(jid string) string {
	norm := strings.ToLower(strings.TrimSpace(jid))
	sum := sha256.Sum256([]byte(norm))
	return hex.EncodeToString(sum[:16]) + ".jpg"
}

// SafeMediaFilename returns a filesystem-safe filename for a message attachment.
// Clean alphanumeric WhatsApp message IDs are preserved directly; any ID containing
// unsafe characters or path separators is hashed to prevent traversal or collisions.
func SafeMediaFilename(msgID, mimeType, mediaType string) string {
	base := sanitizeIDToken(msgID)
	ext := extensionForMedia(mimeType, mediaType)
	return base + ext
}

func sanitizeIDToken(id string) string {
	trimmed := strings.TrimSpace(id)
	if trimmed == "" {
		sum := sha256.Sum256([]byte("empty"))
		return hex.EncodeToString(sum[:16])
	}
	valid := len(trimmed) <= 96
	if valid {
		for i := 0; i < len(trimmed); i++ {
			ch := trimmed[i]
			isAlphaNum := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')
			if !isAlphaNum && ch != '_' && ch != '-' {
				valid = false
				break
			}
		}
	}
	if valid {
		return trimmed
	}
	sum := sha256.Sum256([]byte(trimmed))
	return hex.EncodeToString(sum[:16])
}

func extensionForMedia(mimeType, mediaType string) string {
	cleanMime := strings.ToLower(strings.TrimSpace(mimeType))
	if idx := strings.IndexByte(cleanMime, ';'); idx >= 0 {
		cleanMime = strings.TrimSpace(cleanMime[:idx])
	}

	if ext, ok := mimeToSafeExt[cleanMime]; ok {
		if _, allowed := allowedMediaExts[ext]; allowed {
			return ext
		}
	}

	// Never fall back to mime.ExtensionsByType; any unknown explicit MIME defaults strictly to .bin.
	if cleanMime != "" {
		return ".bin"
	}

	switch strings.ToLower(strings.TrimSpace(mediaType)) {
	case "image":
		return ".jpg"
	case "sticker":
		return ".webp"
	case "video":
		return ".mp4"
	case "audio", "ptt":
		return ".ogg"
	default:
		return ".bin"
	}
}

func canonicalizeAllowMissing(absPath string) (string, error) {
	cur := filepath.Clean(absPath)
	var missing []string
	for {
		if _, err := os.Lstat(cur); err == nil {
			resolved, err := filepath.EvalSymlinks(cur)
			if err != nil {
				return "", err
			}
			for i := len(missing) - 1; i >= 0; i-- {
				resolved = filepath.Join(resolved, missing[i])
			}
			return filepath.Clean(resolved), nil
		} else if !os.IsNotExist(err) {
			return "", err
		}
		parent := filepath.Dir(cur)
		if parent == cur {
			return cur, nil
		}
		missing = append(missing, filepath.Base(cur))
		cur = parent
	}
}

func checkNoSymlinksBelow(rootDir, relPath string) error {
	parts := strings.Split(relPath, string(filepath.Separator))
	cur := rootDir
	for _, part := range parts {
		if part == "" || part == "." {
			continue
		}
		cur = filepath.Join(cur, part)
		info, err := os.Lstat(cur)
		if err != nil {
			if os.IsNotExist(err) {
				// Remaining components do not exist yet.
				return nil
			}
			return fmt.Errorf("lstat path component: %w", err)
		}
		if info.Mode()&os.ModeSymlink != 0 {
			return fmt.Errorf("symlink component rejected: %s", cur)
		}
	}
	return nil
}

// ValidatePathWithinDir canonicalizes baseDir and targetPath, rejects any symlink component
// inside baseDir (including at targetPath), and ensures the resolved path stays strictly inside baseDir.
func ValidatePathWithinDir(baseDir, targetPath string) (string, error) {
	absBase, err := filepath.Abs(filepath.Clean(baseDir))
	if err != nil {
		return "", fmt.Errorf("resolve base dir: %w", err)
	}
	absTarget, err := filepath.Abs(filepath.Clean(targetPath))
	if err != nil {
		return "", fmt.Errorf("resolve target path: %w", err)
	}

	// Reject a symlink directly at targetPath before evaluating symlinks.
	if info, err := os.Lstat(absTarget); err == nil {
		if info.Mode()&os.ModeSymlink != 0 {
			return "", fmt.Errorf("symlink target rejected: %s", targetPath)
		}
	} else if !os.IsNotExist(err) {
		return "", fmt.Errorf("lstat target path: %w", err)
	}

	// If lexically under absBase, check every component below absBase for symlinks
	// (catches symlinks that point to another path still inside baseDir).
	if lexRel, relErr := filepath.Rel(absBase, absTarget); relErr == nil &&
		lexRel != "." && lexRel != ".." &&
		!strings.HasPrefix(lexRel, ".."+string(filepath.Separator)) &&
		!filepath.IsAbs(lexRel) {
		if err := checkNoSymlinksBelow(absBase, lexRel); err != nil {
			return "", err
		}
	}

	canonBase, err := canonicalizeAllowMissing(absBase)
	if err != nil {
		return "", fmt.Errorf("canonicalize base dir: %w", err)
	}
	canonTarget, err := canonicalizeAllowMissing(absTarget)
	if err != nil {
		return "", fmt.Errorf("canonicalize target path: %w", err)
	}

	rel, err := filepath.Rel(canonBase, canonTarget)
	if err != nil {
		return "", fmt.Errorf("compute relative path: %w", err)
	}
	if rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) || filepath.IsAbs(rel) {
		return "", fmt.Errorf("path escapes base directory: %s", targetPath)
	}
	if err := checkNoSymlinksBelow(canonBase, rel); err != nil {
		return "", err
	}
	return canonTarget, nil
}

// openValidatedUploadFile opens filePath once and verifies via fstat that it is a non-empty regular file within size limits.
func openValidatedUploadFile(filePath string) (string, *os.File, int64, error) {
	trimmed := strings.TrimSpace(filePath)
	if trimmed == "" {
		return "", nil, 0, errors.New("file_path is required")
	}
	if strings.ContainsRune(trimmed, '\x00') {
		return "", nil, 0, errors.New("invalid file_path")
	}
	absPath, err := filepath.Abs(filepath.Clean(trimmed))
	if err != nil {
		return "", nil, 0, fmt.Errorf("resolve file_path: %w", err)
	}
	f, err := os.Open(absPath)
	if err != nil {
		return "", nil, 0, fmt.Errorf("open upload file: %w", err)
	}

	info, err := f.Stat()
	if err != nil {
		_ = f.Close()
		return "", nil, 0, fmt.Errorf("stat upload file: %w", err)
	}
	if !info.Mode().IsRegular() {
		_ = f.Close()
		return "", nil, 0, errors.New("file_path must point to a regular file")
	}
	if info.Size() == 0 {
		_ = f.Close()
		return "", nil, 0, errors.New("upload file is empty")
	}
	if info.Size() > maxUploadFileBytes {
		_ = f.Close()
		return "", nil, 0, fmt.Errorf("upload file exceeds maximum size (%d bytes)", maxUploadFileBytes)
	}
	return absPath, f, info.Size(), nil
}

// ValidateUploadFilePath verifies a local file is a readable regular file within size limits.
func ValidateUploadFilePath(filePath string) (string, int64, error) {
	absPath, f, size, err := openValidatedUploadFile(filePath)
	if err != nil {
		return "", 0, err
	}
	_ = f.Close()
	return absPath, size, nil
}

// readUploadFile opens the upload target once, stats the open fd, and reads with a hard cap to prevent TOCTOU races.
func readUploadFile(filePath string) (string, []byte, error) {
	absPath, f, _, err := openValidatedUploadFile(filePath)
	if err != nil {
		return "", nil, err
	}
	defer f.Close()

	data, err := io.ReadAll(io.LimitReader(f, maxUploadFileBytes+1))
	if err != nil {
		return "", nil, fmt.Errorf("read file: %w", err)
	}
	if len(data) == 0 {
		return "", nil, errors.New("upload file is empty")
	}
	if int64(len(data)) > maxUploadFileBytes {
		return "", nil, fmt.Errorf("upload file exceeds maximum size (%d bytes)", maxUploadFileBytes)
	}
	return absPath, data, nil
}

func applyQuarantineXattr(path string) error {
	val := fmt.Sprintf("0081;%x;WhatsApp Native;", time.Now().Unix())
	if err := unix.Lsetxattr(path, quarantineXattrName, []byte(val), 0); err != nil {
		return fmt.Errorf("lsetxattr %s: %w", quarantineXattrName, err)
	}
	return nil
}

func readQuarantineXattr(path string) (string, error) {
	n, err := unix.Lgetxattr(path, quarantineXattrName, nil)
	if err != nil {
		return "", err
	}
	if n <= 0 {
		return "", nil
	}
	buf := make([]byte, n)
	n2, err := unix.Lgetxattr(path, quarantineXattrName, buf)
	if err != nil {
		return "", err
	}
	return string(buf[:n2]), nil
}

func writeFileAtomic(dstPath string, data []byte) error {
	dir := filepath.Dir(dstPath)
	tmp, err := os.CreateTemp(dir, ".tmp-*")
	if err != nil {
		return err
	}
	tmpPath := tmp.Name()
	cleanup := true
	defer func() {
		if cleanup {
			_ = os.Remove(tmpPath)
		}
	}()

	if _, err := tmp.Write(data); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Chmod(0o600); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := applyQuarantineXattr(tmpPath); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmpPath, dstPath); err != nil {
		return err
	}
	cleanup = false
	return nil
}

// limitedFile wraps *os.File to enforce a hard byte ceiling during streaming whatsmeow downloads.
type limitedFile struct {
	f     *os.File
	limit int64
}

var _ whatsmeow.File = (*limitedFile)(nil)

func (lf *limitedFile) Read(p []byte) (int, error)                { return lf.f.Read(p) }
func (lf *limitedFile) Seek(off int64, whence int) (int64, error) { return lf.f.Seek(off, whence) }
func (lf *limitedFile) ReadAt(p []byte, off int64) (int, error)   { return lf.f.ReadAt(p, off) }
func (lf *limitedFile) Stat() (os.FileInfo, error)                { return lf.f.Stat() }

func (lf *limitedFile) Truncate(size int64) error {
	if size > lf.limit {
		return fmt.Errorf("download exceeds maximum size (%d bytes)", maxDownloadFileBytes)
	}
	return lf.f.Truncate(size)
}

func (lf *limitedFile) Write(p []byte) (int, error) {
	pos, err := lf.f.Seek(0, io.SeekCurrent)
	if err != nil {
		return 0, err
	}
	if pos+int64(len(p)) > lf.limit {
		return 0, fmt.Errorf("download exceeds maximum size (%d bytes)", maxDownloadFileBytes)
	}
	return lf.f.Write(p)
}

func (lf *limitedFile) WriteAt(p []byte, off int64) (int, error) {
	if off+int64(len(p)) > lf.limit {
		return 0, fmt.Errorf("download exceeds maximum size (%d bytes)", maxDownloadFileBytes)
	}
	return lf.f.WriteAt(p, off)
}

func decodeOptionalB64(raw string) ([]byte, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return nil, nil
	}
	decoded, err := base64.StdEncoding.DecodeString(trimmed)
	if err != nil {
		return nil, err
	}
	if len(decoded) == 0 {
		return nil, nil
	}
	return decoded, nil
}

func parseMediaType(mediaType string) (whatsmeow.MediaType, error) {
	switch strings.ToLower(strings.TrimSpace(mediaType)) {
	case "image", "sticker":
		return whatsmeow.MediaImage, nil
	case "video":
		return whatsmeow.MediaVideo, nil
	case "audio", "ptt":
		return whatsmeow.MediaAudio, nil
	case "document":
		return whatsmeow.MediaDocument, nil
	default:
		return "", fmt.Errorf("unsupported media_type: %q", mediaType)
	}
}

func (m *MediaManager) acquireInflight(table map[string]struct{}, key string) bool {
	m.inflightMu.Lock()
	defer m.inflightMu.Unlock()
	if _, exists := table[key]; exists {
		return false
	}
	table[key] = struct{}{}
	return true
}

func (m *MediaManager) releaseInflight(table map[string]struct{}, key string) {
	m.inflightMu.Lock()
	delete(table, key)
	m.inflightMu.Unlock()
}

// FetchAvatar downloads a user or group avatar with freshness caching, in-flight deduplication,
// bounded concurrency, and strict WhatsApp/CDN HTTPS URL & redirect validation.
func (m *MediaManager) FetchAvatar(ctx context.Context, client *whatsmeow.Client, emitter *Emitter, jidStr string) {
	jid, err := parseJID(jidStr)
	if err != nil {
		_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: jidStr, Error: err.Error()})
		return
	}
	normJID := jid.ToNonAD()
	key := normJID.String()

	if !m.acquireInflight(m.avatarInflight, key) {
		return
	}
	defer m.releaseInflight(m.avatarInflight, key)

	dstPath, err := ValidatePathWithinDir(m.avatarsDir, filepath.Join(m.avatarsDir, SafeAvatarFilename(key)))
	if err != nil {
		_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: key, Error: err.Error()})
		return
	}

	// Fast path: reuse fresh on-disk avatar (<24h) and reject symlinks.
	if st, statErr := os.Lstat(dstPath); statErr == nil {
		if st.Mode()&os.ModeSymlink != 0 {
			_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: key, Error: "refusing symlink at avatar path"})
			return
		}
		if st.Mode().IsRegular() && st.Size() > 0 && time.Since(st.ModTime()) < avatarCacheTTL {
			_ = emitter.WriteEvent(AvatarReadyEvent{
				Evt:  "avatar_ready",
				JID:  key,
				Path: dstPath,
			})
			return
		}
	}

	select {
	case m.avatarSem <- struct{}{}:
		defer func() { <-m.avatarSem }()
	case <-ctx.Done():
		return
	}

	picInfo, err := client.GetProfilePictureInfo(ctx, normJID, &whatsmeow.GetProfilePictureParams{
		Preview: true,
	})
	if err != nil {
		_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: key, Error: err.Error()})
		return
	}
	if picInfo == nil || picInfo.URL == "" {
		_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: key, Error: "no_profile_picture"})
		return
	}

	parsedURL, err := url.Parse(picInfo.URL)
	if err != nil {
		_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: key, Error: fmt.Sprintf("invalid avatar url: %v", err)})
		return
	}
	if err := validateAvatarURL(parsedURL); err != nil {
		_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: key, Error: err.Error()})
		return
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, picInfo.URL, nil)
	if err != nil {
		_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: key, Error: err.Error()})
		return
	}
	resp, err := m.httpClient.Do(req)
	if err != nil {
		_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: key, Error: err.Error()})
		return
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: key, Error: fmt.Sprintf("http status %d", resp.StatusCode)})
		return
	}

	data, err := io.ReadAll(io.LimitReader(resp.Body, maxAvatarBytes+1))
	if err != nil {
		_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: key, Error: err.Error()})
		return
	}
	if len(data) == 0 || len(data) > maxAvatarBytes {
		_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: key, Error: "invalid avatar payload size"})
		return
	}

	if err := writeFileAtomic(dstPath, data); err != nil {
		_ = emitter.WriteEvent(AvatarReadyEvent{Evt: "avatar_ready", JID: key, Error: err.Error()})
		return
	}

	_ = emitter.WriteEvent(AvatarReadyEvent{
		Evt:  "avatar_ready",
		JID:  key,
		Path: dstPath,
	})
}

// DownloadMedia streams and decrypts media directly to a quarantined 0600 temp file before atomic rename.
func (m *MediaManager) DownloadMedia(ctx context.Context, client *whatsmeow.Client, emitter *Emitter, cmd *Command) {
	if strings.TrimSpace(cmd.MsgID) == "" {
		_ = emitter.WriteEvent(MediaReadyEvent{Evt: "media_ready", ChatJID: cmd.ChatJID, Error: "msg_id is required"})
		return
	}
	if cmd.FileLen > maxDownloadFileBytes {
		_ = emitter.WriteEvent(MediaReadyEvent{
			Evt:     "media_ready",
			MsgID:   cmd.MsgID,
			ChatJID: cmd.ChatJID,
			Error:   fmt.Sprintf("media exceeds maximum download size (%d bytes)", maxDownloadFileBytes),
		})
		return
	}

	key := mediaInflightKey(cmd.ChatJID, cmd.MsgID)
	if !m.acquireInflight(m.mediaInflight, key) {
		return
	}
	defer m.releaseInflight(m.mediaInflight, key)

	filename := SafeMediaFilename(cmd.MsgID, cmd.Mime, cmd.MediaType)
	dstPath, err := ValidatePathWithinDir(m.filesDir, filepath.Join(m.filesDir, filename))
	if err != nil {
		_ = emitter.WriteEvent(MediaReadyEvent{Evt: "media_ready", MsgID: cmd.MsgID, ChatJID: cmd.ChatJID, Error: err.Error()})
		return
	}

	// Fast path: reuse already-downloaded regular file on disk, strictly rejecting symlinks.
	if st, statErr := os.Lstat(dstPath); statErr == nil {
		if st.Mode()&os.ModeSymlink != 0 {
			_ = emitter.WriteEvent(MediaReadyEvent{Evt: "media_ready", MsgID: cmd.MsgID, ChatJID: cmd.ChatJID, Error: "refusing symlink at media path"})
			return
		}
		if st.Mode().IsRegular() && st.Size() > 0 && st.Size() <= maxDownloadFileBytes {
			_ = emitter.WriteEvent(MediaReadyEvent{
				Evt:     "media_ready",
				MsgID:   cmd.MsgID,
				ChatJID: cmd.ChatJID,
				Path:    dstPath,
				Mime:    cmd.Mime,
			})
			return
		}
	}

	if strings.TrimSpace(cmd.DirectPath) == "" {
		_ = emitter.WriteEvent(MediaReadyEvent{
			Evt:     "media_ready",
			MsgID:   cmd.MsgID,
			ChatJID: cmd.ChatJID,
			Error:   "direct_path is required for download",
		})
		return
	}

	select {
	case m.downloadSem <- struct{}{}:
		defer func() { <-m.downloadSem }()
	case <-ctx.Done():
		return
	}

	tmp, err := os.CreateTemp(m.filesDir, ".dl-*")
	if err != nil {
		_ = emitter.WriteEvent(MediaReadyEvent{Evt: "media_ready", MsgID: cmd.MsgID, ChatJID: cmd.ChatJID, Error: err.Error()})
		return
	}
	tmpPath := tmp.Name()
	cleanup := true
	defer func() {
		if cleanup {
			_ = tmp.Close()
			_ = os.Remove(tmpPath)
		}
	}()

	if err := tmp.Chmod(0o600); err != nil {
		_ = emitter.WriteEvent(MediaReadyEvent{Evt: "media_ready", MsgID: cmd.MsgID, ChatJID: cmd.ChatJID, Error: err.Error()})
		return
	}

	lf := &limitedFile{
		f:     tmp,
		limit: maxDownloadFileBytes + maxEncryptedOverheadBytes,
	}

	mediaKey, err1 := decodeOptionalB64(cmd.MediaKeyB64)
	encSHA, err2 := decodeOptionalB64(cmd.FileEncSHA256B64)
	fileSHA, err3 := decodeOptionalB64(cmd.FileSHA256B64)

	var dlErr error
	switch {
	case err1 != nil:
		dlErr = fmt.Errorf("invalid media_key_b64: %w", err1)
	case err2 != nil:
		dlErr = fmt.Errorf("invalid file_enc_sha256_b64: %w", err2)
	case err3 != nil:
		dlErr = fmt.Errorf("invalid file_sha256_b64: %w", err3)
	case mediaKey == nil && encSHA == nil:
		if fileSHA == nil {
			dlErr = client.DownloadMediaWithOnlyPathToFile(ctx, cmd.DirectPath, lf)
		} else {
			waType, _ := parseMediaType(cmd.MediaType)
			dlErr = client.DownloadMediaWithPathToFile(ctx, cmd.DirectPath, nil, fileSHA, nil, waType, "", true, lf)
		}
	default:
		waType, err4 := parseMediaType(cmd.MediaType)
		if err4 != nil {
			dlErr = err4
		} else {
			dlErr = client.DownloadMediaWithPathToFile(ctx, cmd.DirectPath, encSHA, fileSHA, mediaKey, waType, "", false, lf)
		}
	}

	if dlErr != nil {
		_ = emitter.WriteEvent(MediaReadyEvent{
			Evt:     "media_ready",
			MsgID:   cmd.MsgID,
			ChatJID: cmd.ChatJID,
			Error:   dlErr.Error(),
		})
		return
	}

	st, err := tmp.Stat()
	if err != nil {
		_ = emitter.WriteEvent(MediaReadyEvent{Evt: "media_ready", MsgID: cmd.MsgID, ChatJID: cmd.ChatJID, Error: err.Error()})
		return
	}
	if st.Size() <= 0 {
		_ = emitter.WriteEvent(MediaReadyEvent{Evt: "media_ready", MsgID: cmd.MsgID, ChatJID: cmd.ChatJID, Error: "downloaded media is empty"})
		return
	}
	if st.Size() > maxDownloadFileBytes {
		_ = emitter.WriteEvent(MediaReadyEvent{
			Evt:     "media_ready",
			MsgID:   cmd.MsgID,
			ChatJID: cmd.ChatJID,
			Error:   fmt.Sprintf("downloaded media exceeds maximum size (%d bytes)", maxDownloadFileBytes),
		})
		return
	}

	if err := tmp.Chmod(0o600); err != nil {
		_ = emitter.WriteEvent(MediaReadyEvent{Evt: "media_ready", MsgID: cmd.MsgID, ChatJID: cmd.ChatJID, Error: err.Error()})
		return
	}
	if err := applyQuarantineXattr(tmpPath); err != nil {
		_ = emitter.WriteEvent(MediaReadyEvent{Evt: "media_ready", MsgID: cmd.MsgID, ChatJID: cmd.ChatJID, Error: err.Error()})
		return
	}
	if err := tmp.Close(); err != nil {
		_ = emitter.WriteEvent(MediaReadyEvent{Evt: "media_ready", MsgID: cmd.MsgID, ChatJID: cmd.ChatJID, Error: err.Error()})
		return
	}
	if err := os.Rename(tmpPath, dstPath); err != nil {
		_ = emitter.WriteEvent(MediaReadyEvent{Evt: "media_ready", MsgID: cmd.MsgID, ChatJID: cmd.ChatJID, Error: err.Error()})
		return
	}
	cleanup = false

	_ = emitter.WriteEvent(MediaReadyEvent{
		Evt:     "media_ready",
		MsgID:   cmd.MsgID,
		ChatJID: cmd.ChatJID,
		Path:    dstPath,
		Mime:    cmd.Mime,
	})
}
