package store

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"strings"
)

var ErrInvalidPairAttempt = errors.New("invalid pairing attempt proof")
var ErrPairAttemptMismatch = errors.New("pairing attempt does not match original request")
var ErrPairAttemptExpired = errors.New("pairing attempt recovery expired")
var ErrPairAttemptChanged = errors.New("pairing attempt result changed")

type pairAttempt struct {
	hash string
	requestHash string
	aead cipher.AEAD
}

func newPairAttempt(proof, action string, caller *AuthenticatedDevice, fields ...string) (*pairAttempt, error) {
	if proof == "" { return nil, nil } // legacy client
	if len(proof) != 64 || strings.ToLower(proof) != proof { return nil, ErrInvalidPairAttempt }
	secret, err := hex.DecodeString(proof)
	if err != nil || len(secret) != 32 { return nil, ErrInvalidPairAttempt }
	// Distinct domains ensure the database lookup digest cannot decrypt the result.
	lookup := sha256.Sum256(append([]byte("ep-pair-attempt-lookup-v1:"), secret...))
	key := sha256.Sum256(append([]byte("ep-pair-attempt-seal-v1:"), secret...))
	callerID := ""
	if caller != nil { callerID = caller.DeviceID }
	payload, err := json.Marshal(append([]string{action, callerID}, fields...))
	if err != nil { return nil, err }
	request := sha256.Sum256(payload)
	block, err := aes.NewCipher(key[:])
	if err != nil { return nil, err }
	aead, err := cipher.NewGCM(block)
	if err != nil { return nil, err }
	return &pairAttempt{hash:hex.EncodeToString(lookup[:]),requestHash:hex.EncodeToString(request[:]),aead:aead}, nil
}

type rowQuerier interface {
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
}

func replayPairAttempt[T any](ctx context.Context, q rowQuerier, attempt *pairAttempt, now int64) (*T, error) {
	if attempt == nil {
		return nil, nil
	}
	var requestHash, deviceID, groupID string
	var expiry int64
	var sealed []byte
	err := q.QueryRowContext(ctx, `SELECT request_hash, sealed_result, result_device_id, result_group_id, expires_at_ms FROM pairing_attempts WHERE attempt_hash=?`, attempt.hash).Scan(&requestHash, &sealed, &deviceID, &groupID, &expiry)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if requestHash != attempt.requestHash {
		return nil, ErrPairAttemptMismatch
	}
	if now >= expiry {
		return nil, ErrPairAttemptExpired
	}
	var currentGroup string
	var revoked sql.NullInt64
	err = q.QueryRowContext(ctx, `SELECT group_id, revoked_at_ms FROM sync_devices WHERE device_id=?`, deviceID).Scan(&currentGroup, &revoked)
	if errors.Is(err, sql.ErrNoRows) || revoked.Valid {
		return nil, ErrDeviceRevoked
	}
	if err != nil {
		return nil, err
	}
	if currentGroup != groupID {
		return nil, ErrPairAttemptChanged
	}
	n := attempt.aead.NonceSize()
	if len(sealed) < n {
		return nil, ErrPairAttemptMismatch
	}
	data, err := attempt.aead.Open(nil, sealed[:n], sealed[n:], []byte(attempt.requestHash))
	if err != nil {
		return nil, ErrPairAttemptMismatch
	}
	var result T
	if err := json.Unmarshal(data, &result); err != nil {
		return nil, err
	}
	return &result, nil
}

// LookupCreatePairAttempt checks for an existing valid create replay without consuming rate-limit slots.
func (s *Store) LookupCreatePairAttempt(
	ctx context.Context,
	existing *AuthenticatedDevice,
	deviceName string,
	platform string,
	attemptProof string,
) (*CreatePairResult, error) {
	if attemptProof == "" {
		return nil, nil
	}
	attempt, err := newPairAttempt(attemptProof, "create", existing, deviceName, platform)
	if err != nil {
		return nil, err
	}
	return replayPairAttempt[CreatePairResult](ctx, s.readDB, attempt, s.now().UnixMilli())
}

// LookupClaimPairAttempt checks for an existing valid claim replay without consuming rate-limit slots.
func (s *Store) LookupClaimPairAttempt(
	ctx context.Context,
	existingCaller *AuthenticatedDevice,
	normalizedCode string,
	deviceName string,
	platform string,
	confirmation string,
	attemptProof string,
) (*ClaimPairResult, error) {
	if attemptProof == "" {
		return nil, nil
	}
	attempt, err := newPairAttempt(attemptProof, "claim", existingCaller, normalizedCode, deviceName, platform, confirmation)
	if err != nil {
		return nil, err
	}
	replay, err := replayPairAttempt[ClaimPairResult](ctx, s.readDB, attempt, s.now().UnixMilli())
	if replay != nil {
		replay.Replayed = true
	}
	return replay, err
}

func savePairAttempt(ctx context.Context, tx *sql.Tx, attempt *pairAttempt, now int64, deviceID, groupID string, result any) error {
	if attempt == nil { return nil }
	payload,err := json.Marshal(result)
	if err != nil { return err }
	nonce := make([]byte,attempt.aead.NonceSize())
	if _,err := io.ReadFull(rand.Reader,nonce); err != nil { return err }
	sealed := append(append([]byte{},nonce...),attempt.aead.Seal(nil,nonce,payload,[]byte(attempt.requestHash))...)
	_,err = tx.ExecContext(ctx,`INSERT INTO pairing_attempts (attempt_hash,request_hash,sealed_result,result_device_id,result_group_id,expires_at_ms) VALUES (?,?,?,?,?,?)`,
		attempt.hash,attempt.requestHash,sealed,deviceID,groupID,now+ticketRetentionMs)
	return err
}
