package api

import (
	"encoding/json"
	"net/http"
	"strings"

	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/auth"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/store"
)

func (s *Server) optionalPairCaller(w http.ResponseWriter, r *http.Request) (*store.AuthenticatedDevice, bool) {
	if strings.TrimSpace(r.Header.Get("Authorization")) == "" { return nil, true }
	return s.authenticateRequest(w, r)
}

func (s *Server) handlePairInspect(w http.ResponseWriter, r *http.Request) {
	body, ok := s.readBodyLimited(w, r)
	if !ok { return }
	subject := s.resolveRateSubject(r, body)
	if allowed, retry := s.limiter.AllowClaim(subject); !allowed { s.writeRateLimited(w, r, retry); return }
	var req struct { Code string `json:"code"` }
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
	caller, ok := s.optionalPairCaller(w, r)
	if !ok { return }
	res, err := s.store.InspectPairingTicket(r.Context(), caller, code, s.cfg.MaxDevicesPerGroup)
	if err != nil { s.limiter.RecordClaimFailure(subject); s.writeStoreError(w, r, err); return }
	// Do not reset failed claim counters on an inspect.
	s.writeJSON(w, r, http.StatusOK, struct {
		ServerTimeMs int64 `json:"serverTimeMs"`
		*store.PairInspectResult
	}{s.now().UnixMilli(), res})
}
