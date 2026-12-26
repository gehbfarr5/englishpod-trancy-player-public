package store

import (
	"context"
	"database/sql"
	"fmt"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestDevicesRevMigrationAndPersistenceAcrossReopen(t *testing.T) {
	ctx := context.Background()
	now := time.UnixMilli(1795400000000)
	nowFn := func() time.Time { return now }
	dbPath := filepath.Join(t.TempDir(), "legacy.db")

	// Seed a legacy DB without devices_rev column.
	rawDB, err := sql.Open("sqlite", buildSQLiteDSN(dbPath, false))
	if err != nil {
		t.Fatal(err)
	}
	legacySchema := strings.ReplaceAll(schemaSQL, "  devices_rev           INTEGER NOT NULL DEFAULT 1,\n", "")
	if _, err := rawDB.Exec(legacySchema); err != nil {
		_ = rawDB.Close()
		t.Fatal(err)
	}
	if err := rawDB.Close(); err != nil {
		t.Fatal(err)
	}

	// Open with migration -> must succeed and default devices_rev to 1.
	st, err := Open(dbPath, nowFn)
	if err != nil {
		t.Fatalf("Open legacy db failed: %v", err)
	}

	pA, err := st.CreatePairingTicket(ctx, nil, "Phone A", "ios", 5*time.Minute)
	if err != nil {
		t.Fatal(err)
	}
	devA, err := st.AuthenticateDevice(ctx, pA.DeviceToken)
	if err != nil {
		t.Fatal(err)
	}

	_, rev1, err := st.ListDevicesWithRev(ctx, devA)
	if err != nil || rev1 != 1 {
		t.Fatalf("initial devices_rev = %d (err=%v), want 1", rev1, err)
	}

	// Join device B -> rev bumps to 2.
	cB, err := st.ClaimPairingTicket(ctx, nil, pA.Code, "Web B", "web", 10)
	if err != nil {
		t.Fatal(err)
	}
	if cB.DevicesRev != 2 {
		t.Fatalf("join devices_rev = %d, want 2", cB.DevicesRev)
	}
	if err := st.Close(); err != nil {
		t.Fatal(err)
	}

	// Reopen DB (cold cache!) -> persisted rev must still be 2, and cold rename must bump to 3.
	st2, err := Open(dbPath, nowFn)
	if err != nil {
		t.Fatalf("reopen failed: %v", err)
	}
	defer func() { _ = st2.Close() }()

	devA2, err := st2.AuthenticateDevice(ctx, pA.DeviceToken)
	if err != nil {
		t.Fatal(err)
	}
	pullBefore, err := st2.Pull(ctx, devA2, 0)
	if err != nil || pullBefore.DevicesRev != 2 {
		t.Fatalf("reopened pull devices_rev = %d (err=%v), want 2", pullBefore.DevicesRev, err)
	}

	// Clear groupMetaCache to simulate truly cold rename.
	st2.deleteGroupMeta(devA2.GroupID)
	if _, err := st2.RenameDevice(ctx, devA2, "Phone A Renamed"); err != nil {
		t.Fatal(err)
	}
	pullAfterRename, err := st2.Pull(ctx, devA2, 0)
	if err != nil || pullAfterRename.DevicesRev != 3 {
		t.Fatalf("after cold rename devices_rev = %d (err=%v), want 3", pullAfterRename.DevicesRev, err)
	}

	// Revoke B -> rev bumps to 4.
	if err := st2.RevokeDevice(ctx, devA2, cB.DeviceID); err != nil {
		t.Fatal(err)
	}
	_, revAfterRevoke, err := st2.ListDevicesWithRev(ctx, devA2)
	if err != nil || revAfterRevoke != 4 {
		t.Fatalf("after revoke devices_rev = %d (err=%v), want 4", revAfterRevoke, err)
	}
	// Duplicate revoke of already-revoked device must NOT bump again.
	if err := st2.RevokeDevice(ctx, devA2, cB.DeviceID); err != nil {
		t.Fatal(err)
	}
	_, revAfterDupRevoke, err := st2.ListDevicesWithRev(ctx, devA2)
	if err != nil || revAfterDupRevoke != 4 {
		t.Fatalf("after duplicate revoke devices_rev = %d (err=%v), want 4", revAfterDupRevoke, err)
	}
}

func TestPairingAttemptsCleanupAt24h(t *testing.T) {
	ctx := context.Background()
	now := time.UnixMilli(1795400000000)
	st := openTestStore(t, &now)

	key := strings.Repeat("1", 64)
	if _, err := st.CreatePairingTicket(ctx, nil, "Phone", "ios", 5*time.Minute, key); err != nil {
		t.Fatal(err)
	}

	countAttempts := func() int {
		t.Helper()
		var n int
		if err := st.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM pairing_attempts`).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}

	// At +23h59m, receipt must still exist.
	now = now.Add(24*time.Hour - time.Minute)
	if _, err := st.Cleanup(ctx); err != nil {
		t.Fatal(err)
	}
	if n := countAttempts(); n != 1 {
		t.Fatalf("expected 1 pairing_attempt before 24h expiry, got %d", n)
	}

	// At +24h01m, receipt must be deleted immediately (NOT retained until 48h).
	now = now.Add(2 * time.Minute)
	if _, err := st.Cleanup(ctx); err != nil {
		t.Fatal(err)
	}
	if n := countAttempts(); n != 0 {
		t.Fatalf("expected 0 pairing_attempts after 24h expiry, got %d", n)
	}
}

func TestActiveReadOnlySingleDeviceSurvives180DayCleanup(t *testing.T) {
	ctx := context.Background()
	now := time.UnixMilli(1795400000000)
	st := openTestStore(t, &now)

	activePair, err := st.CreatePairingTicket(ctx, nil, "Reader", "ios", 5*time.Minute)
	if err != nil {
		t.Fatal(err)
	}
	dormantPair, err := st.CreatePairingTicket(ctx, nil, "Abandoned", "web", 5*time.Minute)
	if err != nil {
		t.Fatal(err)
	}

	// Advance 181 days. Reader only authenticates (read-only), never writes!
	now = now.Add(181 * 24 * time.Hour)
	if _, err := st.AuthenticateDevice(ctx, activePair.DeviceToken); err != nil {
		t.Fatal(err)
	}

	stats, err := st.Cleanup(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if stats.StaleGroupsDeleted != 1 {
		t.Fatalf("StaleGroupsDeleted = %d, want 1", stats.StaleGroupsDeleted)
	}

	// Active read-only group must survive.
	var activeExists, dormantExists int
	if err := st.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM sync_groups WHERE group_id = ?`, activePair.GroupID).Scan(&activeExists); err != nil {
		t.Fatal(err)
	}
	if err := st.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM sync_groups WHERE group_id = ?`, dormantPair.GroupID).Scan(&dormantExists); err != nil {
		t.Fatal(err)
	}
	if activeExists != 1 || dormantExists != 0 {
		t.Fatalf("unexpected survival state: active=%d dormant=%d", activeExists, dormantExists)
	}
}

func TestCacheEvictionBoundsMemory(t *testing.T) {
	ctx := context.Background()
	now := time.UnixMilli(1795400000000)
	st := openTestStore(t, &now)
	st.authCacheMax = 5
	st.groupMetaCacheMax = 5

	// Populate more than authCacheMax entries.
	for i := 0; i < 12; i++ {
		tok := fmt.Sprintf("hash-%d", i)
		st.putAuthCache(tok, AuthenticatedDevice{DeviceID: fmt.Sprintf("d-%d", i), GroupID: fmt.Sprintf("g-%d", i)}, now.UnixMilli())
	}
	st.authMu.RLock()
	authLen := len(st.authCache)
	st.authMu.RUnlock()
	if authLen > st.authCacheMax {
		t.Fatalf("authCache size %d exceeded max %d", authLen, st.authCacheMax)
	}

	// Populate more than groupMetaCacheMax entries.
	for i := 0; i < 12; i++ {
		now = now.Add(time.Millisecond)
		st.setGroupMeta(fmt.Sprintf("g-%d", i), int64(i), 1, nil)
	}
	st.groupMu.RLock()
	groupLen := len(st.groupMetaCache)
	st.groupMu.RUnlock()
	if groupLen > st.groupMetaCacheMax {
		t.Fatalf("groupMetaCache size %d exceeded max %d", groupLen, st.groupMetaCacheMax)
	}

	// Cleanup must evict expired authCache entries even when zero groups are deleted.
	now = now.Add(time.Duration(authCacheTTLMs)*time.Millisecond + time.Second)
	stats, err := st.Cleanup(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if stats.OrphanedGroupsDeleted != 0 || stats.StaleGroupsDeleted != 0 {
		t.Fatalf("unexpected group deletions: %+v", stats)
	}
	st.authMu.RLock()
	authAfterCleanup := len(st.authCache)
	st.authMu.RUnlock()
	if authAfterCleanup != 0 {
		t.Fatalf("expected 0 expired authCache entries after Cleanup, got %d", authAfterCleanup)
	}
}
