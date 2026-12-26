// Package store implements SQLite WAL persistence and EP-SYNC-001 transactional conflict resolution.
package store

import (
	"context"
	"database/sql"
	_ "embed"
	"errors"
	"fmt"
	"net/url"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	_ "modernc.org/sqlite"

	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/auth"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/lessons"
)

//go:embed schema.sql
var schemaSQL string

const (
	pastClockWindowMs   int64 = 365 * 24 * 60 * 60 * 1000
	futureClockWindowMs int64 = 30 * 1000
	ticketRetentionMs   int64 = 24 * 60 * 60 * 1000
	orphanRetentionMs   int64 = 7 * 24 * 60 * 60 * 1000
	staleGroupAgeMs     int64 = 180 * 24 * 60 * 60 * 1000
	authCacheTTLMs                int64 = 5 * 60 * 1000
	defaultMaxAuthCacheEntries          = 10000
	defaultMaxGroupMetaCacheEntries     = 10000
	defaultPullLimit                    = 335
	maxPullLimit                        = 500
)

type cachedAuthEntry struct {
	dev       AuthenticatedDevice
	expiresAt int64
}

type cachedGroupMeta struct {
	serverSeq    int64
	devicesRev   int64
	lastOpened   *LastOpenedOutput
	lastAccessMs int64
}

// Store wraps SQLite WAL access with read/write pool separation, in-memory caches,
// batched last_seen flushing, and serialized IMMEDIATE write transactions.
type Store struct {
	db      *sql.DB // write connection pool (MaxOpenConns=1)
	readDB  *sql.DB // read-only WAL connection pool (or same as db for :memory:)
	writeMu sync.Mutex
	now     func() time.Time

	authCacheMax      int
	groupMetaCacheMax int

	authMu    sync.RWMutex
	authCache map[string]cachedAuthEntry // tokenHash -> cached device

	lastSeenMu      sync.Mutex
	lastSeenPending map[string]int64 // deviceID -> latest last_seen_at_ms

	groupMu        sync.RWMutex
	groupMetaCache map[string]cachedGroupMeta // groupID -> latest seq/devicesRev/lastOpened

	authCacheHits      atomic.Int64
	authCacheMisses    atomic.Int64
	pullCacheShortHits atomic.Int64
	lastSeenFlushes    atomic.Int64
}

func buildSQLiteDSN(dbPath string, readOnly bool) string {
	if dbPath == ":memory:" {
		return dbPath
	}
	u := url.URL{Scheme: "file", Path: dbPath}
	q := u.Query()
	q.Add("_pragma", "foreign_keys(ON)")
	q.Add("_pragma", "busy_timeout(5000)")
	q.Add("_pragma", "cache_size(-16000)")
	q.Add("_pragma", "temp_store(MEMORY)")
	q.Add("_pragma", "mmap_size(67108864)")
	if readOnly {
		q.Set("mode", "ro")
		q.Add("_pragma", "query_only(ON)")
	} else {
		q.Add("_pragma", "journal_mode(WAL)")
		q.Add("_pragma", "synchronous(NORMAL)")
		q.Set("_txlock", "immediate")
	}
	u.RawQuery = q.Encode()
	return u.String()
}

// Open opens (or initializes) a SQLite database at dbPath and applies EP-SYNC-001 pragmas and schema.
func Open(dbPath string, now func() time.Time) (*Store, error) {
	if now == nil {
		now = time.Now
	}
	writeDSN := buildSQLiteDSN(dbPath, false)
	db, err := sql.Open("sqlite", writeDSN)
	if err != nil {
		return nil, fmt.Errorf("open sqlite %q: %w", dbPath, err)
	}
	// Single write connection eliminates SQLITE_BUSY write contention in WAL mode.
	db.SetMaxOpenConns(1)
	db.SetMaxIdleConns(1)

	pragmas := []string{
		"PRAGMA foreign_keys = ON;",
		"PRAGMA busy_timeout = 5000;",
		"PRAGMA synchronous = NORMAL;",
		"PRAGMA temp_store = MEMORY;",
		"PRAGMA cache_size = -16000;",
	}
	if dbPath != ":memory:" {
		pragmas = append([]string{
			"PRAGMA journal_mode = WAL;",
			"PRAGMA mmap_size = 67108864;",
		}, pragmas...)
	}
	for _, stmt := range pragmas {
		if _, err := db.Exec(stmt); err != nil {
			_ = db.Close()
			return nil, fmt.Errorf("exec %q: %w", stmt, err)
		}
	}
	if _, err := db.Exec(schemaSQL); err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("apply schema: %w", err)
	}
	if err := ensureDevicesRevColumn(db); err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("migrate devices_rev column: %w", err)
	}

	readDB := db
	if dbPath != ":memory:" {
		readDSN := buildSQLiteDSN(dbPath, true)
		rdb, err := sql.Open("sqlite", readDSN)
		if err != nil {
			_ = db.Close()
			return nil, fmt.Errorf("open sqlite read pool %q: %w", dbPath, err)
		}
		readConns := runtime.NumCPU() * 2
		if readConns < 4 {
			readConns = 4
		}
		if readConns > 32 {
			readConns = 32
		}
		rdb.SetMaxOpenConns(readConns)
		rdb.SetMaxIdleConns(readConns)
		if err := rdb.Ping(); err != nil {
			_ = rdb.Close()
			_ = db.Close()
			return nil, fmt.Errorf("ping sqlite read pool %q: %w", dbPath, err)
		}
		readDB = rdb
	}

	return &Store{
		db:                db,
		readDB:            readDB,
		now:               now,
		authCacheMax:      defaultMaxAuthCacheEntries,
		groupMetaCacheMax: defaultMaxGroupMetaCacheEntries,
		authCache:         make(map[string]cachedAuthEntry),
		lastSeenPending:   make(map[string]int64),
		groupMetaCache:    make(map[string]cachedGroupMeta),
	}, nil
}

func ensureDevicesRevColumn(db *sql.DB) error {
	rows, err := db.Query(`PRAGMA table_info(sync_groups)`)
	if err != nil {
		return err
	}
	defer func() { _ = rows.Close() }()

	hasCol := false
	for rows.Next() {
		var (
			cid       int
			name      string
			colType   string
			notNull   int
			dfltValue sql.NullString
			pk        int
		)
		if err := rows.Scan(&cid, &name, &colType, &notNull, &dfltValue, &pk); err != nil {
			return err
		}
		if name == "devices_rev" {
			hasCol = true
			break
		}
	}
	if err := rows.Err(); err != nil {
		return err
	}
	if hasCol {
		return nil
	}
	_, err = db.Exec(`ALTER TABLE sync_groups ADD COLUMN devices_rev INTEGER NOT NULL DEFAULT 1`)
	return err
}

// Close flushes pending last_seen updates and closes the underlying SQLite pools.
func (s *Store) Close() error {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	_ = s.FlushLastSeen(ctx)

	var readErr error
	if s.readDB != nil && s.readDB != s.db {
		readErr = s.readDB.Close()
	}
	writeErr := s.db.Close()
	if writeErr != nil {
		return writeErr
	}
	return readErr
}

// Ping verifies database responsiveness for health checks.
func (s *Store) Ping(ctx context.Context) error {
	return s.readDB.PingContext(ctx)
}

// Stats returns a snapshot of in-memory cache and batch flush counters.
func (s *Store) Stats() StoreStats {
	s.authMu.RLock()
	authEntries := len(s.authCache)
	s.authMu.RUnlock()

	s.lastSeenMu.Lock()
	pendingLS := len(s.lastSeenPending)
	s.lastSeenMu.Unlock()

	return StoreStats{
		AuthCacheHits:      s.authCacheHits.Load(),
		AuthCacheMisses:    s.authCacheMisses.Load(),
		AuthCacheEntries:   authEntries,
		PullCacheShortHits: s.pullCacheShortHits.Load(),
		PendingLastSeen:    pendingLS,
		LastSeenFlushes:    s.lastSeenFlushes.Load(),
	}
}

// FlushLastSeen persists buffered device last_seen_at_ms timestamps in one batched transaction.
func (s *Store) FlushLastSeen(ctx context.Context) error {
	s.lastSeenMu.Lock()
	if len(s.lastSeenPending) == 0 {
		s.lastSeenMu.Unlock()
		return nil
	}
	batch := s.lastSeenPending
	s.lastSeenPending = make(map[string]int64)
	s.lastSeenMu.Unlock()

	s.writeMu.Lock()
	defer s.writeMu.Unlock()

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		s.requeueLastSeen(batch)
		return err
	}
	defer func() { _ = tx.Rollback() }()

	stmt, err := tx.PrepareContext(ctx, `UPDATE sync_devices SET last_seen_at_ms = MAX(last_seen_at_ms, ?) WHERE device_id = ?`)
	if err != nil {
		s.requeueLastSeen(batch)
		return err
	}
	defer func() { _ = stmt.Close() }()

	for devID, ts := range batch {
		if _, err := stmt.ExecContext(ctx, ts, devID); err != nil {
			s.requeueLastSeen(batch)
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		s.requeueLastSeen(batch)
		return err
	}
	s.lastSeenFlushes.Add(1)
	return nil
}

func (s *Store) requeueLastSeen(batch map[string]int64) {
	s.lastSeenMu.Lock()
	defer s.lastSeenMu.Unlock()
	for devID, ts := range batch {
		if cur, ok := s.lastSeenPending[devID]; !ok || ts > cur {
			s.lastSeenPending[devID] = ts
		}
	}
}

func (s *Store) recordLastSeen(deviceID string, nowMs int64) {
	s.lastSeenMu.Lock()
	if cur, ok := s.lastSeenPending[deviceID]; !ok || nowMs > cur {
		s.lastSeenPending[deviceID] = nowMs
	}
	s.lastSeenMu.Unlock()
}

func (s *Store) invalidateAuthByDevice(deviceID string) {
	s.authMu.Lock()
	for k, v := range s.authCache {
		if v.dev.DeviceID == deviceID {
			delete(s.authCache, k)
		}
	}
	s.authMu.Unlock()
}

func (s *Store) invalidateAuthByGroup(groupID string) {
	s.authMu.Lock()
	for k, v := range s.authCache {
		if v.dev.GroupID == groupID {
			delete(s.authCache, k)
		}
	}
	s.authMu.Unlock()
}

func (s *Store) clearCaches() {
	s.authMu.Lock()
	s.authCache = make(map[string]cachedAuthEntry)
	s.authMu.Unlock()

	s.groupMu.Lock()
	s.groupMetaCache = make(map[string]cachedGroupMeta)
	s.groupMu.Unlock()
}

func (s *Store) evictExpiredAuthCacheLocked(nowMs int64) {
	for k, entry := range s.authCache {
		if nowMs >= entry.expiresAt {
			delete(s.authCache, k)
		}
	}
}

func (s *Store) putAuthCache(tokenHash string, dev AuthenticatedDevice, nowMs int64) {
	s.authMu.Lock()
	defer s.authMu.Unlock()
	if _, exists := s.authCache[tokenHash]; !exists && s.authCacheMax > 0 && len(s.authCache) >= s.authCacheMax {
		s.evictExpiredAuthCacheLocked(nowMs)
		if len(s.authCache) >= s.authCacheMax {
			target := s.authCacheMax - s.authCacheMax/10 - 1
			if target < 0 {
				target = 0
			}
			for k := range s.authCache {
				if len(s.authCache) <= target {
					break
				}
				delete(s.authCache, k)
			}
		}
	}
	s.authCache[tokenHash] = cachedAuthEntry{
		dev:       dev,
		expiresAt: nowMs + authCacheTTLMs,
	}
}

func (s *Store) getGroupMeta(groupID string) (cachedGroupMeta, bool) {
	nowMs := s.now().UnixMilli()
	s.groupMu.RLock()
	meta, ok := s.groupMetaCache[groupID]
	s.groupMu.RUnlock()
	if !ok {
		return meta, false
	}
	if meta.lastAccessMs < nowMs {
		s.groupMu.Lock()
		if cur, exists := s.groupMetaCache[groupID]; exists {
			cur.lastAccessMs = nowMs
			s.groupMetaCache[groupID] = cur
		}
		s.groupMu.Unlock()
	}
	if meta.lastOpened != nil {
		cp := *meta.lastOpened
		meta.lastOpened = &cp
	}
	return meta, true
}

func (s *Store) setGroupMeta(groupID string, serverSeq, devicesRev int64, lo *LastOpenedOutput) {
	if devicesRev <= 0 {
		devicesRev = 1
	}
	nowMs := s.now().UnixMilli()
	s.groupMu.Lock()
	defer s.groupMu.Unlock()
	if _, exists := s.groupMetaCache[groupID]; !exists && s.groupMetaCacheMax > 0 && len(s.groupMetaCache) >= s.groupMetaCacheMax {
		// Evict oldest ~10% of cached groups to bound memory with amortized O(1) cost.
		evictCount := s.groupMetaCacheMax/10 + 1
		if evictCount > len(s.groupMetaCache) {
			evictCount = len(s.groupMetaCache)
		}
		for i := 0; i < evictCount; i++ {
			var oldestKey string
			var oldestTS int64
			first := true
			for k, v := range s.groupMetaCache {
				if first || v.lastAccessMs < oldestTS {
					oldestKey = k
					oldestTS = v.lastAccessMs
					first = false
				}
			}
			if first {
				break
			}
			delete(s.groupMetaCache, oldestKey)
		}
	}
	cur := cachedGroupMeta{
		serverSeq:    serverSeq,
		devicesRev:   devicesRev,
		lastAccessMs: nowMs,
	}
	if lo != nil {
		cp := *lo
		cur.lastOpened = &cp
	}
	s.groupMetaCache[groupID] = cur
}

func (s *Store) updateCachedDevicesRev(groupID string, devicesRev int64) {
	s.groupMu.Lock()
	if cur, ok := s.groupMetaCache[groupID]; ok {
		cur.devicesRev = devicesRev
		cur.lastAccessMs = s.now().UnixMilli()
		s.groupMetaCache[groupID] = cur
	}
	s.groupMu.Unlock()
}

func (s *Store) deleteGroupMeta(groupID string) {
	s.groupMu.Lock()
	delete(s.groupMetaCache, groupID)
	s.groupMu.Unlock()
}

// CreatePairingTicket issues a 5-minute single-use ticket, creating a new group and device if unauthenticated.
func (s *Store) CreatePairingTicket(
	ctx context.Context,
	existing *AuthenticatedDevice,
	deviceName string,
	platform string,
	ttl time.Duration,
	attemptProof ...string,
) (*CreatePairResult, error) {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()

	nowMs := s.now().UnixMilli()
	expiresAtMs := nowMs + ttl.Milliseconds()

	code, err := auth.GeneratePairingCode()
	if err != nil {
		return nil, err
	}
	codeHash := auth.HashSecret(code)

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer func() { _ = tx.Rollback() }()
	proof := ""
	if len(attemptProof)>0 { proof = attemptProof[0] }
	attempt,err := newPairAttempt(proof,"create",existing,deviceName,platform)
	if err != nil { return nil,err }
	if replay,err := replayPairAttempt[CreatePairResult](ctx,tx,attempt,nowMs); err != nil || replay != nil { return replay,err }

	var (
		groupID     string
		deviceID    string
		deviceToken string
	)

	if existing == nil {
		groupID, err = auth.GenerateUUIDv4()
		if err != nil {
			return nil, err
		}
		deviceID, err = auth.GenerateUUIDv4()
		if err != nil {
			return nil, err
		}
		deviceToken, err = auth.GenerateDeviceToken()
		if err != nil {
			return nil, err
		}
		cleanName := auth.SanitizeDeviceName(deviceName, platform)

		if _, err := tx.ExecContext(ctx, `
			INSERT INTO sync_groups (group_id, server_seq, created_at_ms, updated_at_ms)
			VALUES (?, 0, ?, ?)`,
			groupID, nowMs, nowMs,
		); err != nil {
			return nil, fmt.Errorf("insert sync_group: %w", err)
		}
		if _, err := tx.ExecContext(ctx, `
			INSERT INTO sync_devices (device_id, group_id, token_hash, device_name, platform, created_at_ms, last_seen_at_ms)
			VALUES (?, ?, ?, ?, ?, ?, ?)`,
			deviceID, groupID, auth.HashSecret(deviceToken), cleanName, platform, nowMs, nowMs,
		); err != nil {
			return nil, fmt.Errorf("insert initial device: %w", err)
		}
	} else {
		var revoked sql.NullInt64
		err := tx.QueryRowContext(ctx, `
			SELECT revoked_at_ms FROM sync_devices WHERE device_id = ? AND group_id = ?`,
			existing.DeviceID, existing.GroupID,
		).Scan(&revoked)
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrUnauthorized
		}
		if err != nil {
			return nil, err
		}
		if revoked.Valid {
			return nil, ErrDeviceRevoked
		}
		groupID = existing.GroupID
		deviceID = existing.DeviceID
	}

	// Replace only this issuer's outstanding tickets in the same transaction.
	// Keep consumed tickets intact so existing status/replay semantics are preserved.
	if _, err := tx.ExecContext(ctx, `
		UPDATE pairing_tickets SET expires_at_ms = ?
		WHERE created_by = ? AND consumed_at_ms IS NULL AND expires_at_ms > ?`,
		nowMs, deviceID, nowMs); err != nil {
		return nil, fmt.Errorf("expire previous pairing tickets: %w", err)
	}

	if _, err := tx.ExecContext(ctx, `
		INSERT INTO pairing_tickets (code_hash, group_id, created_by, created_at_ms, expires_at_ms)
		VALUES (?, ?, ?, ?, ?)`,
		codeHash, groupID, deviceID, nowMs, expiresAtMs,
	); err != nil {
		return nil, fmt.Errorf("insert pairing_ticket: %w", err)
	}

	result := &CreatePairResult{
		GroupID:     groupID,
		DeviceID:    deviceID,
		DeviceToken: deviceToken,
		Code:        code,
		DisplayCode: auth.FormatDisplayCode(code),
		QRPayload:   auth.BuildQRPayload(code),
		ExpiresAtMs: expiresAtMs,
	}
	if err := savePairAttempt(ctx,tx,attempt,nowMs,deviceID,groupID,result); err != nil { return nil,err }
	if err := tx.Commit(); err != nil { return nil,err }
	return result,nil
}

// GetPairingStatus checks whether a group's pairing ticket is pending, consumed, or expired.
func (s *Store) GetPairingStatus(ctx context.Context, requester *AuthenticatedDevice, normalizedCode string) (*PairingStatusResult, error) {
	codeHash := auth.HashSecret(normalizedCode)
	nowMs := s.now().UnixMilli()

	var (
		groupID      string
		expiresAtMs  int64
		consumedAtMs sql.NullInt64
		consumedBy   sql.NullString
	)
	err := s.readDB.QueryRowContext(ctx, `
		SELECT group_id, expires_at_ms, consumed_at_ms, consumed_by
		FROM pairing_tickets
		WHERE code_hash = ?`,
		codeHash,
	).Scan(&groupID, &expiresAtMs, &consumedAtMs, &consumedBy)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && groupID != requester.GroupID) {
		return nil, ErrCodeNotFound
	}
	if err != nil {
		return nil, err
	}

	res := &PairingStatusResult{
		Code:        normalizedCode,
		DisplayCode: auth.FormatDisplayCode(normalizedCode),
		ExpiresAtMs: expiresAtMs,
	}

	if consumedAtMs.Valid {
		res.Status = "consumed"
		if consumedBy.Valid {
			var info ClaimedDeviceInfo
			info.ConsumedAtMs = consumedAtMs.Int64
			err := s.readDB.QueryRowContext(ctx, `
				SELECT device_id, device_name, platform
				FROM sync_devices
				WHERE device_id = ? AND group_id = ?`,
				consumedBy.String, groupID,
			).Scan(&info.DeviceID, &info.DeviceName, &info.Platform)
			if err == nil {
				res.ClaimedDevice = &info
			}
		}
		return res, nil
	}
	if nowMs >= expiresAtMs {
		res.Status = "expired"
		return res, nil
	}
	res.Status = "pending"
	return res, nil
}

// ClaimPairingTicket atomically validates and consumes a ticket.
// When existingCaller is nil, creates a new device credential in the ticket's group.
// When existingCaller is non-nil (Plan A smart group merge):
//   - If already in the ticket's group, consumes the ticket idempotently and returns current group state.
//   - If in a different group, atomically merges all active devices and lesson progress from the caller's
//     group into the ticket's group (preserving every existing device token and bumping server_seq so all
//     peers converge on their next pull), provided combined active devices <= maxDevices.
func (s *Store) ClaimPairingTicket(
	ctx context.Context,
	existingCaller *AuthenticatedDevice,
	normalizedCode string,
	deviceName string,
	platform string,
	maxDevices int,
	confirmation ...string,
) (*ClaimPairResult, error) {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()

	nowMs := s.now().UnixMilli()
	codeHash := auth.HashSecret(normalizedCode)

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer func() { _ = tx.Rollback() }()
	consent,proof := "",""
	if len(confirmation)>0 { consent=confirmation[0] }
	if len(confirmation)>1 { proof=confirmation[1] }
	attempt,err := newPairAttempt(proof,"claim",existingCaller,normalizedCode,deviceName,platform,consent)
	if err != nil { return nil,err }
	if replay,err := replayPairAttempt[ClaimPairResult](ctx,tx,attempt,nowMs); err != nil || replay != nil {
		if replay != nil { replay.Replayed = true }
		return replay,err
	}

	var (
		ticketGroupID string
		expiresAtMs   int64
		consumedAtMs  sql.NullInt64
		issuerID string
	)
	err = tx.QueryRowContext(ctx, `
		SELECT group_id, expires_at_ms, consumed_at_ms, created_by
		FROM pairing_tickets
		WHERE code_hash = ?`,
		codeHash,
	).Scan(&ticketGroupID, &expiresAtMs, &consumedAtMs, &issuerID)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrCodeNotFound
	}
	if err != nil {
		return nil, err
	}
	if consumedAtMs.Valid {
		return nil, ErrCodeUsed
	}
	if nowMs >= expiresAtMs {
		return nil, ErrCodeExpired
	}

	if err := validatePairIssuer(ctx, tx, ticketGroupID, issuerID); err != nil { return nil, err }

	// Re-verify caller inside the transaction; never silently replace a revoked credential.
	var caller *AuthenticatedDevice
	if existingCaller != nil {
		var (
			curGroupID string
			revoked    sql.NullInt64
		)
		err := tx.QueryRowContext(ctx, `
			SELECT group_id, revoked_at_ms FROM sync_devices WHERE device_id = ?`,
			existingCaller.DeviceID,
		).Scan(&curGroupID, &revoked)
		if errors.Is(err, sql.ErrNoRows) || revoked.Valid { return nil, ErrDeviceRevoked }
		if err != nil { return nil, err }
		copied := *existingCaller
		copied.GroupID = curGroupID
		caller = &copied
	}

	// Case 1: Caller already belongs to the ticket's group -> idempotent no-op merge.
	if caller != nil && caller.GroupID == ticketGroupID {
		if _, err := tx.ExecContext(ctx, `
			UPDATE pairing_tickets
			SET consumed_at_ms = ?, consumed_by = ?
			WHERE code_hash = ? AND consumed_at_ms IS NULL`,
			nowMs, caller.DeviceID, codeHash,
		); err != nil {
			return nil, err
		}
		var serverSeq, devicesRev int64
		if err := tx.QueryRowContext(ctx, `
			SELECT server_seq, devices_rev FROM sync_groups WHERE group_id = ?`,
			ticketGroupID,
		).Scan(&serverSeq, &devicesRev); err != nil {
			return nil, err
		}
		devices, err := queryActiveDevicesTx(ctx, tx, ticketGroupID, caller.DeviceID)
		if err != nil {
			return nil, err
		}
		result := &ClaimPairResult{
			GroupID: ticketGroupID, DeviceID: caller.DeviceID, ServerSeq: serverSeq,
			DevicesRev: devicesRev, Devices: devices, AlreadyInGroup: true,
		}
		if err := savePairAttempt(ctx,tx,attempt,nowMs,caller.DeviceID,ticketGroupID,result); err != nil { return nil,err }
		if err := tx.Commit(); err != nil { return nil,err }
		return result,nil
	}

	// Case 2: Plan A Smart Group Merge — caller belongs to another active group.
	if caller != nil && caller.GroupID != ticketGroupID {
		callerGroupID := caller.GroupID

		var ticketActiveCount, callerActiveCount int
		if err := tx.QueryRowContext(ctx, `
			SELECT COUNT(*) FROM sync_devices WHERE group_id = ? AND revoked_at_ms IS NULL`,
			ticketGroupID,
		).Scan(&ticketActiveCount); err != nil {
			return nil, err
		}
		if err := tx.QueryRowContext(ctx, `
			SELECT COUNT(*) FROM sync_devices WHERE group_id = ? AND revoked_at_ms IS NULL`,
			callerGroupID,
		).Scan(&callerActiveCount); err != nil {
			return nil, err
		}
		if ticketActiveCount+callerActiveCount > maxDevices {
			return nil, ErrGroupFull
		}

		if callerActiveCount > 1 {
			want, err := pairConfirmation(ctx, tx, codeHash, caller.DeviceID, callerGroupID, ticketGroupID)
			if err != nil { return nil, err }
			if consent != want { return nil, ErrMergeConfirmationRequired }
		}

		// Load both group headers so merged server_seq strictly advances past both groups.
		var (
			ticketSeq, callerSeq             int64
			ticketLO, callerLO               sql.NullString
			ticketLOAt, callerLOAt           int64
			ticketLOBy, callerLOBy           sql.NullString
		)
		if err := tx.QueryRowContext(ctx, `
			SELECT server_seq, last_opened_lesson_id, last_opened_at_ms, last_opened_by
			FROM sync_groups WHERE group_id = ?`,
			ticketGroupID,
		).Scan(&ticketSeq, &ticketLO, &ticketLOAt, &ticketLOBy); err != nil {
			return nil, err
		}
		if err := tx.QueryRowContext(ctx, `
			SELECT server_seq, last_opened_lesson_id, last_opened_at_ms, last_opened_by
			FROM sync_groups WHERE group_id = ?`,
			callerGroupID,
		).Scan(&callerSeq, &callerLO, &callerLOAt, &callerLOBy); err != nil {
			return nil, err
		}

		newSeq := ticketSeq
		if callerSeq > newSeq {
			newSeq = callerSeq
		}
		newSeq++

		// Merge all lesson_progress rows from callerGroupID and ticketGroupID losslessly into ticketGroupID.
		ticketRows, err := loadAllLessonRowsTx(ctx, tx, ticketGroupID)
		if err != nil {
			return nil, err
		}
		callerRows, err := loadAllLessonRowsTx(ctx, tx, callerGroupID)
		if err != nil {
			return nil, err
		}

		mergedByLesson := make(map[string]lessonRow, len(ticketRows)+len(callerRows))
		for id, r := range ticketRows {
			r.GroupID = ticketGroupID
			r.Seq = newSeq
			if r.PB != nil {
				r.PB.Seq = newSeq
			}
			if r.DG != nil {
				r.DG.Seq = newSeq
			}
			mergedByLesson[id] = r
		}
		for id, src := range callerRows {
			if dst, exists := mergedByLesson[id]; exists {
				mergedByLesson[id] = mergeLessonRowsForGroupMerge(ticketGroupID, dst, src, newSeq)
			} else {
				src.GroupID = ticketGroupID
				src.Seq = newSeq
				if src.PB != nil {
					src.PB.Seq = newSeq
				}
				if src.DG != nil {
					src.DG.Seq = newSeq
				}
				mergedByLesson[id] = src
			}
		}

		if len(mergedByLesson) > 0 {
			upsertStmt, err := tx.PrepareContext(ctx, upsertLessonSQL)
			if err != nil {
				return nil, err
			}
			defer func() { _ = upsertStmt.Close() }()
			for _, row := range mergedByLesson {
				if err := execUpsertLessonStmt(ctx, upsertStmt, row); err != nil {
					return nil, err
				}
			}
		}

		// Delete migrated progress rows from the source group.
		if _, err := tx.ExecContext(ctx, `DELETE FROM lesson_progress WHERE group_id = ?`, callerGroupID); err != nil {
			return nil, err
		}

		// Move all active devices from callerGroupID into ticketGroupID (their bearer tokens stay valid).
		if _, err := tx.ExecContext(ctx, `
			UPDATE sync_devices
			SET group_id = ?
			WHERE group_id = ? AND revoked_at_ms IS NULL`,
			ticketGroupID, callerGroupID,
		); err != nil {
			return nil, err
		}

		// Expire any pending pairing tickets on the abandoned source group and mark it orphaned.
		if _, err := tx.ExecContext(ctx, `
			UPDATE pairing_tickets
			SET expires_at_ms = ?
			WHERE group_id = ? AND consumed_at_ms IS NULL AND expires_at_ms > ?`,
			nowMs, callerGroupID, nowMs,
		); err != nil {
			return nil, err
		}
		if _, err := tx.ExecContext(ctx, `
			UPDATE sync_groups
			SET orphaned_at_ms = COALESCE(orphaned_at_ms, ?),
			    devices_rev = devices_rev + 1,
			    updated_at_ms = ?
			WHERE group_id = ?`,
			nowMs, nowMs, callerGroupID,
		); err != nil {
			return nil, err
		}

		// Reconcile global last_opened anchor (newest timestamp wins).
		winLO := ticketLO
		winLOAt := ticketLOAt
		winLOBy := ticketLOBy
		if callerLO.Valid && callerLO.String != "" {
			if !winLO.Valid || winLO.String == "" || callerLOAt > winLOAt || (callerLOAt == winLOAt && callerLOBy.String > winLOBy.String) {
				winLO = callerLO
				winLOAt = callerLOAt
				winLOBy = callerLOBy
			}
		}
		var winLOSeq int64
		if winLO.Valid && winLO.String != "" {
			winLOSeq = newSeq
		}

		if _, err := tx.ExecContext(ctx, `
			UPDATE sync_groups
			SET server_seq = ?,
			    devices_rev = devices_rev + 1,
			    last_opened_lesson_id = ?,
			    last_opened_at_ms = ?,
			    last_opened_by = ?,
			    last_opened_seq = ?,
			    orphaned_at_ms = NULL,
			    updated_at_ms = ?
			WHERE group_id = ?`,
			newSeq, winLO, winLOAt, winLOBy, winLOSeq, nowMs, ticketGroupID,
		); err != nil {
			return nil, err
		}

		var mergedDevicesRev int64
		if err := tx.QueryRowContext(ctx, `SELECT devices_rev FROM sync_groups WHERE group_id = ?`, ticketGroupID).Scan(&mergedDevicesRev); err != nil {
			return nil, err
		}

		if _, err := tx.ExecContext(ctx, `
			UPDATE pairing_tickets
			SET consumed_at_ms = ?, consumed_by = ?
			WHERE code_hash = ? AND consumed_at_ms IS NULL`,
			nowMs, caller.DeviceID, codeHash,
		); err != nil {
			return nil, err
		}

		devices, err := queryActiveDevicesTx(ctx, tx, ticketGroupID, caller.DeviceID)
		if err != nil {
			return nil, err
		}

		result := &ClaimPairResult{GroupID: ticketGroupID, DeviceID: caller.DeviceID, ServerSeq: newSeq, DevicesRev: mergedDevicesRev, Devices: devices, Merged: true}
		if err := savePairAttempt(ctx, tx, attempt, nowMs, caller.DeviceID, ticketGroupID, result); err != nil {
			return nil, err
		}
		if err := tx.Commit(); err != nil {
			return nil, err
		}

		// Invalidate stale auth/group cache entries for the merged source group and refresh target.
		s.invalidateAuthByGroup(callerGroupID)
		s.deleteGroupMeta(callerGroupID)
		var winLOOut *LastOpenedOutput
		if winLO.Valid && winLO.String != "" {
			winLOOut = &LastOpenedOutput{
				LessonID:    winLO.String,
				UpdatedAtMs: winLOAt,
				Seq:         winLOSeq,
			}
		}
		s.setGroupMeta(ticketGroupID, newSeq, mergedDevicesRev, winLOOut)

		return result, nil
	}

	// Case 3: Unlinked device joining ticketGroupID.
	var activeCount int
	if err := tx.QueryRowContext(ctx, `
		SELECT COUNT(*) FROM sync_devices WHERE group_id = ? AND revoked_at_ms IS NULL`,
		ticketGroupID,
	).Scan(&activeCount); err != nil {
		return nil, err
	}
	if activeCount >= maxDevices {
		return nil, ErrGroupFull
	}

	newDeviceID, err := auth.GenerateUUIDv4()
	if err != nil {
		return nil, err
	}
	newToken, err := auth.GenerateDeviceToken()
	if err != nil {
		return nil, err
	}
	cleanName := auth.SanitizeDeviceName(deviceName, platform)

	if _, err := tx.ExecContext(ctx, `
		UPDATE pairing_tickets
		SET consumed_at_ms = ?, consumed_by = ?
		WHERE code_hash = ? AND consumed_at_ms IS NULL`,
		nowMs, newDeviceID, codeHash,
	); err != nil {
		return nil, err
	}

	if _, err := tx.ExecContext(ctx, `
		INSERT INTO sync_devices (device_id, group_id, token_hash, device_name, platform, created_at_ms, last_seen_at_ms)
		VALUES (?, ?, ?, ?, ?, ?, ?)`,
		newDeviceID, ticketGroupID, auth.HashSecret(newToken), cleanName, platform, nowMs, nowMs,
	); err != nil {
		return nil, err
	}

	if _, err := tx.ExecContext(ctx, `
		UPDATE sync_groups
		SET orphaned_at_ms = NULL,
		    devices_rev = devices_rev + 1,
		    updated_at_ms = ?
		WHERE group_id = ?`,
		nowMs, ticketGroupID,
	); err != nil {
		return nil, err
	}

	var serverSeq, devicesRev int64
	if err := tx.QueryRowContext(ctx, `
		SELECT server_seq, devices_rev FROM sync_groups WHERE group_id = ?`,
		ticketGroupID,
	).Scan(&serverSeq, &devicesRev); err != nil {
		return nil, err
	}

	devices, err := queryActiveDevicesTx(ctx, tx, ticketGroupID, newDeviceID)
	if err != nil {
		return nil, err
	}

	result := &ClaimPairResult{
		GroupID: ticketGroupID, DeviceID: newDeviceID, DeviceToken: newToken,
		ServerSeq: serverSeq, DevicesRev: devicesRev, Devices: devices,
	}
	if err := savePairAttempt(ctx, tx, attempt, nowMs, newDeviceID, ticketGroupID, result); err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	s.updateCachedDevicesRev(ticketGroupID, devicesRev)
	return result, nil
}

// AuthenticateDevice verifies a bearer token using the in-memory auth cache + read-only pool,
// and buffers last_seen_at_ms updates for asynchronous batched persistence (zero write-lock contention).
func (s *Store) AuthenticateDevice(ctx context.Context, bearerToken string) (*AuthenticatedDevice, error) {
	if bearerToken == "" {
		return nil, ErrUnauthorized
	}
	tokenHash := auth.HashSecret(bearerToken)
	nowMs := s.now().UnixMilli()

	// Fast path: in-memory cache hit (zero SQLite I/O, zero write lock).
	s.authMu.RLock()
	if entry, ok := s.authCache[tokenHash]; ok && nowMs < entry.expiresAt {
		dev := entry.dev
		s.authMu.RUnlock()
		s.authCacheHits.Add(1)
		s.recordLastSeen(dev.DeviceID, nowMs)
		return &dev, nil
	}
	s.authMu.RUnlock()

	s.authCacheMisses.Add(1)

	var (
		dev     AuthenticatedDevice
		revoked sql.NullInt64
	)
	err := s.readDB.QueryRowContext(ctx, `
		SELECT device_id, group_id, device_name, platform, revoked_at_ms
		FROM sync_devices
		WHERE token_hash = ?`,
		tokenHash,
	).Scan(&dev.DeviceID, &dev.GroupID, &dev.DeviceName, &dev.Platform, &revoked)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrUnauthorized
	}
	if err != nil {
		return nil, err
	}
	if revoked.Valid {
		return nil, ErrDeviceRevoked
	}

	s.putAuthCache(tokenHash, dev, nowMs)

	s.recordLastSeen(dev.DeviceID, nowMs)
	return &dev, nil
}

// Push validates and merges incremental lesson/track changes within a single IMMEDIATE transaction.
func (s *Store) Push(ctx context.Context, dev *AuthenticatedDevice, req PushRequest) (*PushResult, error) {
	if err := validatePushRequest(req); err != nil {
		return nil, err
	}

	s.writeMu.Lock()
	defer s.writeMu.Unlock()

	nowMs := s.now().UnixMilli()

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer func() { _ = tx.Rollback() }()

	res, finalLO, devicesRev, lastOpenedChanged, mutated, err := s.applyPushTx(ctx, tx, dev, req, nowMs)
	if err != nil {
		return nil, err
	}

	if err := tx.Commit(); err != nil {
		return nil, err
	}

	s.setGroupMeta(dev.GroupID, res.ServerSeq, devicesRev, finalLO)
	res.GroupID = dev.GroupID
	res.DevicesRev = devicesRev
	res.LastOpenedChanged = lastOpenedChanged
	res.Mutated = mutated
	return res, nil
}

// Sync performs an atomic push+pull in a single round-trip.
// When no local mutations are submitted, it takes the lock-free cached read fast path.
func (s *Store) Sync(ctx context.Context, dev *AuthenticatedDevice, req SyncRequest) (*SyncResult, error) {
	pushReq := PushRequest{
		Lessons:    req.Lessons,
		LastOpened: req.LastOpened,
	}
	if err := validatePushRequest(pushReq); err != nil {
		return nil, err
	}
	sinceSeq := req.SinceSeq
	if sinceSeq < 0 {
		sinceSeq = 0
	}
	limit := normalizePullLimit(req.Limit)

	// Read-only fast path when client has nothing to push.
	if len(req.Lessons) == 0 && (req.LastOpened == nil || req.LastOpened.LessonID == "") {
		pullRes, err := s.PullWithOptions(ctx, dev, sinceSeq, limit)
		if err != nil {
			return nil, err
		}
		return &SyncResult{
			GroupID:           pullRes.GroupID,
			ServerSeq:         pullRes.ServerSeq,
			DevicesRev:        pullRes.DevicesRev,
			HasMore:           pullRes.HasMore,
			AcceptedLessons:   []string{},
			RejectedConflicts: []RejectedConflict{},
			LastOpened:        pullRes.LastOpened,
			Lessons:           pullRes.Lessons,
		}, nil
	}

	s.writeMu.Lock()
	defer s.writeMu.Unlock()

	nowMs := s.now().UnixMilli()

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer func() { _ = tx.Rollback() }()

	pushRes, finalLO, devicesRev, lastOpenedChanged, mutated, err := s.applyPushTx(ctx, tx, dev, pushReq, nowMs)
	if err != nil {
		return nil, err
	}

	var (
		items   []LessonPullOutput
		hasMore bool
	)
	if sinceSeq < pushRes.ServerSeq {
		items, hasMore, err = queryLessonsSinceTx(ctx, tx, dev.GroupID, sinceSeq, limit)
		if err != nil {
			return nil, err
		}
	} else {
		items = make([]LessonPullOutput, 0)
	}

	if err := tx.Commit(); err != nil {
		return nil, err
	}

	s.setGroupMeta(dev.GroupID, pushRes.ServerSeq, devicesRev, finalLO)
	return &SyncResult{
		GroupID:           dev.GroupID,
		ServerSeq:         pushRes.ServerSeq,
		DevicesRev:        devicesRev,
		HasMore:           hasMore,
		AcceptedLessons:   pushRes.AcceptedLessons,
		RejectedConflicts: pushRes.RejectedConflicts,
		LastOpened:        finalLO,
		Lessons:           items,
		LastOpenedChanged: lastOpenedChanged,
		Mutated:           mutated,
	}, nil
}

func (s *Store) applyPushTx(
	ctx context.Context,
	tx *sql.Tx,
	dev *AuthenticatedDevice,
	req PushRequest,
	nowMs int64,
) (*PushResult, *LastOpenedOutput, int64, bool, bool, error) {
	var (
		currentSeq     int64
		devicesRev     int64
		lastOpenedID   sql.NullString
		lastOpenedAtMs int64
		lastOpenedBy   sql.NullString
		lastOpenedSeq  int64
	)
	if err := tx.QueryRowContext(ctx, `
		SELECT server_seq, devices_rev, last_opened_lesson_id, last_opened_at_ms, last_opened_by, last_opened_seq
		FROM sync_groups
		WHERE group_id = ?`,
		dev.GroupID,
	).Scan(&currentSeq, &devicesRev, &lastOpenedID, &lastOpenedAtMs, &lastOpenedBy, &lastOpenedSeq); err != nil {
		return nil, nil, 0, false, false, err
	}

	nextSeq := currentSeq + 1
	mutated := false
	lastOpenedChanged := false

	accepted := make([]string, 0, len(req.Lessons))
	conflicts := make([]RejectedConflict, 0)

	// Batch-load existing lesson rows in a single SELECT to eliminate N+1 queries.
	var existingMap map[string]lessonRow
	if len(req.Lessons) == 1 {
		row, exists, err := loadLessonRowTx(ctx, tx, dev.GroupID, req.Lessons[0].LessonID)
		if err != nil {
			return nil, nil, 0, false, false, err
		}
		if exists {
			existingMap = map[string]lessonRow{row.LessonID: row}
		}
	} else if len(req.Lessons) > 1 {
		ids := make([]string, len(req.Lessons))
		for i, l := range req.Lessons {
			ids[i] = l.LessonID
		}
		var err error
		existingMap, err = loadLessonRowsBatchTx(ctx, tx, dev.GroupID, ids)
		if err != nil {
			return nil, nil, 0, false, false, err
		}
	}

	rowsToUpsert := make([]lessonRow, 0, len(req.Lessons))

	for _, item := range req.Lessons {
		row, exists := existingMap[item.LessonID]
		rowChanged := false
		if !exists {
			row = lessonRow{
				GroupID:  dev.GroupID,
				LessonID: item.LessonID,
			}
		}

		if item.LessonCompleted && !row.LessonCompleted {
			row.LessonCompleted = true
			completedTS := item.CompletedAtMs
			if completedTS <= 0 && item.PB != nil {
				completedTS = item.PB.UpdatedAtMs
			}
			if completedTS <= 0 {
				completedTS = nowMs
			}
			row.CompletedAtMs = clampTS(completedTS, nowMs)
			rowChanged = true
		}

		pbChanged, pbConflict := mergeTrack(row.PB, item.PB, nowMs, dev.DeviceID, nextSeq)
		if pbConflict != nil {
			pbConflict.LessonID = item.LessonID
			pbConflict.Track = "pb"
			conflicts = append(conflicts, *pbConflict)
		}
		if pbChanged != nil {
			row.PB = pbChanged
			rowChanged = true
		}

		dgChanged, dgConflict := mergeTrack(row.DG, item.DG, nowMs, dev.DeviceID, nextSeq)
		if dgConflict != nil {
			dgConflict.LessonID = item.LessonID
			dgConflict.Track = "dg"
			conflicts = append(conflicts, *dgConflict)
		}
		if dgChanged != nil {
			row.DG = dgChanged
			rowChanged = true
		}

		if rowChanged {
			row.Seq = nextSeq
			rowsToUpsert = append(rowsToUpsert, row)
			mutated = true
		}
		if pbConflict == nil && dgConflict == nil || rowChanged {
			accepted = append(accepted, item.LessonID)
		}
	}

	if len(rowsToUpsert) == 1 {
		if err := upsertLessonRowTx(ctx, tx, rowsToUpsert[0]); err != nil {
			return nil, nil, 0, false, false, err
		}
	} else if len(rowsToUpsert) > 1 {
		stmt, err := tx.PrepareContext(ctx, upsertLessonSQL)
		if err != nil {
			return nil, nil, 0, false, false, err
		}
		defer func() { _ = stmt.Close() }()
		for _, row := range rowsToUpsert {
			if err := execUpsertLessonStmt(ctx, stmt, row); err != nil {
				return nil, nil, 0, false, false, err
			}
		}
	}

	var outLastOpened *LastOpenedOutput
	if req.LastOpened != nil && req.LastOpened.LessonID != "" {
		inLO := req.LastOpened
		inTS := clampTS(inLO.UpdatedAtMs, nowMs)

		acceptLO := false
		if !lastOpenedID.Valid || lastOpenedID.String == "" {
			acceptLO = true
		} else if inLO.BaseSeq >= lastOpenedSeq {
			acceptLO = lastOpenedID.String != inLO.LessonID
		} else if inTS > lastOpenedAtMs {
			acceptLO = true
		} else if inTS == lastOpenedAtMs && lastOpenedID.String != inLO.LessonID && dev.DeviceID > lastOpenedBy.String {
			acceptLO = true
		}

		if acceptLO {
			if _, err := tx.ExecContext(ctx, `
				UPDATE sync_groups
				SET last_opened_lesson_id = ?, last_opened_at_ms = ?, last_opened_by = ?, last_opened_seq = ?
				WHERE group_id = ?`,
				inLO.LessonID, inTS, dev.DeviceID, nextSeq, dev.GroupID,
			); err != nil {
				return nil, nil, 0, false, false, err
			}
			lastOpenedID = sql.NullString{String: inLO.LessonID, Valid: true}
			lastOpenedAtMs = inTS
			lastOpenedSeq = nextSeq
			lastOpenedChanged = true
			mutated = true
		}
		if lastOpenedID.Valid && lastOpenedID.String != "" {
			outLastOpened = &LastOpenedOutput{
				LessonID:    lastOpenedID.String,
				UpdatedAtMs: lastOpenedAtMs,
				Seq:         lastOpenedSeq,
			}
		}
	}

	var finalLO *LastOpenedOutput
	if lastOpenedID.Valid && lastOpenedID.String != "" {
		finalLO = &LastOpenedOutput{
			LessonID:    lastOpenedID.String,
			UpdatedAtMs: lastOpenedAtMs,
			Seq:         lastOpenedSeq,
		}
	}

	finalSeq := currentSeq
	if mutated {
		finalSeq = nextSeq
		if _, err := tx.ExecContext(ctx, `
			UPDATE sync_groups SET server_seq = ?, updated_at_ms = ? WHERE group_id = ?`,
			finalSeq, nowMs, dev.GroupID,
		); err != nil {
			return nil, nil, 0, false, false, err
		}
	}

	return &PushResult{
		ServerSeq:         finalSeq,
		AcceptedLessons:   accepted,
		RejectedConflicts: conflicts,
		LastOpened:        outLastOpened,
		LastOpenedChanged: lastOpenedChanged,
		Mutated:           mutated,
	}, finalLO, devicesRev, lastOpenedChanged, mutated, nil
}

// Pull returns all lessons modified after sinceSeq along with the group's latest lastOpened anchor.
func (s *Store) Pull(ctx context.Context, dev *AuthenticatedDevice, sinceSeq int64) (*PullResult, error) {
	return s.PullWithOptions(ctx, dev, sinceSeq, defaultPullLimit)
}

// PullWithOptions returns lessons modified after sinceSeq with pagination, read-pool concurrency,
// and zero-SQL memory cache short-circuiting when no newer sequence exists.
func (s *Store) PullWithOptions(ctx context.Context, dev *AuthenticatedDevice, sinceSeq int64, limit int) (*PullResult, error) {
	if sinceSeq < 0 {
		sinceSeq = 0
	}
	limit = normalizePullLimit(limit)

	// Zero-SQL fast path: if cached server_seq shows no changes since sinceSeq, return immediately.
	if meta, ok := s.getGroupMeta(dev.GroupID); ok && sinceSeq >= meta.serverSeq {
		s.pullCacheShortHits.Add(1)
		return &PullResult{
			GroupID:    dev.GroupID,
			ServerSeq:  meta.serverSeq,
			DevicesRev: meta.devicesRev,
			HasMore:    false,
			LastOpened: meta.lastOpened,
			Lessons:    []LessonPullOutput{},
		}, nil
	}

	var (
		serverSeq      int64
		devicesRev     int64
		lastOpenedID   sql.NullString
		lastOpenedAtMs int64
		lastOpenedSeq  int64
	)
	if err := s.readDB.QueryRowContext(ctx, `
		SELECT server_seq, devices_rev, last_opened_lesson_id, last_opened_at_ms, last_opened_seq
		FROM sync_groups
		WHERE group_id = ?`,
		dev.GroupID,
	).Scan(&serverSeq, &devicesRev, &lastOpenedID, &lastOpenedAtMs, &lastOpenedSeq); err != nil {
		return nil, err
	}

	var lo *LastOpenedOutput
	if lastOpenedID.Valid && lastOpenedID.String != "" {
		lo = &LastOpenedOutput{
			LessonID:    lastOpenedID.String,
			UpdatedAtMs: lastOpenedAtMs,
			Seq:         lastOpenedSeq,
		}
	}
	s.setGroupMeta(dev.GroupID, serverSeq, devicesRev, lo)

	// Skip lesson_progress scan completely when caller is already caught up.
	if sinceSeq >= serverSeq {
		return &PullResult{
			GroupID:    dev.GroupID,
			ServerSeq:  serverSeq,
			DevicesRev: devicesRev,
			HasMore:    false,
			LastOpened: lo,
			Lessons:    []LessonPullOutput{},
		}, nil
	}

	items, hasMore, err := queryLessonsSince(ctx, s.readDB, dev.GroupID, sinceSeq, limit)
	if err != nil {
		return nil, err
	}

	return &PullResult{
		GroupID:    dev.GroupID,
		ServerSeq:  serverSeq,
		DevicesRev: devicesRev,
		HasMore:    hasMore,
		LastOpened: lo,
		Lessons:    items,
	}, nil
}

// ListDevices lists all active (non-revoked) devices in the authenticated device's group.
func (s *Store) ListDevices(ctx context.Context, dev *AuthenticatedDevice) ([]DeviceSummary, error) {
	devices, _, err := s.ListDevicesWithRev(ctx, dev)
	return devices, err
}

// ListDevicesWithRev lists all active devices along with the persisted sync_groups.devices_rev.
func (s *Store) ListDevicesWithRev(ctx context.Context, dev *AuthenticatedDevice) ([]DeviceSummary, int64, error) {
	var devicesRev int64
	if err := s.readDB.QueryRowContext(ctx, `
		SELECT devices_rev FROM sync_groups WHERE group_id = ?`,
		dev.GroupID,
	).Scan(&devicesRev); err != nil {
		return nil, 0, err
	}

	rows, err := s.readDB.QueryContext(ctx, `
		SELECT device_id, device_name, platform, created_at_ms, last_seen_at_ms
		FROM sync_devices
		WHERE group_id = ? AND revoked_at_ms IS NULL
		ORDER BY created_at_ms ASC`,
		dev.GroupID,
	)
	if err != nil {
		return nil, 0, err
	}
	defer func() { _ = rows.Close() }()

	devices, err := scanDeviceSummaries(rows, dev.DeviceID)
	if err != nil {
		return nil, 0, err
	}

	// Merge in-memory pending last_seen timestamps so callers always see real-time presence.
	s.lastSeenMu.Lock()
	for i := range devices {
		if ts, ok := s.lastSeenPending[devices[i].DeviceID]; ok && ts > devices[i].LastSeenAtMs {
			devices[i].LastSeenAtMs = ts
		}
	}
	s.lastSeenMu.Unlock()
	return devices, devicesRev, nil
}

// RenameDevice updates the display name of the authenticated device and atomically bumps devices_rev.
func (s *Store) RenameDevice(ctx context.Context, dev *AuthenticatedDevice, newName string) (*DeviceSummary, error) {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()

	clean := auth.SanitizeDeviceName(newName, dev.Platform)
	nowMs := s.now().UnixMilli()

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer func() { _ = tx.Rollback() }()

	upd, err := tx.ExecContext(ctx, `
		UPDATE sync_devices SET device_name = ? WHERE device_id = ? AND group_id = ? AND revoked_at_ms IS NULL`,
		clean, dev.DeviceID, dev.GroupID,
	)
	if err != nil {
		return nil, err
	}
	affected, _ := upd.RowsAffected()
	if affected == 0 {
		return nil, ErrDeviceRevoked
	}

	if _, err := tx.ExecContext(ctx, `
		UPDATE sync_groups SET devices_rev = devices_rev + 1, updated_at_ms = ? WHERE group_id = ?`,
		nowMs, dev.GroupID,
	); err != nil {
		return nil, err
	}

	var devicesRev int64
	if err := tx.QueryRowContext(ctx, `
		SELECT devices_rev FROM sync_groups WHERE group_id = ?`,
		dev.GroupID,
	).Scan(&devicesRev); err != nil {
		return nil, err
	}

	var out DeviceSummary
	err = tx.QueryRowContext(ctx, `
		SELECT device_id, device_name, platform, created_at_ms, last_seen_at_ms
		FROM sync_devices
		WHERE device_id = ? AND group_id = ?`,
		dev.DeviceID, dev.GroupID,
	).Scan(&out.DeviceID, &out.DeviceName, &out.Platform, &out.CreatedAtMs, &out.LastSeenAtMs)
	if err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	s.invalidateAuthByDevice(dev.DeviceID)
	s.updateCachedDevicesRev(dev.GroupID, devicesRev)
	out.IsCurrent = true
	return &out, nil
}

// RevokeDevice revokes a device in the same group and marks the group orphaned when zero active devices remain.
func (s *Store) RevokeDevice(ctx context.Context, requester *AuthenticatedDevice, targetDeviceID string) error {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()

	nowMs := s.now().UnixMilli()
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()

	var existingRevoked sql.NullInt64
	err = tx.QueryRowContext(ctx, `
		SELECT revoked_at_ms FROM sync_devices WHERE device_id = ? AND group_id = ?`,
		targetDeviceID, requester.GroupID,
	).Scan(&existingRevoked)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrDeviceNotFound
	}
	if err != nil {
		return err
	}

	bumped := false
	if !existingRevoked.Valid {
		if _, err := tx.ExecContext(ctx, `
			UPDATE sync_devices SET revoked_at_ms = ? WHERE device_id = ? AND group_id = ?`,
			nowMs, targetDeviceID, requester.GroupID,
		); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `
			UPDATE sync_groups SET devices_rev = devices_rev + 1, updated_at_ms = ? WHERE group_id = ?`,
			nowMs, requester.GroupID,
		); err != nil {
			return err
		}
		bumped = true
	}

	if _, err := tx.ExecContext(ctx, `UPDATE pairing_tickets SET expires_at_ms=? WHERE created_by=? AND consumed_at_ms IS NULL AND expires_at_ms>?`, nowMs, targetDeviceID, nowMs); err != nil {
		return err
	}
	var activeCount int
	if err := tx.QueryRowContext(ctx, `
		SELECT COUNT(*) FROM sync_devices WHERE group_id = ? AND revoked_at_ms IS NULL`,
		requester.GroupID,
	).Scan(&activeCount); err != nil {
		return err
	}

	if activeCount == 0 {
		if _, err := tx.ExecContext(ctx, `
			UPDATE sync_groups SET orphaned_at_ms = COALESCE(orphaned_at_ms, ?) WHERE group_id = ?`,
			nowMs, requester.GroupID,
		); err != nil {
			return err
		}
	}

	var devicesRev int64
	if bumped {
		if err := tx.QueryRowContext(ctx, `
			SELECT devices_rev FROM sync_groups WHERE group_id = ?`,
			requester.GroupID,
		).Scan(&devicesRev); err != nil {
			return err
		}
	}

	if err := tx.Commit(); err != nil {
		return err
	}
	s.invalidateAuthByDevice(targetDeviceID)
	if bumped {
		s.updateCachedDevicesRev(requester.GroupID, devicesRev)
	}
	return nil
}

// Cleanup deletes expired pairing tickets, expired pairing attempts (24h), 7-day orphaned groups,
// and 180-day dormant single-device groups (protecting active read-only devices).
func (s *Store) Cleanup(ctx context.Context) (CleanupStats, error) {
	// Flush buffered last_seen updates first so active read-only devices are never purged.
	_ = s.FlushLastSeen(ctx)

	s.writeMu.Lock()
	defer s.writeMu.Unlock()

	nowMs := s.now().UnixMilli()
	var stats CleanupStats

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return stats, err
	}
	defer func() { _ = tx.Rollback() }()

	if _, err := tx.ExecContext(ctx, `DELETE FROM pairing_attempts WHERE expires_at_ms < ?`, nowMs); err != nil {
		return stats, err
	}
	resTickets, err := tx.ExecContext(ctx, `
		DELETE FROM pairing_tickets WHERE expires_at_ms < ?`,
		nowMs-ticketRetentionMs,
	)
	if err != nil {
		return stats, err
	}
	stats.ExpiredTicketsDeleted, _ = resTickets.RowsAffected()

	resOrphaned, err := tx.ExecContext(ctx, `
		DELETE FROM sync_groups WHERE orphaned_at_ms IS NOT NULL AND orphaned_at_ms <= ?`,
		nowMs-orphanRetentionMs,
	)
	if err != nil {
		return stats, err
	}
	stats.OrphanedGroupsDeleted, _ = resOrphaned.RowsAffected()

	staleCutoff := nowMs - staleGroupAgeMs
	resStale, err := tx.ExecContext(ctx, `
		DELETE FROM sync_groups
		WHERE updated_at_ms <= ?
		  AND (SELECT COUNT(*) FROM sync_devices d WHERE d.group_id = sync_groups.group_id AND d.revoked_at_ms IS NULL) <= 1
		  AND NOT EXISTS (
		    SELECT 1 FROM sync_devices d
		    WHERE d.group_id = sync_groups.group_id
		      AND d.revoked_at_ms IS NULL
		      AND d.last_seen_at_ms > ?
		  )`,
		staleCutoff, staleCutoff,
	)
	if err != nil {
		return stats, err
	}
	stats.StaleGroupsDeleted, _ = resStale.RowsAffected()

	if err := tx.Commit(); err != nil {
		return stats, err
	}
	// Always evict expired authCache entries during maintenance.
	s.authMu.Lock()
	s.evictExpiredAuthCacheLocked(nowMs)
	s.authMu.Unlock()

	if stats.OrphanedGroupsDeleted > 0 || stats.StaleGroupsDeleted > 0 {
		s.clearCaches()
	}
	return stats, nil
}

// --- Internal helpers ---

type trackState struct {
	PositionMs   int64
	SegmentIndex *int
	DurationMs   *int64
	UpdatedAtMs  int64
	UpdatedBy    string
	Seq          int64
}

type lessonRow struct {
	GroupID         string
	LessonID        string
	LessonCompleted bool
	CompletedAtMs   int64
	PB              *trackState
	DG              *trackState
	Seq             int64
}

func validatePushRequest(req PushRequest) error {
	if len(req.Lessons) > MaxPushLessons {
		return ErrTooManyLessons
	}
	seen := make(map[string]struct{}, len(req.Lessons))
	for _, l := range req.Lessons {
		if !lessons.IsValid(l.LessonID) {
			return ErrInvalidLessonID
		}
		if _, dup := seen[l.LessonID]; dup {
			return ErrDuplicateLessonID
		}
		seen[l.LessonID] = struct{}{}

		if err := validateTrackInput(l.PB); err != nil {
			return err
		}
		if err := validateTrackInput(l.DG); err != nil {
			return err
		}
	}
	if req.LastOpened != nil && req.LastOpened.LessonID != "" && !lessons.IsValid(req.LastOpened.LessonID) {
		return ErrInvalidLessonID
	}
	return nil
}

func validateTrackInput(in *TrackPointInput) error {
	if in == nil {
		return nil
	}
	if in.PositionMs < 0 || in.PositionMs > MaxTrackDurationMs {
		return ErrInvalidPosition
	}
	if in.DurationMs != nil && (*in.DurationMs < 0 || *in.DurationMs > MaxTrackDurationMs) {
		return ErrInvalidPosition
	}
	if in.SegmentIndex != nil && (*in.SegmentIndex < 0 || *in.SegmentIndex > MaxSegmentIndex) {
		return ErrInvalidPosition
	}
	return nil
}

func clampTS(ts, nowMs int64) int64 {
	minTS := nowMs - pastClockWindowMs
	maxTS := nowMs + futureClockWindowMs
	if ts < minTS {
		return minTS
	}
	if ts > maxTS {
		return maxTS
	}
	return ts
}

func mergeTrack(existing *trackState, incoming *TrackPointInput, nowMs int64, deviceID string, candidateSeq int64) (*trackState, *RejectedConflict) {
	if incoming == nil {
		return nil, nil
	}
	inTS := clampTS(incoming.UpdatedAtMs, nowMs)

	buildAccepted := func() *trackState {
		return &trackState{
			PositionMs:   incoming.PositionMs,
			SegmentIndex: cloneIntPtr(incoming.SegmentIndex),
			DurationMs:   cloneInt64Ptr(incoming.DurationMs),
			UpdatedAtMs:  inTS,
			UpdatedBy:    deviceID,
			Seq:          candidateSeq,
		}
	}

	if existing == nil {
		return buildAccepted(), nil
	}
	if incoming.BaseSeq >= existing.Seq {
		if sameTrackValues(existing, incoming) {
			return nil, nil
		}
		return buildAccepted(), nil
	}

	// Concurrent offline edit: incoming.BaseSeq < existing.Seq
	if inTS > existing.UpdatedAtMs {
		return buildAccepted(), nil
	}
	if inTS == existing.UpdatedAtMs {
		if incoming.PositionMs > existing.PositionMs {
			return buildAccepted(), nil
		}
		if incoming.PositionMs == existing.PositionMs {
			if sameTrackValues(existing, incoming) {
				return nil, nil
			}
			if deviceID > existing.UpdatedBy {
				return buildAccepted(), nil
			}
		}
	}

	return nil, &RejectedConflict{
		Reason: "stale_concurrent_edit",
		ServerTrack: &TrackPointOutput{
			PositionMs:   existing.PositionMs,
			SegmentIndex: cloneIntPtr(existing.SegmentIndex),
			DurationMs:   cloneInt64Ptr(existing.DurationMs),
			UpdatedAtMs:  existing.UpdatedAtMs,
			Seq:          existing.Seq,
		},
	}
}

func sameTrackValues(existing *trackState, incoming *TrackPointInput) bool {
	if existing.PositionMs != incoming.PositionMs {
		return false
	}
	if !equalIntPtr(existing.SegmentIndex, incoming.SegmentIndex) {
		return false
	}
	return equalInt64Ptr(existing.DurationMs, incoming.DurationMs)
}

func loadAllLessonRowsTx(ctx context.Context, tx *sql.Tx, groupID string) (map[string]lessonRow, error) {
	rows, err := tx.QueryContext(ctx, `
		SELECT lesson_id, lesson_completed, completed_at_ms,
		       pb_position_ms, pb_segment_index, pb_duration_ms, pb_updated_at_ms, pb_updated_by, pb_seq,
		       dg_position_ms, dg_segment_index, dg_duration_ms, dg_updated_at_ms, dg_updated_by, dg_seq,
		       seq
		FROM lesson_progress
		WHERE group_id = ?`,
		groupID,
	)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()

	out := make(map[string]lessonRow)
	for rows.Next() {
		var (
			row          lessonRow
			completedInt int
			pbPos, pbDur sql.NullInt64
			pbSeg        sql.NullInt64
			pbUpdatedAt  int64
			pbBy         sql.NullString
			pbSeq        int64
			dgPos, dgDur sql.NullInt64
			dgSeg        sql.NullInt64
			dgUpdatedAt  int64
			dgBy         sql.NullString
			dgSeq        int64
		)
		if err := rows.Scan(
			&row.LessonID, &completedInt, &row.CompletedAtMs,
			&pbPos, &pbSeg, &pbDur, &pbUpdatedAt, &pbBy, &pbSeq,
			&dgPos, &dgSeg, &dgDur, &dgUpdatedAt, &dgBy, &dgSeq,
			&row.Seq,
		); err != nil {
			return nil, err
		}
		row.GroupID = groupID
		row.LessonCompleted = completedInt != 0
		row.PB = buildTrackState(pbPos, pbSeg, pbDur, pbUpdatedAt, pbBy, pbSeq)
		row.DG = buildTrackState(dgPos, dgSeg, dgDur, dgUpdatedAt, dgBy, dgSeq)
		out[row.LessonID] = row
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

func pickMergedTrack(a, b *trackState, newSeq int64) *trackState {
	if a == nil && b == nil {
		return nil
	}
	var winner *trackState
	switch {
	case a == nil:
		winner = b
	case b == nil:
		winner = a
	case b.UpdatedAtMs > a.UpdatedAtMs:
		winner = b
	case a.UpdatedAtMs > b.UpdatedAtMs:
		winner = a
	case b.PositionMs > a.PositionMs:
		winner = b
	case a.PositionMs > b.PositionMs:
		winner = a
	case b.UpdatedBy > a.UpdatedBy:
		winner = b
	default:
		winner = a
	}
	return &trackState{
		PositionMs:   winner.PositionMs,
		SegmentIndex: cloneIntPtr(winner.SegmentIndex),
		DurationMs:   cloneInt64Ptr(winner.DurationMs),
		UpdatedAtMs:  winner.UpdatedAtMs,
		UpdatedBy:    winner.UpdatedBy,
		Seq:          newSeq,
	}
}

func mergeLessonRowsForGroupMerge(targetGroupID string, a, b lessonRow, newSeq int64) lessonRow {
	completed := a.LessonCompleted || b.LessonCompleted
	completedAt := a.CompletedAtMs
	if completed {
		if completedAt <= 0 || (b.CompletedAtMs > 0 && b.CompletedAtMs < completedAt) {
			completedAt = b.CompletedAtMs
		}
	}
	return lessonRow{
		GroupID:         targetGroupID,
		LessonID:        a.LessonID,
		LessonCompleted: completed,
		CompletedAtMs:   completedAt,
		PB:              pickMergedTrack(a.PB, b.PB, newSeq),
		DG:              pickMergedTrack(a.DG, b.DG, newSeq),
		Seq:             newSeq,
	}
}

func loadLessonRowTx(ctx context.Context, tx *sql.Tx, groupID, lessonID string) (lessonRow, bool, error) {
	var (
		row          lessonRow
		completedInt int
		pbPos, pbDur sql.NullInt64
		pbSeg        sql.NullInt64
		pbUpdatedAt  int64
		pbBy         sql.NullString
		pbSeq        int64
		dgPos, dgDur sql.NullInt64
		dgSeg        sql.NullInt64
		dgUpdatedAt  int64
		dgBy         sql.NullString
		dgSeq        int64
	)
	err := tx.QueryRowContext(ctx, `
		SELECT lesson_completed, completed_at_ms,
		       pb_position_ms, pb_segment_index, pb_duration_ms, pb_updated_at_ms, pb_updated_by, pb_seq,
		       dg_position_ms, dg_segment_index, dg_duration_ms, dg_updated_at_ms, dg_updated_by, dg_seq,
		       seq
		FROM lesson_progress
		WHERE group_id = ? AND lesson_id = ?`,
		groupID, lessonID,
	).Scan(
		&completedInt, &row.CompletedAtMs,
		&pbPos, &pbSeg, &pbDur, &pbUpdatedAt, &pbBy, &pbSeq,
		&dgPos, &dgSeg, &dgDur, &dgUpdatedAt, &dgBy, &dgSeq,
		&row.Seq,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return lessonRow{}, false, nil
	}
	if err != nil {
		return lessonRow{}, false, err
	}
	row.GroupID = groupID
	row.LessonID = lessonID
	row.LessonCompleted = completedInt != 0
	row.PB = buildTrackState(pbPos, pbSeg, pbDur, pbUpdatedAt, pbBy, pbSeq)
	row.DG = buildTrackState(dgPos, dgSeg, dgDur, dgUpdatedAt, dgBy, dgSeq)
	return row, true, nil
}

const upsertLessonSQL = `
	INSERT INTO lesson_progress (
		group_id, lesson_id, lesson_completed, completed_at_ms,
		pb_position_ms, pb_segment_index, pb_duration_ms, pb_updated_at_ms, pb_updated_by, pb_seq,
		dg_position_ms, dg_segment_index, dg_duration_ms, dg_updated_at_ms, dg_updated_by, dg_seq,
		seq
	) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	ON CONFLICT(group_id, lesson_id) DO UPDATE SET
		lesson_completed = excluded.lesson_completed,
		completed_at_ms  = excluded.completed_at_ms,
		pb_position_ms   = excluded.pb_position_ms,
		pb_segment_index = excluded.pb_segment_index,
		pb_duration_ms   = excluded.pb_duration_ms,
		pb_updated_at_ms = excluded.pb_updated_at_ms,
		pb_updated_by    = excluded.pb_updated_by,
		pb_seq           = excluded.pb_seq,
		dg_position_ms   = excluded.dg_position_ms,
		dg_segment_index = excluded.dg_segment_index,
		dg_duration_ms   = excluded.dg_duration_ms,
		dg_updated_at_ms = excluded.dg_updated_at_ms,
		dg_updated_by    = excluded.dg_updated_by,
		dg_seq           = excluded.dg_seq,
		seq              = excluded.seq`

func normalizePullLimit(limit int) int {
	if limit <= 0 {
		return defaultPullLimit
	}
	if limit > maxPullLimit {
		return maxPullLimit
	}
	return limit
}

type queryRunner interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
}

func queryLessonsSince(ctx context.Context, q queryRunner, groupID string, sinceSeq int64, limit int) ([]LessonPullOutput, bool, error) {
	rows, err := q.QueryContext(ctx, `
		SELECT lesson_id, lesson_completed, completed_at_ms,
		       pb_position_ms, pb_segment_index, pb_duration_ms, pb_updated_at_ms, pb_seq,
		       dg_position_ms, dg_segment_index, dg_duration_ms, dg_updated_at_ms, dg_seq,
		       seq
		FROM lesson_progress
		WHERE group_id = ? AND seq > ?
		ORDER BY seq ASC, lesson_id ASC
		LIMIT ?`,
		groupID, sinceSeq, limit+1,
	)
	if err != nil {
		return nil, false, err
	}
	defer func() { _ = rows.Close() }()

	items := make([]LessonPullOutput, 0)
	hasMore := false
	for rows.Next() {
		if len(items) >= limit {
			hasMore = true
			break
		}
		var (
			lessonID      string
			completedInt  int
			completedAtMs int64
			pbPos, pbDur  sql.NullInt64
			pbSeg         sql.NullInt64
			pbUpdatedAt   int64
			pbSeq         int64
			dgPos, dgDur  sql.NullInt64
			dgSeg         sql.NullInt64
			dgUpdatedAt   int64
			dgSeq         int64
			rowSeq        int64
		)
		if err := rows.Scan(
			&lessonID, &completedInt, &completedAtMs,
			&pbPos, &pbSeg, &pbDur, &pbUpdatedAt, &pbSeq,
			&dgPos, &dgSeg, &dgDur, &dgUpdatedAt, &dgSeq,
			&rowSeq,
		); err != nil {
			return nil, false, err
		}
		items = append(items, LessonPullOutput{
			LessonID:        lessonID,
			LessonCompleted: completedInt != 0,
			CompletedAtMs:   completedAtMs,
			Seq:             rowSeq,
			PB:              buildTrackOutput(pbPos, pbSeg, pbDur, pbUpdatedAt, pbSeq),
			DG:              buildTrackOutput(dgPos, dgSeg, dgDur, dgUpdatedAt, dgSeq),
		})
	}
	if err := rows.Err(); err != nil {
		return nil, false, err
	}
	return items, hasMore, nil
}

func queryLessonsSinceTx(ctx context.Context, tx *sql.Tx, groupID string, sinceSeq int64, limit int) ([]LessonPullOutput, bool, error) {
	return queryLessonsSince(ctx, tx, groupID, sinceSeq, limit)
}

func loadLessonRowsBatchTx(ctx context.Context, tx *sql.Tx, groupID string, lessonIDs []string) (map[string]lessonRow, error) {
	if len(lessonIDs) == 0 {
		return nil, nil
	}
	placeholders := strings.Repeat("?,", len(lessonIDs))
	placeholders = placeholders[:len(placeholders)-1]

	args := make([]any, 0, len(lessonIDs)+1)
	args = append(args, groupID)
	for _, id := range lessonIDs {
		args = append(args, id)
	}

	rows, err := tx.QueryContext(ctx, `
		SELECT lesson_id, lesson_completed, completed_at_ms,
		       pb_position_ms, pb_segment_index, pb_duration_ms, pb_updated_at_ms, pb_updated_by, pb_seq,
		       dg_position_ms, dg_segment_index, dg_duration_ms, dg_updated_at_ms, dg_updated_by, dg_seq,
		       seq
		FROM lesson_progress
		WHERE group_id = ? AND lesson_id IN (`+placeholders+`)`,
		args...,
	)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()

	out := make(map[string]lessonRow, len(lessonIDs))
	for rows.Next() {
		var (
			row          lessonRow
			completedInt int
			pbPos, pbDur sql.NullInt64
			pbSeg        sql.NullInt64
			pbUpdatedAt  int64
			pbBy         sql.NullString
			pbSeq        int64
			dgPos, dgDur sql.NullInt64
			dgSeg        sql.NullInt64
			dgUpdatedAt  int64
			dgBy         sql.NullString
			dgSeq        int64
		)
		if err := rows.Scan(
			&row.LessonID, &completedInt, &row.CompletedAtMs,
			&pbPos, &pbSeg, &pbDur, &pbUpdatedAt, &pbBy, &pbSeq,
			&dgPos, &dgSeg, &dgDur, &dgUpdatedAt, &dgBy, &dgSeq,
			&row.Seq,
		); err != nil {
			return nil, err
		}
		row.GroupID = groupID
		row.LessonCompleted = completedInt != 0
		row.PB = buildTrackState(pbPos, pbSeg, pbDur, pbUpdatedAt, pbBy, pbSeq)
		row.DG = buildTrackState(dgPos, dgSeg, dgDur, dgUpdatedAt, dgBy, dgSeq)
		out[row.LessonID] = row
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

func execUpsertLessonStmt(ctx context.Context, stmt *sql.Stmt, row lessonRow) error {
	completedInt := 0
	if row.LessonCompleted {
		completedInt = 1
	}
	pbPos, pbSeg, pbDur, pbTS, pbBy, pbSeq := unpackTrackState(row.PB)
	dgPos, dgSeg, dgDur, dgTS, dgBy, dgSeq := unpackTrackState(row.DG)

	_, err := stmt.ExecContext(ctx,
		row.GroupID, row.LessonID, completedInt, row.CompletedAtMs,
		pbPos, pbSeg, pbDur, pbTS, pbBy, pbSeq,
		dgPos, dgSeg, dgDur, dgTS, dgBy, dgSeq,
		row.Seq,
	)
	return err
}

func upsertLessonRowTx(ctx context.Context, tx *sql.Tx, row lessonRow) error {
	completedInt := 0
	if row.LessonCompleted {
		completedInt = 1
	}
	pbPos, pbSeg, pbDur, pbTS, pbBy, pbSeq := unpackTrackState(row.PB)
	dgPos, dgSeg, dgDur, dgTS, dgBy, dgSeq := unpackTrackState(row.DG)

	_, err := tx.ExecContext(ctx, upsertLessonSQL,
		row.GroupID, row.LessonID, completedInt, row.CompletedAtMs,
		pbPos, pbSeg, pbDur, pbTS, pbBy, pbSeq,
		dgPos, dgSeg, dgDur, dgTS, dgBy, dgSeq,
		row.Seq,
	)
	return err
}

func queryActiveDevicesTx(ctx context.Context, tx *sql.Tx, groupID, currentDeviceID string) ([]DeviceSummary, error) {
	rows, err := tx.QueryContext(ctx, `
		SELECT device_id, device_name, platform, created_at_ms, last_seen_at_ms
		FROM sync_devices
		WHERE group_id = ? AND revoked_at_ms IS NULL
		ORDER BY created_at_ms ASC`,
		groupID,
	)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	return scanDeviceSummaries(rows, currentDeviceID)
}

func scanDeviceSummaries(rows *sql.Rows, currentDeviceID string) ([]DeviceSummary, error) {
	out := make([]DeviceSummary, 0)
	for rows.Next() {
		var d DeviceSummary
		if err := rows.Scan(&d.DeviceID, &d.DeviceName, &d.Platform, &d.CreatedAtMs, &d.LastSeenAtMs); err != nil {
			return nil, err
		}
		d.IsCurrent = d.DeviceID == currentDeviceID
		out = append(out, d)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

func buildTrackState(pos, seg, dur sql.NullInt64, updatedAt int64, updatedBy sql.NullString, seq int64) *trackState {
	if !pos.Valid {
		return nil
	}
	t := &trackState{
		PositionMs:  pos.Int64,
		UpdatedAtMs: updatedAt,
		UpdatedBy:   updatedBy.String,
		Seq:         seq,
	}
	if seg.Valid {
		v := int(seg.Int64)
		t.SegmentIndex = &v
	}
	if dur.Valid {
		v := dur.Int64
		t.DurationMs = &v
	}
	return t
}

func buildTrackOutput(pos, seg, dur sql.NullInt64, updatedAt, seq int64) *TrackPointOutput {
	if !pos.Valid {
		return nil
	}
	t := &TrackPointOutput{
		PositionMs:  pos.Int64,
		UpdatedAtMs: updatedAt,
		Seq:         seq,
	}
	if seg.Valid {
		v := int(seg.Int64)
		t.SegmentIndex = &v
	}
	if dur.Valid {
		v := dur.Int64
		t.DurationMs = &v
	}
	return t
}

func unpackTrackState(t *trackState) (pos, seg, dur sql.NullInt64, updatedAt int64, updatedBy sql.NullString, seq int64) {
	if t == nil {
		return
	}
	pos = sql.NullInt64{Int64: t.PositionMs, Valid: true}
	if t.SegmentIndex != nil {
		seg = sql.NullInt64{Int64: int64(*t.SegmentIndex), Valid: true}
	}
	if t.DurationMs != nil {
		dur = sql.NullInt64{Int64: *t.DurationMs, Valid: true}
	}
	updatedAt = t.UpdatedAtMs
	if t.UpdatedBy != "" {
		updatedBy = sql.NullString{String: t.UpdatedBy, Valid: true}
	}
	seq = t.Seq
	return
}

func cloneIntPtr(p *int) *int {
	if p == nil {
		return nil
	}
	v := *p
	return &v
}

func cloneInt64Ptr(p *int64) *int64 {
	if p == nil {
		return nil
	}
	v := *p
	return &v
}

func equalIntPtr(a, b *int) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return *a == *b
}

func equalInt64Ptr(a, b *int64) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return *a == *b
}
