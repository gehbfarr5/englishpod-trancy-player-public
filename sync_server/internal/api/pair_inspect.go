package api

import (
	"encoding/json"
	"errors"
	"net/http"
	"strings"

	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/auth"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/store"
)

func isClaimOracleError(err error) bool {
	return errors.Is(err, store.ErrCodeNotFound) ||
		errors.Is(err, store.ErrCodeExpired) ||
		errors.Is(err, store.ErrCodeUsed)
}

func (s *Server) optionalPairCaller(w http.ResponseWriter, r *http.Request) (*store.AuthenticatedDevice, bool) {
	if strings.TrimSpace(r.Header.Get("Authorization")) == "" {
		return nil, true
	}
	return s.authenticateRequest(w, r)
}

func (s *Server) handlePairInspect(w http.ResponseWriter, r *http.Request) {
	body, ok := s.readBodyLimited(w, r)
	if !ok {
		return
	}
	subject := s.resolveRateSubject(r, body)

	caller, ok := s.optionalPairCaller(w, r)
	if !ok {
		return
	}

	// Authenticated callers receive slightly higher inspect headroom (10/min) while
	// unauthenticated callers share the strict 5/min claim budget to prevent code oracles.
	var allowed bool
	var retry int
	if caller != nil {
		allowed, retry = s.limiter.AllowAuthInspect(subject)
	} else {
		allowed, retry = s.limiter.AllowClaim(subject)
	}
	if !allowed {
		s.writeRateLimited(w, r, retry)
		return
	}

	var req struct {
		Code string `json:"code"`
	}
	if err := json.Unmarshal(body, &req); err != nil {
		s.limiter.RecordClaimFailure(subject)
		s.writeError(w, r, http.StatusBadRequest, "INVALID_JSON", "malformed JSON request body", 0)
		return
	}
	code, err := auth.NormalizePairingCode(req.Code)
	if err != nil {
		s.limiter.RecordClaimFailure(subject)
		s.writeError(w, r, http.StatusBadRequest, "INVALID_CODE", "invalid pairing code format", 0)
		return
	}

	res, err := s.store.InspectPairingTicket(r.Context(), caller, code, s.cfg.MaxDevicesPerGroup)
	if err != nil {
		// Only genuine code-guessing/oracle errors count toward the 15-minute cooldown.
		if isClaimOracleError(err) {
			s.limiter.RecordClaimFailure(subject)
		}
		s.writeStoreError(w, r, err)
		return
	}
	// Do not reset failed claim counters on an inspect.
	s.writeJSON(w, r, http.StatusOK, struct {
		ServerTimeMs int64 `json:"serverTimeMs"`
		*store.PairInspectResult
	}{s.now().UnixMilli(), res})
}
