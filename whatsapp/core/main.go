package main

import (
	"bufio"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	_ "github.com/mattn/go-sqlite3"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waCompanionReg"
	"go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/store/sqlstore"
	waLog "go.mau.fi/whatsmeow/util/log"
	"google.golang.org/protobuf/proto"
)

const (
	maxStdinLineBytes     = 4 * 1024 * 1024 // 4 MiB
	pairPhoneReadyTimeout = 8 * time.Second
)

// App owns the whatsmeow client lifecycle, media manager, and NDJSON command loop.
type App struct {
	ctx     context.Context
	cancel  context.CancelFunc
	emitter *Emitter
	log     waLog.Logger

	// lifecycleMu serializes start, logout, external logout, rollback, and final Shutdown cleanup.
	// Lock order is strictly lifecycleMu -> mu (never acquire lifecycleMu while holding mu).
	lifecycleMu sync.Mutex

	mu            sync.RWMutex
	shuttingDown  bool
	started       bool
	dataDir       string
	sqlDB         *sql.DB
	container     *sqlstore.Container
	client        *whatsmeow.Client
	media         *MediaManager
	sessionCtx    context.Context
	sessionCancel context.CancelFunc
	qrCancel      context.CancelFunc
	qrReadyCh     chan struct{}
	qrReadyClosed bool

	// The account has read receipts off: WhatsApp then shows it nobody's read ticks in
	// one-to-one chats either, which is left to each client to honour.
	hidesReadReceipts atomic.Bool

	// Serializes explicit full-sync of regular_low for favorite stickers so non-sticker
	// full-sync events (pin/archive/read) are suppressed and stickers flush in one batch.
	stickerSyncMu   sync.Mutex
	stickerFullSync atomic.Bool
	stickerBatchMu  sync.Mutex
	stickerBatch    []StickerRecord

	lidMu  sync.RWMutex
	lidMap map[string]string

	wg        sync.WaitGroup
	sessionWG sync.WaitGroup
}

func NewApp(parent context.Context, stdout io.Writer, log waLog.Logger) *App {
	ctx, cancel := context.WithCancel(parent)
	if log == nil {
		log = newStderrLogger("wa-core", os.Getenv("WA_CORE_LOG_LEVEL"))
	}
	return &App{
		ctx:     ctx,
		cancel:  cancel,
		emitter: NewEmitter(stdout),
		log:     log,
		lidMap:  make(map[string]string),
	}
}

func configureDeviceProps() {
	store.SetOSInfo("macOS", [3]uint32{15, 0, 0})
	store.DeviceProps.Os = proto.String("WhatsApp Native")
	store.DeviceProps.PlatformType = waCompanionReg.DeviceProps_DESKTOP.Enum()
}

func main() {
	configureDeviceProps()

	sigCtx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	logger := newStderrLogger("wa-core", os.Getenv("WA_CORE_LOG_LEVEL"))
	app := NewApp(sigCtx, os.Stdout, logger)
	defer app.Shutdown()

	app.RunStdinLoop(os.Stdin)
}

// RunStdinLoop reads NDJSON commands until EOF or context cancellation.
func (a *App) RunStdinLoop(r io.Reader) {
	lines := make(chan []byte, 32)
	scanErrCh := make(chan error, 1)

	go func() {
		defer close(lines)
		scanner := bufio.NewScanner(r)
		scanner.Buffer(make([]byte, 64*1024), maxStdinLineBytes)
		for scanner.Scan() {
			// Copy line slice because Scanner reuses its internal buffer on the next Scan().
			raw := scanner.Bytes()
			cp := make([]byte, len(raw))
			copy(cp, raw)
			select {
			case lines <- cp:
			case <-a.ctx.Done():
				return
			}
		}
		if err := scanner.Err(); err != nil {
			scanErrCh <- err
		}
		close(scanErrCh)
	}()

	for {
		select {
		case <-a.ctx.Done():
			return
		case line, ok := <-lines:
			if !ok {
				if err := <-scanErrCh; err != nil {
					a.log.Errorf("stdin scanner error: %v", err)
				}
				return
			}
			if len(strings.TrimSpace(string(line))) == 0 {
				continue
			}
			cmd, err := ReadCommand(line)
			if err != nil {
				a.emitter.EmitError("", "", err.Error())
				continue
			}
			a.dispatch(cmd)
		}
	}
}

// goTracked launches fn under a.wg only if Shutdown has not started, eliminating wg.Add/wg.Wait races.
func (a *App) goTracked(fn func()) bool {
	a.mu.Lock()
	if a.shuttingDown {
		a.mu.Unlock()
		return false
	}
	a.wg.Add(1)
	a.mu.Unlock()
	go func() {
		defer a.wg.Done()
		fn()
	}()
	return true
}

func (a *App) closeQRReadyLocked() {
	if a.qrReadyCh != nil && !a.qrReadyClosed {
		close(a.qrReadyCh)
		a.qrReadyClosed = true
	}
}

func (a *App) markQRReady(ch chan struct{}) {
	a.mu.Lock()
	if ch != nil && ch == a.qrReadyCh && !a.qrReadyClosed {
		close(a.qrReadyCh)
		a.qrReadyClosed = true
	}
	a.mu.Unlock()
}

func (a *App) markCurrentQRReady() {
	a.mu.Lock()
	a.closeQRReadyLocked()
	a.mu.Unlock()
}

func (a *App) resetSessionFieldsLocked() (*whatsmeow.Client, *sqlstore.Container, *sql.DB, string) {
	cli := a.client
	container := a.container
	sqlDB := a.sqlDB
	dataDir := a.dataDir
	if a.qrCancel != nil {
		a.qrCancel()
		a.qrCancel = nil
	}
	if a.sessionCancel != nil {
		a.sessionCancel()
		a.sessionCancel = nil
	}
	a.closeQRReadyLocked()
	a.client = nil
	a.container = nil
	a.sqlDB = nil
	a.media = nil
	a.sessionCtx = nil
	a.started = false
	a.lidMu.Lock()
	clear(a.lidMap)
	a.lidMu.Unlock()
	return cli, container, sqlDB, dataDir
}

func closeStore(container *sqlstore.Container, sqlDB *sql.DB) {
	if container != nil {
		_ = container.Close()
	}
	if sqlDB != nil {
		_ = sqlDB.Close()
	}
}

func (a *App) acquireSession() (*whatsmeow.Client, *MediaManager, context.Context, <-chan struct{}, func(), error) {
	a.mu.Lock()
	if a.shuttingDown || !a.started || a.client == nil || a.sessionCtx == nil {
		a.mu.Unlock()
		return nil, nil, nil, nil, nil, errors.New("client not started")
	}
	cli := a.client
	media := a.media
	sCtx := a.sessionCtx
	qrCh := a.qrReadyCh
	a.sessionWG.Add(1)
	a.mu.Unlock()
	return cli, media, sCtx, qrCh, func() { a.sessionWG.Done() }, nil
}

func (a *App) waitSessionWorkers(timeout time.Duration) {
	done := make(chan struct{})
	go func() {
		a.sessionWG.Wait()
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(timeout):
	}
}

func (a *App) Shutdown() {
	a.cancel()

	// Prevent any new goroutines from calling wg.Add before we call wg.Wait.
	a.mu.Lock()
	a.shuttingDown = true
	if a.qrCancel != nil {
		a.qrCancel()
		a.qrCancel = nil
	}
	if a.sessionCancel != nil {
		a.sessionCancel()
		a.sessionCancel = nil
	}
	a.closeQRReadyLocked()
	cli := a.client
	a.mu.Unlock()

	if cli != nil {
		cli.Disconnect()
	}

	// Wait for all tracked goroutines without holding lifecycleMu so any in-flight logout/rollback can exit.
	done := make(chan struct{})
	go func() {
		a.wg.Wait()
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
	}

	a.lifecycleMu.Lock()
	a.mu.Lock()
	remCli, container, sqlDB, _ := a.resetSessionFieldsLocked()
	a.mu.Unlock()
	if remCli != nil && remCli != cli {
		remCli.Disconnect()
	}
	closeStore(container, sqlDB)
	a.lifecycleMu.Unlock()
}

func tightenSQLitePermissions(dbPath string, log waLog.Logger) {
	for _, p := range []string{dbPath, dbPath + "-wal", dbPath + "-shm"} {
		if err := os.Chmod(p, 0o600); err != nil && !os.IsNotExist(err) && log != nil {
			log.Warnf("chmod 0600 %s failed: %v", p, err)
		}
	}
}

func removeDirContents(dir string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, entry := range entries {
		_ = os.RemoveAll(filepath.Join(dir, entry.Name()))
	}
}

func purgeSessionDiskData(dataDir string) {
	if strings.TrimSpace(dataDir) == "" {
		return
	}
	dbPath := filepath.Join(dataDir, "wa-device.sqlite")
	for _, p := range []string{dbPath, dbPath + "-wal", dbPath + "-shm"} {
		_ = os.Remove(p)
	}
	removeDirContents(filepath.Join(dataDir, "media", "files"))
	removeDirContents(filepath.Join(dataDir, "media", "avatars"))
}

func buildSQLiteDSN(dbPath string) string {
	// Escape URI-significant characters while keeping standard filesystem path semantics.
	escaped := strings.NewReplacer("%", "%25", "?", "%3F", "#", "%23").Replace(dbPath)
	return fmt.Sprintf("file:%s?_foreign_keys=on&_journal_mode=WAL&_busy_timeout=5000&_synchronous=NORMAL&_cache_size=-512&_mmap_size=0", escaped)
}

// openSQLiteStore opens a single-connection SQLite database with tight memory bounds,
// wraps it in sqlstore.NewWithDB, and explicitly runs schema upgrades.
func openSQLiteStore(ctx context.Context, dbPath string, log waLog.Logger) (*sql.DB, *sqlstore.Container, error) {
	db, err := sql.Open("sqlite3", buildSQLiteDSN(dbPath))
	if err != nil {
		return nil, nil, fmt.Errorf("open device store: %w", err)
	}
	// Pin to a single persistent connection to avoid per-conn page caches and WAL contention.
	db.SetMaxOpenConns(1)
	db.SetMaxIdleConns(1)
	db.SetConnMaxLifetime(0)

	// go-sqlite3 ignores _mmap_size in the URI, so enforce PRAGMA mmap_size=0 on the connection directly.
	if _, err := db.ExecContext(ctx, "PRAGMA mmap_size = 0"); err != nil {
		_ = db.Close()
		return nil, nil, fmt.Errorf("configure sqlite mmap_size: %w", err)
	}

	container := sqlstore.NewWithDB(db, "sqlite3", log)
	if err := container.Upgrade(ctx); err != nil {
		closeStore(container, db)
		return nil, nil, fmt.Errorf("upgrade device store: %w", err)
	}
	return db, container, nil
}

func (a *App) handleStart(cmd *Command) {
	dataDir := strings.TrimSpace(cmd.DataDir)
	if dataDir == "" {
		a.emitter.EmitState("error", "", "", "start requires data_dir")
		return
	}

	a.lifecycleMu.Lock()
	defer a.lifecycleMu.Unlock()

	a.mu.RLock()
	if a.shuttingDown {
		a.mu.RUnlock()
		return
	}
	if a.started {
		a.mu.RUnlock()
		a.log.Warnf("ignoring duplicate start command")
		return
	}
	a.mu.RUnlock()

	absDataDir, err := filepath.Abs(filepath.Clean(dataDir))
	if err != nil {
		a.emitter.EmitState("error", "", "", fmt.Sprintf("invalid data_dir: %v", err))
		return
	}
	if err := os.MkdirAll(absDataDir, 0o700); err != nil {
		a.emitter.EmitState("error", "", "", fmt.Sprintf("create data_dir: %v", err))
		return
	}
	// Always tighten data_dir permissions even when the directory already existed.
	if err := os.Chmod(absDataDir, 0o700); err != nil {
		a.emitter.EmitState("error", "", "", fmt.Sprintf("chmod data_dir: %v", err))
		return
	}

	mediaMgr, err := NewMediaManager(absDataDir)
	if err != nil {
		a.emitter.EmitState("error", "", "", err.Error())
		return
	}

	dbPath := filepath.Join(absDataDir, "wa-device.sqlite")
	sqlDB, container, err := openSQLiteStore(a.ctx, dbPath, a.log.Sub("Database"))
	if err != nil {
		a.emitter.EmitState("error", "", "", err.Error())
		return
	}
	tightenSQLitePermissions(dbPath, a.log)

	deviceStore, err := container.GetFirstDevice(a.ctx)
	if err != nil {
		closeStore(container, sqlDB)
		a.emitter.EmitState("error", "", "", fmt.Sprintf("load device store: %v", err))
		return
	}
	tightenSQLitePermissions(dbPath, a.log)

	cli := whatsmeow.NewClient(deviceStore, a.log.Sub("Client"))
	cli.AddEventHandler(a.handleEvent)

	sessionCtx, sessionCancel := context.WithCancel(a.ctx)
	qrReadyCh := make(chan struct{})
	isPaired := cli.Store.ID != nil

	var qrCancel context.CancelFunc
	var qrChan <-chan whatsmeow.QRChannelItem
	if !isPaired {
		var qrCtx context.Context
		qrCtx, qrCancel = context.WithCancel(sessionCtx)
		qrChan, err = cli.GetQRChannel(qrCtx)
		if err != nil {
			qrCancel()
			sessionCancel()
			closeStore(container, sqlDB)
			a.emitter.EmitState("error", "", "", fmt.Sprintf("init qr channel: %v", err))
			return
		}
	}

	a.mu.Lock()
	if a.shuttingDown {
		a.mu.Unlock()
		if qrCancel != nil {
			qrCancel()
		}
		sessionCancel()
		closeStore(container, sqlDB)
		return
	}
	a.dataDir = absDataDir
	a.sqlDB = sqlDB
	a.container = container
	a.client = cli
	a.media = mediaMgr
	a.sessionCtx = sessionCtx
	a.sessionCancel = sessionCancel
	a.qrCancel = qrCancel
	a.qrReadyCh = qrReadyCh
	a.qrReadyClosed = false
	a.started = true
	// Register connect goroutine atomically while holding a.mu so Shutdown cannot race wg.Add.
	a.wg.Add(1)
	a.sessionWG.Add(1)
	a.mu.Unlock()

	// Run network Connect + QR loop asynchronously so the stdin command loop never blocks.
	go func() {
		defer a.wg.Done()
		defer a.sessionWG.Done()
		a.runConnectAndQR(cli, isPaired, qrChan, qrReadyCh)
	}()
}

func (a *App) runConnectAndQR(
	cli *whatsmeow.Client,
	isPaired bool,
	qrChan <-chan whatsmeow.QRChannelItem,
	qrReadyCh chan struct{},
) {
	if isPaired {
		a.emitter.EmitState("connecting", "", "", "")
		if err := cli.Connect(); err != nil {
			a.rollbackSession(cli, "disconnected", fmt.Sprintf("connect: %v", err))
			return
		}
		a.markQRReady(qrReadyCh)
		return
	}

	a.emitter.EmitState("qr", "", "", "")
	if err := cli.Connect(); err != nil {
		a.rollbackSession(cli, "disconnected", fmt.Sprintf("connect for qr: %v", err))
		return
	}

	for item := range qrChan {
		switch item.Event {
		case whatsmeow.QRChannelEventCode:
			a.markQRReady(qrReadyCh)
			_ = a.emitter.WriteEvent(QREvent{
				Evt:        "qr",
				Code:       item.Code,
				TimeoutSec: int(item.Timeout.Seconds()),
			})
		case whatsmeow.QRChannelSuccess.Event:
			a.markQRReady(qrReadyCh)
			// events.Connected will emit the connected state with self_jid & push_name.
		case whatsmeow.QRChannelTimeout.Event:
			a.rollbackSession(cli, "disconnected", "qr_timeout")
			return
		case whatsmeow.QRChannelClientOutdated.Event:
			a.rollbackSession(cli, "error", "qr_client_outdated")
			return
		case whatsmeow.QRChannelErrUnexpectedEvent.Event:
			a.rollbackSession(cli, "error", "qr_unexpected_state")
			return
		case whatsmeow.QRChannelScannedWithoutMultidevice.Event:
			a.rollbackSession(cli, "error", "qr_scanned_without_multidevice")
			return
		case whatsmeow.QRChannelEventError:
			reason := "qr_error"
			if item.Error != nil {
				reason = item.Error.Error()
			}
			a.rollbackSession(cli, "error", reason)
			return
		default:
			reason := "qr_" + item.Event
			if item.Error != nil {
				reason = fmt.Sprintf("%s: %v", item.Event, item.Error)
			}
			a.rollbackSession(cli, "error", reason)
			return
		}
	}
}

// rollbackSession cleanly resets session state if cli is still the active client, allowing a subsequent start.
func (a *App) rollbackSession(cli *whatsmeow.Client, state, reason string) {
	a.lifecycleMu.Lock()
	a.mu.Lock()
	if a.client != cli {
		a.mu.Unlock()
		a.lifecycleMu.Unlock()
		return
	}
	_, container, sqlDB, _ := a.resetSessionFieldsLocked()
	a.mu.Unlock()

	if cli != nil {
		cli.Disconnect()
	}
	closeStore(container, sqlDB)
	a.lifecycleMu.Unlock()

	a.emitter.EmitStateRolledBack(state, reason)
}

func (a *App) teardownAndLogout(sendRemoteLogout bool, reason string) {
	a.lifecycleMu.Lock()
	a.mu.Lock()
	cli, container, sqlDB, dataDir := a.resetSessionFieldsLocked()
	a.mu.Unlock()

	if !sendRemoteLogout && cli != nil {
		cli.Disconnect()
	}

	// Wait for active session workers to observe session cancellation before closing store/files.
	a.waitSessionWorkers(3 * time.Second)

	if cli != nil {
		timeout := 5 * time.Second
		if sendRemoteLogout {
			timeout = 10 * time.Second
		}
		logoutCtx, cancel := context.WithTimeout(a.ctx, timeout)
		if sendRemoteLogout {
			if err := cli.Logout(logoutCtx); err != nil {
				a.log.Warnf("Logout request failed (%v); forcing disconnect and local store cleanup", err)
				cli.Disconnect()
			}
		}
		if cli.Store != nil {
			_ = cli.Store.Delete(logoutCtx)
		}
		cancel()
		cli.Disconnect()
	}

	closeStore(container, sqlDB)
	purgeSessionDiskData(dataDir)
	a.lifecycleMu.Unlock()

	a.emitter.EmitState("logged_out", "", "", reason)
}

func (a *App) handleExternalLoggedOut(reason string) {
	a.teardownAndLogout(false, reason)
}
