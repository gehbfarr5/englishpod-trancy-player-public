// Package api exposes the EP-SYNC-001 HTTP handlers, realtime SSE/long-poll endpoints,
// gzip compression, ETag short-circuiting, and middleware.
package api

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/auth"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/config"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/lessons"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/ratelimit"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/realtime"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/store"
)

const (
	gzipMinBytes       = 512
	sseHeartbeatPeriod = 25 * time.Second
)

var gzipWriterPool = sync.Pool{
	New: func() any {
		w, _ := gzip.NewWriterLevel(io.Discard, gzip.BestSpeed)
		return w
	},
}

// Server serves /healthz, /metrics, and /api/sync/v1/* endpoints.
type Server struct {
	cfg     config.Config
	store   *store.Store
	limiter *ratelimit.Limiter
	broker  *realtime.Broker
	now     func() time.Time
	logger  *log.Logger
	handler http.Handler

	startedAt     time.Time
	totalRequests atomic.Int64
	notModified   atomic.Int64
	gzipResponses atomic.Int64
}

type errorDetail struct {
	Code          string `json:"code"`
	Message       string `json:"message"`
	RetryAfterSec int    `json:"retryAfterSec,omitempty"`
}

type errorEnvelope struct {
	ServerTimeMs int64       `json:"serverTimeMs"`
	Error        errorDetail `json:"error"`
}

// NewServer constructs the HTTP router wrapped with CORS and metrics middleware.
func NewServer(cfg config.Config, st *store.Store, lim *ratelimit.Limiter, now func() time.Time, logger *log.Logger) *Server {
	if now == nil {
		now = time.Now
	}
	if logger == nil {
		logger = log.Default()
	}
	if cfg.MaxBodyBytes <= 0 {
		cfg.MaxBodyBytes = config.DefaultMaxBodyBytes
	}
	if cfg.MaxLongPoll <= 0 {
		cfg.MaxLongPoll = config.DefaultMaxLongPollSeconds * time.Second
	}

	s := &Server{
		cfg:       cfg,
		store:     st,
		limiter:   lim,
		broker:    realtime.NewBroker(now),
		now:       now,
		logger:    logger,
		startedAt: now(),
	}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", s.handleHealth)
	mux.HandleFunc("GET /api/sync/v1/healthz", s.handleHealth)
	mux.HandleFunc("GET /metrics", s.handleMetrics)
	mux.HandleFunc("POST /api/sync/v1/pair/create", s.handlePairCreate)
	mux.HandleFunc("GET /api/sync/v1/pair/status", s.handlePairStatus)
	mux.HandleFunc("POST /api/sync/v1/pair/inspect", s.handlePairInspect)
	mux.HandleFunc("POST /api/sync/v1/pair/claim", s.handlePairClaim)
	mux.HandleFunc("POST /api/sync/v1/sync", s.handleBidirectionalSync)
	mux.HandleFunc("POST /api/sync/v1/sync/push", s.handleSyncPush)
	mux.HandleFunc("GET /api/sync/v1/sync/pull", s.handleSyncPull)
	mux.HandleFunc("GET /api/sync/v1/events", s.handleEventsSSE)
	mux.HandleFunc("POST /api/sync/v1/handoff", s.handleSetHandoff)
	mux.HandleFunc("GET /api/sync/v1/handoff", s.handleGetHandoff)
	mux.HandleFunc("GET /api/sync/v1/devices", s.handleListDevices)
	mux.HandleFunc("PATCH /api/sync/v1/devices/me", s.handleRenameDevice)
	mux.HandleFunc("DELETE /api/sync/v1/devices/{deviceId}", s.handleRevokeDevice)

	s.handler = s.withCORS(mux)
	return s
}

// Broker exposes the realtime event broker for maintenance eviction and tests.
func (s *Server) Broker() *realtime.Broker {
	return s.broker
}

// ServeHTTP dispatches incoming HTTP requests.
func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.totalRequests.Add(1)
	s.handler.ServeHTTP(w, r)
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	if err := s.store.Ping(r.Context()); err != nil {
		s.writeError(w, r, http.StatusServiceUnavailable, "DB_UNAVAILABLE", "database ping failed", 0)
		return
	}
	s.writeJSON(w, r, http.StatusOK, map[string]any{
		"ok":           true,
		"version":      "2.0",
		"serverTimeMs": s.now().UnixMilli(),
	})
}

func (s *Server) handleMetrics(w http.ResponseWriter, r *http.Request) {
	if !isLoopbackRequest(r) {
		s.writeError(w, r, http.StatusForbidden, "FORBIDDEN", "metrics endpoint is restricted to loopback", 0)
		return
	}
	s.writeJSON(w, r, http.StatusOK, map[string]any{
		"serverTimeMs":  s.now().UnixMilli(),
		"uptimeSeconds": int64(s.now().Sub(s.startedAt).Seconds()),
		"totalRequests": s.totalRequests.Load(),
		"notModified":   s.notModified.Load(),
		"gzipResponses": s.gzipResponses.Load(),
		"store":         s.store.Stats(),
		"realtime":      s.broker.Stats(),
	})
}

func isLoopbackRequest(r *http.Request) bool {
	host := strings.TrimSpace(r.RemoteAddr)
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	ip := net.ParseIP(host)
	if ip == nil || !ip.IsLoopback() {
		return false
	}
	if xri := strings.TrimSpace(r.Header.Get("X-Real-IP")); xri != "" {
		if fwd := net.ParseIP(xri); fwd == nil || !fwd.IsLoopback() {
			return false
		}
	}
	if xff := strings.TrimSpace(r.Header.Get("X-Forwarded-For")); xff != "" {
		for _, part := range strings.Split(xff, ",") {
			if fwd := net.ParseIP(strings.TrimSpace(part)); fwd == nil || !fwd.IsLoopback() {
				return false
			}
		}
	}
	return true
}

func (s *Server) handlePairCreate(w http.ResponseWriter, r *http.Request) {
	body, ok := s.readBodyLimited(w, r)
	if !ok {
		return
	}
	subject := s.resolveRateSubject(r, body)

	var existing *store.AuthenticatedDevice
	if rawAuth := strings.TrimSpace(r.Header.Get("Authorization")); rawAuth != "" {
		dev, ok := s.authenticateHeader(w, r, rawAuth)
		if !ok {
			return
		}
		existing = dev
	}

	var req struct {
		DeviceName string `json:"deviceName"`
		Platform   string `json:"platform"`
		AttemptKey string `json:"attemptKey"`
	}
	if len(strings.TrimSpace(string(body))) > 0 {
		if err := json.Unmarshal(body, &req); err != nil {
			s.writeError(w, r, http.StatusBadRequest, "INVALID_JSON", "malformed JSON request body", 0)
			return
		}
	}
	if existing == nil && !auth.IsValidPlatform(req.Platform) {
		s.writeError(w, r, http.StatusBadRequest, "INVALID_PLATFORM", "unsupported or missing device platform", 0)
		return
	}

	platform := req.Platform
	if existing != nil && platform == "" {
		platform = existing.Platform
	}

	// Check legitimate idempotent attemptKey replay BEFORE consuming AllowCreate budget.
	if req.AttemptKey != "" {
		if replay, err := s.store.LookupCreatePairAttempt(r.Context(), existing, req.DeviceName, platform, req.AttemptKey); err == nil && replay != nil {
			s.writeJSON(w, r, http.StatusOK, struct {
				ServerTimeMs int64 `json:"serverTimeMs"`
				*store.CreatePairResult
			}{
				ServerTimeMs:     s.now().UnixMilli(),
				CreatePairResult: replay,
			})
			return
		}
	}

	if allowed, retry := s.limiter.AllowCreate(subject); !allowed {
		s.writeRateLimited(w, r, retry)
		return
	}

	res, err := s.store.CreatePairingTicket(r.Context(), existing, req.DeviceName, platform, s.cfg.PairTTL, req.AttemptKey)
	if err != nil {
		s.writeStoreError(w, r, err)
		return
	}

	s.writeJSON(w, r, http.StatusOK, struct {
		ServerTimeMs int64 `json:"serverTimeMs"`
		*store.CreatePairResult
	}{
		ServerTimeMs:     s.now().UnixMilli(),
		CreatePairResult: res,
	})
}

func (s *Server) handlePairStatus(w http.ResponseWriter, r *http.Request) {
	dev, ok := s.authenticateRequest(w, r)
	if !ok {
		return
	}
	if allowed, retry := s.limiter.AllowPairStatus(dev.DeviceID); !allowed {
		s.writeRateLimited(w, r, retry)
		return
	}

	code, err := auth.NormalizePairingCode(r.URL.Query().Get("code"))
	if err != nil {
		s.writeError(w, r, http.StatusBadRequest, "INVALID_CODE", "invalid pairing code format", 0)
		return
	}

	waitDur, ok := s.parseWaitQuery(w, r)
	if !ok {
		return
	}

	res, err := s.store.GetPairingStatus(r.Context(), dev, code)
	if err != nil {
		s.writeStoreError(w, r, err)
		return
	}

	// Optional long-poll: hold request until pairing code is consumed, expires, or wait elapses.
	if waitDur > 0 && res.Status == "pending" {
		s.extendWriteDeadline(w, waitDur+10*time.Second)
		ch, unsub := s.broker.Subscribe(dev.GroupID, dev.DeviceID)
		defer unsub()

		// Re-check after subscribing to close the subscribe/publish race window.
		if res2, err2 := s.store.GetPairingStatus(r.Context(), dev, code); err2 == nil {
			res = res2
		}
		if res.Status == "pending" {
			timer := time.NewTimer(waitDur)
			defer timer.Stop()

		waitLoop:
			for {
				select {
				case <-r.Context().Done():
					return
				case <-timer.C:
					break waitLoop
				case ev := <-ch:
					if ev.Type == "pair_consumed" && (ev.Code == "" || ev.Code == code) {
						if res2, err2 := s.store.GetPairingStatus(r.Context(), dev, code); err2 == nil {
							res = res2
						}
						break waitLoop
					}
				}
			}
		}
	}

	s.writeJSON(w, r, http.StatusOK, struct {
		ServerTimeMs int64 `json:"serverTimeMs"`
		*store.PairingStatusResult
	}{
		ServerTimeMs:        s.now().UnixMilli(),
		PairingStatusResult: res,
	})
}

func (s *Server) handlePairClaim(w http.ResponseWriter, r *http.Request) {
	body, ok := s.readBodyLimited(w, r)
	if !ok {
		return
	}
	subject := s.resolveRateSubject(r, body)

	var req struct {
		Code         string `json:"code"`
		Confirmation string `json:"confirmation"`
		AttemptKey   string `json:"attemptKey"`
		DeviceName   string `json:"deviceName"`
		Platform     string `json:"platform"`
	}
	if err := json.Unmarshal(body, &req); err != nil {
		if allowed, retry := s.limiter.AllowClaim(subject); !allowed {
			s.writeRateLimited(w, r, retry)
			return
		}
		s.limiter.RecordClaimFailure(subject)
		s.writeError(w, r, http.StatusBadRequest, "INVALID_JSON", "malformed JSON request body", 0)
		return
	}

	code, err := auth.NormalizePairingCode(req.Code)
	if err != nil {
		if allowed, retry := s.limiter.AllowClaim(subject); !allowed {
			s.writeRateLimited(w, r, retry)
			return
		}
		s.limiter.RecordClaimFailure(subject)
		s.writeError(w, r, http.StatusBadRequest, "INVALID_CODE", "invalid pairing code format", 0)
		return
	}
	if !auth.IsValidPlatform(req.Platform) {
		if allowed, retry := s.limiter.AllowClaim(subject); !allowed {
			s.writeRateLimited(w, r, retry)
			return
		}
		s.writeError(w, r, http.StatusBadRequest, "INVALID_PLATFORM", "unsupported or missing device platform", 0)
		return
	}

	existingCaller, ok := s.optionalPairCaller(w, r)
	if !ok {
		return
	}

	// Check legitimate idempotent attemptKey replay BEFORE consuming AllowClaim budget.
	if req.AttemptKey != "" {
		if replay, err := s.store.LookupClaimPairAttempt(r.Context(), existingCaller, code, req.DeviceName, req.Platform, req.Confirmation, req.AttemptKey); err == nil && replay != nil {
			s.writeJSON(w, r, http.StatusOK, struct {
				ServerTimeMs int64 `json:"serverTimeMs"`
				*store.ClaimPairResult
			}{
				ServerTimeMs:    s.now().UnixMilli(),
				ClaimPairResult: replay,
			})
			return
		}
	}

	if allowed, retry := s.limiter.AllowClaim(subject); !allowed {
		s.writeRateLimited(w, r, retry)
		return
	}

	res, err := s.store.ClaimPairingTicket(r.Context(), existingCaller, code, req.DeviceName, req.Platform, s.cfg.MaxDevicesPerGroup, req.Confirmation, req.AttemptKey)
	if err != nil {
		// Only genuine code-guessing/oracle errors count toward the 15-minute cooldown.
		if isClaimOracleError(err) {
			s.limiter.RecordClaimFailure(subject)
		}
		s.writeStoreError(w, r, err)
		return
	}

	s.limiter.RecordClaimSuccess(subject)

	// Notify waiting listeners only on the original committed claim.
	if !res.Replayed {
		s.broker.Publish(res.GroupID, realtime.Event{
			Type:           "pair_consumed",
			ServerSeq:      res.ServerSeq,
			SourceDeviceID: res.DeviceID,
			Code:           code,
			Payload: map[string]any{
				"deviceId": res.DeviceID,
				"merged":   res.Merged,
			},
		})
		s.broker.Publish(res.GroupID, realtime.Event{
			Type:           "devices_changed",
			DevicesRev:     res.DevicesRev,
			SourceDeviceID: res.DeviceID,
			Payload:        map[string]any{"action": "joined", "deviceId": res.DeviceID},
		})
		if res.Merged {
			s.broker.Publish(res.GroupID, realtime.Event{
				Type:           "progress_updated",
				ServerSeq:      res.ServerSeq,
				SourceDeviceID: res.DeviceID,
			})
			if existingCaller != nil && existingCaller.GroupID != res.GroupID {
				s.broker.Publish(existingCaller.GroupID, realtime.Event{
					Type: "group_changed", SourceDeviceID: res.DeviceID,
					Payload: map[string]any{"groupId": res.GroupID},
				})
			}
		}
	}

	s.writeJSON(w, r, http.StatusOK, struct {
		ServerTimeMs int64 `json:"serverTimeMs"`
		*store.ClaimPairResult
	}{
		ServerTimeMs:    s.now().UnixMilli(),
		ClaimPairResult: res,
	})
}

// handleBidirectionalSync executes an atomic push+pull in one HTTP round-trip.
func (s *Server) handleBidirectionalSync(w http.ResponseWriter, r *http.Request) {
	body, ok := s.readBodyLimited(w, r)
	if !ok {
		return
	}
	dev, ok := s.authenticateRequest(w, r)
	if !ok {
		return
	}
	if allowed, retry := s.limiter.AllowSync(dev.DeviceID); !allowed {
		s.writeRateLimited(w, r, retry)
		return
	}

	var req store.SyncRequest
	if len(strings.TrimSpace(string(body))) > 0 {
		if err := json.Unmarshal(body, &req); err != nil {
			s.writeError(w, r, http.StatusBadRequest, "INVALID_JSON", "malformed JSON request body", 0)
			return
		}
	}

	res, err := s.store.Sync(r.Context(), dev, req)
	if err != nil {
		s.writeStoreError(w, r, err)
		return
	}

	if (res.Mutated && len(res.AcceptedLessons) > 0) || res.LastOpenedChanged {
		s.broker.Publish(dev.GroupID, realtime.Event{
			Type:           "progress_updated",
			ServerSeq:      res.ServerSeq,
			DevicesRev:     res.DevicesRev,
			SourceDeviceID: dev.DeviceID,
			Payload: map[string]any{
				"acceptedLessons": res.AcceptedLessons,
				"lastOpened":      res.LastOpened,
			},
		})
	}

	w.Header().Set("ETag", buildSyncETag(res.GroupID, res.ServerSeq, res.DevicesRev))
	s.writeJSON(w, r, http.StatusOK, struct {
		ServerTimeMs int64 `json:"serverTimeMs"`
		*store.SyncResult
	}{
		ServerTimeMs: s.now().UnixMilli(),
		SyncResult:   res,
	})
}

func (s *Server) handleSyncPush(w http.ResponseWriter, r *http.Request) {
	body, ok := s.readBodyLimited(w, r)
	if !ok {
		return
	}
	dev, ok := s.authenticateRequest(w, r)
	if !ok {
		return
	}
	if allowed, retry := s.limiter.AllowSync(dev.DeviceID); !allowed {
		s.writeRateLimited(w, r, retry)
		return
	}

	var req store.PushRequest
	if err := json.Unmarshal(body, &req); err != nil {
		s.writeError(w, r, http.StatusBadRequest, "INVALID_JSON", "malformed JSON request body", 0)
		return
	}

	res, err := s.store.Push(r.Context(), dev, req)
	if err != nil {
		s.writeStoreError(w, r, err)
		return
	}

	if (res.Mutated && len(res.AcceptedLessons) > 0) || res.LastOpenedChanged {
		s.broker.Publish(dev.GroupID, realtime.Event{
			Type:           "progress_updated",
			ServerSeq:      res.ServerSeq,
			DevicesRev:     res.DevicesRev,
			SourceDeviceID: dev.DeviceID,
			Payload: map[string]any{
				"acceptedLessons": res.AcceptedLessons,
				"lastOpened":      res.LastOpened,
			},
		})
	}

	s.writeJSON(w, r, http.StatusOK, struct {
		ServerTimeMs int64 `json:"serverTimeMs"`
		*store.PushResult
	}{
		ServerTimeMs: s.now().UnixMilli(),
		PushResult:   res,
	})
}

func (s *Server) handleSyncPull(w http.ResponseWriter, r *http.Request) {
	dev, ok := s.authenticateRequest(w, r)
	if !ok {
		return
	}
	if allowed, retry := s.limiter.AllowSync(dev.DeviceID); !allowed {
		s.writeRateLimited(w, r, retry)
		return
	}

	var sinceSeq int64
	if raw := strings.TrimSpace(r.URL.Query().Get("since_seq")); raw != "" {
		v, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || v < 0 {
			s.writeError(w, r, http.StatusBadRequest, "INVALID_QUERY", "since_seq must be a non-negative integer", 0)
			return
		}
		sinceSeq = v
	}

	limit := 0
	if raw := strings.TrimSpace(r.URL.Query().Get("limit")); raw != "" {
		v, err := strconv.Atoi(raw)
		if err != nil || v <= 0 {
			s.writeError(w, r, http.StatusBadRequest, "INVALID_QUERY", "limit must be a positive integer", 0)
			return
		}
		limit = v
	}

	waitDur, ok := s.parseWaitQuery(w, r)
	if !ok {
		return
	}
	var sinceDevicesRev int64
	hasDevicesRev := false
	if raw := strings.TrimSpace(r.URL.Query().Get("since_devices_rev")); raw != "" {
		var parseErr error
		sinceDevicesRev, parseErr = strconv.ParseInt(raw, 10, 64)
		if parseErr != nil || sinceDevicesRev < 0 {
			s.writeError(w, r, http.StatusBadRequest, "INVALID_QUERY", "since_devices_rev must be a non-negative integer", 0)
			return
		}
		hasDevicesRev = true
	}

	res, err := s.store.PullWithOptions(r.Context(), dev, sinceSeq, limit)
	if err != nil {
		s.writeStoreError(w, r, err)
		return
	}

	// New clients can wait for membership changes as well as progress. The
	// revision parameter is optional, preserving existing clients' requests.
	sinceGroupID := strings.TrimSpace(r.URL.Query().Get("since_group_id"))
	upToDate := func() bool {
		return sinceSeq >= res.ServerSeq && (!hasDevicesRev || sinceDevicesRev == res.DevicesRev) && (sinceGroupID == "" || sinceGroupID == res.GroupID)
	}
	if waitDur > 0 && upToDate() {
		s.extendWriteDeadline(w, waitDur+10*time.Second)
		ch, unsub := s.broker.Subscribe(dev.GroupID, dev.DeviceID)
		defer unsub()

		res, err = s.store.PullWithOptions(r.Context(), dev, sinceSeq, limit)
		if err != nil {
			s.writeStoreError(w, r, err)
			return
		}
		if upToDate() {
			timer := time.NewTimer(waitDur)
			defer timer.Stop()

		waitLoop:
			for {
				select {
				case <-r.Context().Done():
					return
				case <-timer.C:
					break waitLoop
				case ev := <-ch:
					if (ev.Type == "progress_updated" && ev.ServerSeq > sinceSeq) || ev.Type == "devices_changed" || ev.Type == "pair_consumed" || ev.Type == "group_changed" {
						break waitLoop
					}
				}
			}
			dev, ok = s.authenticateRequest(w, r)
			if !ok {
				return
			}
			res, err = s.store.PullWithOptions(r.Context(), dev, sinceSeq, limit)
			if err != nil {
				s.writeStoreError(w, r, err)
				return
			}
		}
	}

	etag := buildSyncETag(res.GroupID, res.ServerSeq, res.DevicesRev)
	w.Header().Set("ETag", etag)
	if sinceSeq >= res.ServerSeq && strings.TrimSpace(r.Header.Get("If-None-Match")) == etag {
		s.notModified.Add(1)
		w.Header().Set("Cache-Control", "no-cache")
		w.WriteHeader(http.StatusNotModified)
		return
	}

	s.writeJSON(w, r, http.StatusOK, struct {
		ServerTimeMs int64 `json:"serverTimeMs"`
		*store.PullResult
	}{
		ServerTimeMs: s.now().UnixMilli(),
		PullResult:   res,
	})
}

// handleEventsSSE streams real-time group events (progress, pairing, devices, handoff) via SSE.
func (s *Server) handleEventsSSE(w http.ResponseWriter, r *http.Request) {
	dev, ok := s.authenticateRequest(w, r)
	if !ok {
		return
	}
	flusher, ok := w.(http.Flusher)
	if !ok {
		s.writeError(w, r, http.StatusInternalServerError, "STREAMING_UNSUPPORTED", "streaming unsupported", 0)
		return
	}

	bearerToken, _ := parseBearerToken(r.Header.Get("Authorization"))

	// Disable per-request write deadline for long-lived SSE connections.
	s.extendWriteDeadline(w, 0)

	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache, no-transform")
	w.Header().Set("Connection", "keep-alive")
	w.Header().Set("X-Accel-Buffering", "no")
	w.WriteHeader(http.StatusOK)

	ch, done, unsub := s.broker.SubscribeWithDone(dev.GroupID, dev.DeviceID)
	defer unsub()

	// Re-verify device validity after subscribing to close the subscribe/revoke race window.
	if !s.isDeviceStillValid(r.Context(), bearerToken) {
		return
	}

	// Send immediate connected handshake with current serverTimeMs.
	hello, _ := json.Marshal(map[string]any{
		"type":         "connected",
		"groupId":      dev.GroupID,
		"deviceId":     dev.DeviceID,
		"serverTimeMs": s.now().UnixMilli(),
	})
	_, _ = fmt.Fprintf(w, "event: connected\ndata: %s\n\n", hello)
	flusher.Flush()

	heartbeat := time.NewTicker(sseHeartbeatPeriod)
	defer heartbeat.Stop()

	for {
		select {
		case <-r.Context().Done():
			return
		case <-done:
			return
		case <-heartbeat.C:
			if !s.isDeviceStillValid(r.Context(), bearerToken) {
				return
			}
			if _, err := fmt.Fprintf(w, ": ping %d\n\n", s.now().UnixMilli()); err != nil {
				return
			}
			flusher.Flush()
		case ev, ok := <-ch:
			if !ok {
				return
			}
			if !s.isDeviceStillValid(r.Context(), bearerToken) {
				return
			}
			data, err := json.Marshal(ev)
			if err != nil {
				continue
			}
			if _, err := fmt.Fprintf(w, "event: %s\ndata: %s\n\n", ev.Type, data); err != nil {
				return
			}
			flusher.Flush()
		}
	}
}

func (s *Server) isDeviceStillValid(ctx context.Context, bearerToken string) bool {
	if bearerToken == "" {
		return false
	}
	_, err := s.store.AuthenticateDevice(ctx, bearerToken)
	return err == nil
}

// handleSetHandoff updates the group's live active playback anchor for cross-device continuation.
func (s *Server) handleSetHandoff(w http.ResponseWriter, r *http.Request) {
	body, ok := s.readBodyLimited(w, r)
	if !ok {
		return
	}
	dev, ok := s.authenticateRequest(w, r)
	if !ok {
		return
	}
	if allowed, retry := s.limiter.AllowSync(dev.DeviceID); !allowed {
		s.writeRateLimited(w, r, retry)
		return
	}

	var req struct {
		LessonID   string `json:"lessonId"`
		Track      string `json:"track"` // pb | dg
		PositionMs int64  `json:"positionMs"`
		IsPlaying  bool   `json:"isPlaying"`
	}
	if err := json.Unmarshal(body, &req); err != nil {
		s.writeError(w, r, http.StatusBadRequest, "INVALID_JSON", "malformed JSON request body", 0)
		return
	}
	if !lessons.IsValid(req.LessonID) {
		s.writeError(w, r, http.StatusBadRequest, "INVALID_LESSON_ID", "lessonId is outside the canonical 335-lesson catalog", 0)
		return
	}
	if req.Track != "pb" && req.Track != "dg" {
		s.writeError(w, r, http.StatusBadRequest, "INVALID_TRACK", "track must be pb or dg", 0)
		return
	}
	if req.PositionMs < 0 || req.PositionMs > store.MaxTrackDurationMs {
		s.writeError(w, r, http.StatusBadRequest, "INVALID_POSITION", "positionMs out of valid range", 0)
		return
	}

	state := realtime.HandoffState{
		DeviceID:   dev.DeviceID,
		DeviceName: dev.DeviceName,
		Platform:   dev.Platform,
		LessonID:   req.LessonID,
		Track:      req.Track,
		PositionMs: req.PositionMs,
		IsPlaying:  req.IsPlaying,
	}
	s.broker.SetHandoff(dev.GroupID, state)

	s.writeJSON(w, r, http.StatusOK, map[string]any{
		"serverTimeMs": s.now().UnixMilli(),
		"handoff":      s.broker.GetHandoff(dev.GroupID),
	})
}

// handleGetHandoff returns the group's latest active playback handoff state (if unexpired).
func (s *Server) handleGetHandoff(w http.ResponseWriter, r *http.Request) {
	dev, ok := s.authenticateRequest(w, r)
	if !ok {
		return
	}
	if allowed, retry := s.limiter.AllowSync(dev.DeviceID); !allowed {
		s.writeRateLimited(w, r, retry)
		return
	}

	s.writeJSON(w, r, http.StatusOK, map[string]any{
		"serverTimeMs": s.now().UnixMilli(),
		"handoff":      s.broker.GetHandoff(dev.GroupID),
	})
}

func (s *Server) handleListDevices(w http.ResponseWriter, r *http.Request) {
	dev, ok := s.authenticateRequest(w, r)
	if !ok {
		return
	}
	if allowed, retry := s.limiter.AllowDeviceOp(dev.DeviceID); !allowed {
		s.writeRateLimited(w, r, retry)
		return
	}

	devices, devicesRev, err := s.store.ListDevicesWithRev(r.Context(), dev)
	if err != nil {
		s.writeStoreError(w, r, err)
		return
	}

	s.writeJSON(w, r, http.StatusOK, map[string]any{
		"serverTimeMs": s.now().UnixMilli(),
		"devicesRev":   devicesRev,
		"devices":      devices,
	})
}

func (s *Server) handleRenameDevice(w http.ResponseWriter, r *http.Request) {
	body, ok := s.readBodyLimited(w, r)
	if !ok {
		return
	}
	dev, ok := s.authenticateRequest(w, r)
	if !ok {
		return
	}
	if allowed, retry := s.limiter.AllowDeviceOp(dev.DeviceID); !allowed {
		s.writeRateLimited(w, r, retry)
		return
	}

	var req struct {
		DeviceName string `json:"deviceName"`
	}
	if err := json.Unmarshal(body, &req); err != nil {
		s.writeError(w, r, http.StatusBadRequest, "INVALID_JSON", "malformed JSON request body", 0)
		return
	}

	updated, err := s.store.RenameDevice(r.Context(), dev, req.DeviceName)
	if err != nil {
		s.writeStoreError(w, r, err)
		return
	}

	s.broker.Publish(dev.GroupID, realtime.Event{
		Type:           "devices_changed",
		SourceDeviceID: dev.DeviceID,
		Payload: map[string]any{
			"action":   "renamed",
			"deviceId": dev.DeviceID,
		},
	})

	s.writeJSON(w, r, http.StatusOK, map[string]any{
		"serverTimeMs": s.now().UnixMilli(),
		"device":       updated,
	})
}

func (s *Server) handleRevokeDevice(w http.ResponseWriter, r *http.Request) {
	dev, ok := s.authenticateRequest(w, r)
	if !ok {
		return
	}
	if allowed, retry := s.limiter.AllowDeviceOp(dev.DeviceID); !allowed {
		s.writeRateLimited(w, r, retry)
		return
	}

	targetID := strings.TrimSpace(r.PathValue("deviceId"))
	if targetID == "" {
		s.writeError(w, r, http.StatusBadRequest, "INVALID_DEVICE_ID", "missing deviceId path parameter", 0)
		return
	}
	if targetID == "me" {
		targetID = dev.DeviceID
	}

	if err := s.store.RevokeDevice(r.Context(), dev, targetID); err != nil {
		s.writeStoreError(w, r, err)
		return
	}

	s.broker.DisconnectDevice(dev.GroupID, targetID)
	s.broker.ClearHandoffIfDevice(dev.GroupID, targetID)

	s.broker.Publish(dev.GroupID, realtime.Event{
		Type:           "devices_changed",
		SourceDeviceID: dev.DeviceID,
		Payload: map[string]any{
			"action":          "revoked",
			"revokedDeviceId": targetID,
		},
	})

	s.writeJSON(w, r, http.StatusOK, map[string]any{
		"serverTimeMs":    s.now().UnixMilli(),
		"revokedDeviceId": targetID,
	})
}

// --- Helpers ---

func (s *Server) parseWaitQuery(w http.ResponseWriter, r *http.Request) (time.Duration, bool) {
	raw := strings.TrimSpace(r.URL.Query().Get("wait"))
	if raw == "" {
		return 0, true
	}
	sec, err := strconv.Atoi(raw)
	if err != nil || sec < 0 {
		s.writeError(w, r, http.StatusBadRequest, "INVALID_QUERY", "wait must be a non-negative integer (seconds)", 0)
		return 0, false
	}
	d := time.Duration(sec) * time.Second
	if d > s.cfg.MaxLongPoll {
		d = s.cfg.MaxLongPoll
	}
	return d, true
}

func (s *Server) extendWriteDeadline(w http.ResponseWriter, extra time.Duration) {
	rc := http.NewResponseController(w)
	if extra <= 0 {
		_ = rc.SetWriteDeadline(time.Time{})
		return
	}
	_ = rc.SetWriteDeadline(time.Now().Add(extra))
}

func buildSyncETag(groupID string, serverSeq, devicesRev int64) string {
	return fmt.Sprintf(`"g-%s-s-%d-d-%d"`, groupID, serverSeq, devicesRev)
}

func (s *Server) readBodyLimited(w http.ResponseWriter, r *http.Request) ([]byte, bool) {
	if r.Body == nil {
		return nil, true
	}
	r.Body = http.MaxBytesReader(w, r.Body, s.cfg.MaxBodyBytes)

	var reader io.Reader = r.Body
	if strings.EqualFold(strings.TrimSpace(r.Header.Get("Content-Encoding")), "gzip") {
		gz, err := gzip.NewReader(r.Body)
		if err != nil {
			s.writeError(w, r, http.StatusBadRequest, "INVALID_GZIP", "failed to decode gzip request body", 0)
			return nil, false
		}
		defer func() { _ = gz.Close() }()
		// Cap decompressed size to MaxBodyBytes + 1 to defend against zip bombs.
		reader = io.LimitReader(gz, s.cfg.MaxBodyBytes+1)
	}

	body, err := io.ReadAll(reader)
	if err != nil {
		var maxErr *http.MaxBytesError
		if errors.As(err, &maxErr) {
			s.writeError(w, r, http.StatusRequestEntityTooLarge, "PAYLOAD_TOO_LARGE",
				fmt.Sprintf("request body exceeds %d KB limit", s.cfg.MaxBodyBytes/1024), 0)
			return nil, false
		}
		s.writeError(w, r, http.StatusBadRequest, "READ_BODY_ERROR", "failed to read request body", 0)
		return nil, false
	}
	if int64(len(body)) > s.cfg.MaxBodyBytes {
		s.writeError(w, r, http.StatusRequestEntityTooLarge, "PAYLOAD_TOO_LARGE",
			fmt.Sprintf("request body exceeds %d KB limit", s.cfg.MaxBodyBytes/1024), 0)
		return nil, false
	}
	return body, true
}

func (s *Server) resolveRateSubject(r *http.Request, body []byte) string {
	if subject, ok := auth.VerifyGatewayRequest(
		s.cfg.GatewaySecret,
		s.now(),
		r.Method,
		r.URL.RequestURI(),
		r.Header,
		body,
	); ok {
		return "gw:" + subject
	}
	return "ip:" + auth.ExtractClientIP(r, s.cfg.TrustedProxyCIDRs)
}

func (s *Server) authenticateRequest(w http.ResponseWriter, r *http.Request) (*store.AuthenticatedDevice, bool) {
	return s.authenticateHeader(w, r, r.Header.Get("Authorization"))
}

func (s *Server) authenticateHeader(w http.ResponseWriter, r *http.Request, rawAuth string) (*store.AuthenticatedDevice, bool) {
	token, ok := parseBearerToken(rawAuth)
	if !ok {
		s.writeError(w, r, http.StatusUnauthorized, "UNAUTHORIZED", "missing or invalid Authorization bearer token", 0)
		return nil, false
	}
	dev, err := s.store.AuthenticateDevice(r.Context(), token)
	if err != nil {
		s.writeStoreError(w, r, err)
		return nil, false
	}
	return dev, true
}

func parseBearerToken(header string) (string, bool) {
	fields := strings.Fields(strings.TrimSpace(header))
	if len(fields) != 2 || !strings.EqualFold(fields[0], "Bearer") || fields[1] == "" {
		return "", false
	}
	return fields[1], true
}

func (s *Server) writeStoreError(w http.ResponseWriter, r *http.Request, err error) {
	switch {
	case errors.Is(err, store.ErrUnauthorized):
		s.writeError(w, r, http.StatusUnauthorized, "UNAUTHORIZED", "invalid device token", 0)
	case errors.Is(err, store.ErrDeviceRevoked):
		s.writeError(w, r, http.StatusUnauthorized, "DEVICE_REVOKED", "this device has been unlinked from the sync group", 0)
	case errors.Is(err, store.ErrCodeNotFound):
		s.writeError(w, r, http.StatusNotFound, "CODE_NOT_FOUND", "pairing code not found", 0)
	case errors.Is(err, store.ErrCodeUsed):
		s.writeError(w, r, http.StatusConflict, "CODE_USED", "pairing code has already been used", 0)
	case errors.Is(err, store.ErrInvalidPairAttempt):
		s.writeError(w, r, http.StatusBadRequest, "INVALID_PAIR_ATTEMPT", "invalid pairing attempt proof", 0)
	case errors.Is(err, store.ErrPairAttemptMismatch):
		s.writeError(w, r, http.StatusConflict, "PAIR_ATTEMPT_MISMATCH", "pairing attempt does not match original request", 0)
	case errors.Is(err, store.ErrPairAttemptExpired):
		s.writeError(w, r, http.StatusGone, "PAIR_ATTEMPT_EXPIRED", "pairing attempt recovery expired", 0)
	case errors.Is(err, store.ErrPairAttemptChanged):
		s.writeError(w, r, http.StatusConflict, "PAIR_ATTEMPT_CHANGED", "pairing membership changed", 0)
	case errors.Is(err, store.ErrMergeConfirmationRequired):
		s.writeError(w, r, http.StatusConflict, "MERGE_CONFIRMATION_REQUIRED", "inspect pairing code and confirm current device membership", 0)
	case errors.Is(err, store.ErrGroupFull):
		s.writeError(w, r, http.StatusConflict, "GROUP_FULL", "sync group has reached the maximum of 10 active devices", 0)
	case errors.Is(err, store.ErrCodeExpired):
		s.writeError(w, r, http.StatusGone, "CODE_EXPIRED", "pairing code has expired", 0)
	case errors.Is(err, store.ErrDeviceNotFound):
		s.writeError(w, r, http.StatusNotFound, "DEVICE_NOT_FOUND", "device not found in sync group", 0)
	case errors.Is(err, store.ErrInvalidLessonID):
		s.writeError(w, r, http.StatusBadRequest, "INVALID_LESSON_ID", "lessonId is outside the canonical 335-lesson catalog", 0)
	case errors.Is(err, store.ErrInvalidPosition):
		s.writeError(w, r, http.StatusBadRequest, "INVALID_POSITION", "track positionMs, durationMs, or segmentIndex out of valid range", 0)
	case errors.Is(err, store.ErrTooManyLessons):
		s.writeError(w, r, http.StatusBadRequest, "TOO_MANY_LESSONS", "push exceeds 335 lessons", 0)
	case errors.Is(err, store.ErrDuplicateLessonID):
		s.writeError(w, r, http.StatusBadRequest, "DUPLICATE_LESSON_ID", "duplicate lessonId in push payload", 0)
	default:
		s.logger.Printf("internal server error: %v", err)
		s.writeError(w, r, http.StatusInternalServerError, "INTERNAL_ERROR", "internal server error", 0)
	}
}

func (s *Server) writeRateLimited(w http.ResponseWriter, r *http.Request, retryAfterSec int) {
	if retryAfterSec <= 0 {
		retryAfterSec = 1
	}
	w.Header().Set("Retry-After", strconv.Itoa(retryAfterSec))
	s.writeError(w, r, http.StatusTooManyRequests, "RATE_LIMITED", "too many requests; please retry later", retryAfterSec)
}

func (s *Server) writeError(w http.ResponseWriter, r *http.Request, status int, code, message string, retryAfterSec int) {
	s.writeJSON(w, r, status, errorEnvelope{
		ServerTimeMs: s.now().UnixMilli(),
		Error: errorDetail{
			Code:          code,
			Message:       message,
			RetryAfterSec: retryAfterSec,
		},
	})
}

func (s *Server) writeJSON(w http.ResponseWriter, r *http.Request, status int, payload any) {
	var buf bytes.Buffer
	if err := json.NewEncoder(&buf).Encode(payload); err != nil {
		s.logger.Printf("encode response error: %v", err)
		return
	}
	raw := buf.Bytes()

	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	if w.Header().Get("Cache-Control") == "" {
		w.Header().Set("Cache-Control", "no-store")
	}

	if len(raw) >= gzipMinBytes && r != nil && strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
		w.Header().Set("Content-Encoding", "gzip")
		w.Header().Add("Vary", "Accept-Encoding")
		w.WriteHeader(status)

		gz := gzipWriterPool.Get().(*gzip.Writer)
		gz.Reset(w)
		_, _ = gz.Write(raw)
		_ = gz.Close()
		gz.Reset(io.Discard)
		gzipWriterPool.Put(gz)
		s.gzipResponses.Add(1)
		return
	}

	w.WriteHeader(status)
	if _, err := w.Write(raw); err != nil {
		s.logger.Printf("write response error: %v", err)
	}
}

func (s *Server) withCORS(next http.Handler) http.Handler {
	allowAll := false
	allowedSet := make(map[string]struct{}, len(s.cfg.CORSOrigins))
	for _, origin := range s.cfg.CORSOrigins {
		if origin == "*" {
			allowAll = true
		} else {
			allowedSet[origin] = struct{}{}
		}
	}

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		origin := r.Header.Get("Origin")
		if allowAll {
			w.Header().Set("Access-Control-Allow-Origin", "*")
		} else if origin != "" {
			if _, ok := allowedSet[origin]; ok {
				w.Header().Set("Access-Control-Allow-Origin", origin)
				w.Header().Add("Vary", "Origin")
			}
		}
		w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PATCH, DELETE, OPTIONS")
		w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type, Content-Encoding, If-None-Match, Cache-Control")
		w.Header().Set("Access-Control-Expose-Headers", "ETag, Retry-After")
		w.Header().Set("Access-Control-Max-Age", "86400")

		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}
