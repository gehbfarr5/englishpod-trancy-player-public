package store

import (
	"context"
	"database/sql"
	"errors"
	"strings"

	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/auth"
)

// PairInspectResult deliberately excludes names, group IDs, and credentials.
// Confirmation binds explicit consent to the current membership and invitation.
type PairInspectResult struct {
	Kind string `json:"kind"`
	ExpiresAtMs int64 `json:"expiresAtMs"`
	Confirmation string `json:"confirmation,omitempty"`
}

var ErrMergeConfirmationRequired = errors.New("merge confirmation required or stale")

func validatePairIssuer(ctx context.Context, tx *sql.Tx, groupID, issuerID string) error {
	var active int
	err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM sync_devices WHERE device_id = ? AND group_id = ? AND revoked_at_ms IS NULL`, issuerID, groupID).Scan(&active)
	if err != nil { return err }
	if active != 1 { return ErrCodeExpired }
	return nil
}

func pairMembership(ctx context.Context, tx *sql.Tx, groupID string) ([]string, error) {
	rows, err := tx.QueryContext(ctx, `SELECT device_id FROM sync_devices WHERE group_id = ? AND revoked_at_ms IS NULL ORDER BY device_id`, groupID)
	if err != nil { return nil, err }
	defer rows.Close()
	var ids []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil { return nil, err }
		ids = append(ids, id)
	}
	return ids, rows.Err()
}

func pairConfirmation(ctx context.Context, tx *sql.Tx, codeHash, callerID, callerGroup, targetGroup string) (string, error) {
	a, err := pairMembership(ctx, tx, callerGroup)
	if err != nil { return "", err }
	b, err := pairMembership(ctx, tx, targetGroup)
	if err != nil { return "", err }
	// Context digest is not an authentication token; claim still authenticates caller and checks code.
	return auth.HashSecret(strings.Join([]string{"ep-merge-v1", codeHash, callerID, callerGroup, strings.Join(a, ","), targetGroup, strings.Join(b, ",")}, "|")), nil
}

// InspectPairingTicket reads a consistent snapshot without consuming or modifying a ticket.
func (s *Store) InspectPairingTicket(ctx context.Context, caller *AuthenticatedDevice, code string, maxDevices int) (*PairInspectResult, error) {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil { return nil, err }
	defer func(){ _ = tx.Rollback() }()
	var groupID, issuerID string
	var expiry int64
	var consumed sql.NullInt64
	hash := auth.HashSecret(code)
	err = tx.QueryRowContext(ctx, `SELECT group_id, created_by, expires_at_ms, consumed_at_ms FROM pairing_tickets WHERE code_hash = ?`, hash).Scan(&groupID, &issuerID, &expiry, &consumed)
	if errors.Is(err, sql.ErrNoRows) { return nil, ErrCodeNotFound }
	if err != nil { return nil, err }
	if consumed.Valid { return nil, ErrCodeUsed }
	if expiry <= s.now().UnixMilli() { return nil, ErrCodeExpired }
	if err := validatePairIssuer(ctx, tx, groupID, issuerID); err != nil { return nil, err }
	res := &PairInspectResult{Kind: "NEW_CONNECTION", ExpiresAtMs: expiry}
	target, err := pairMembership(ctx, tx, groupID)
	if err != nil { return nil, err }
	if caller == nil {
		if len(target) >= maxDevices { return nil, ErrGroupFull }
		return res, nil
	}
	var callerGroup string
	var revoked sql.NullInt64
	err = tx.QueryRowContext(ctx, `SELECT group_id, revoked_at_ms FROM sync_devices WHERE device_id = ?`, caller.DeviceID).Scan(&callerGroup, &revoked)
	if errors.Is(err, sql.ErrNoRows) || revoked.Valid { return nil, ErrDeviceRevoked }
	if err != nil { return nil, err }
	if callerGroup == groupID {
		res.Kind = "ALREADY_CONNECTED"
		return res, nil
	}
	local, err := pairMembership(ctx, tx, callerGroup)
	if err != nil { return nil, err }
	if len(local)+len(target) > maxDevices { return nil, ErrGroupFull }
	if len(local) > 1 {
		res.Kind = "MERGE_REQUIRED"
		res.Confirmation, err = pairConfirmation(ctx, tx, hash, caller.DeviceID, callerGroup, groupID)
		if err != nil { return nil, err }
	}
	return res, nil
}
