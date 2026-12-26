package api

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/config"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/ratelimit"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/store"
)

func TestRevokeDisconnectsOpenSSEAndClearsHandoff(t *testing.T) {
	_, _, ts := newFileBackedTestServer(t)

	// Create A, claim B.
	rA, _ := http.Post(ts.URL+"/api/sync/v1/pair/create", "application/json",
		strings.NewReader(`{"deviceName":"iPhone","platform":"ios"}`))
	var devA struct {
		DeviceID    string `json:"deviceId"`
		DeviceToken string `json:"deviceToken"`
		Code        string `json:"code"`
	}
	_ = json.NewDecoder(rA.Body).Decode(&devA)
	_ = rA.Body.Close()

	rB, _ := http.Post(ts.URL+"/api/sync/v1/pair/claim", "application/json",
		strings.NewReader(fmt.Sprintf(`{"code":%q,"deviceName":"iPad","platform":"ipad"}`, devA.Code)))
	var devB struct {
		DeviceID    string `json:"deviceId"`
		DeviceToken string `json:"deviceToken"`
	}
	_ = json.NewDecoder(rB.Body).Decode(&devB)
	_ = rB.Body.Close()

	// Set handoff from B.
	hoReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/sync/v1/handoff",
		strings.NewReader(`{"lessonId":"0001","track":"pb","positionMs":55000,"isPlaying":true}`))
	hoReq.Header.Set("Authorization", "Bearer "+devB.DeviceToken)
	hoReq.Header.Set("Content-Type", "application/json")
	hoResp, err := http.DefaultClient.Do(hoReq)
	if err != nil || hoResp.StatusCode != http.StatusOK {
		t.Fatalf("set handoff failed: err=%v status=%v", err, hoResp)
	}
	_ = hoResp.Body.Close()

	// Open SSE stream for B.
	sseCtx, sseCancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer sseCancel()
	sseReq, _ := http.NewRequestWithContext(sseCtx, http.MethodGet, ts.URL+"/api/sync/v1/events", nil)
	sseReq.Header.Set("Authorization", "Bearer "+devB.DeviceToken)
	sseResp, err := http.DefaultClient.Do(sseReq)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = sseResp.Body.Close() }()

	scanner := bufio.NewScanner(sseResp.Body)
	gotConnected := false
	for scanner.Scan() {
		if strings.HasPrefix(scanner.Text(), "event: connected") {
			gotConnected = true
			break
		}
	}
	if !gotConnected {
		t.Fatal("B did not receive connected event")
	}

	sseEnded := make(chan struct{})
	go func() {
		for scanner.Scan() {
			if strings.HasPrefix(scanner.Text(), "event: progress_updated") || strings.HasPrefix(scanner.Text(), "event: devices_changed") {
				t.Errorf("revoked device B unexpectedly received event: %s", scanner.Text())
			}
		}
		close(sseEnded)
	}()

	// A revokes B.
	revReq, _ := http.NewRequest(http.MethodDelete, ts.URL+"/api/sync/v1/devices/"+devB.DeviceID, nil)
	revReq.Header.Set("Authorization", "Bearer "+devA.DeviceToken)
	revResp, err := http.DefaultClient.Do(revReq)
	if err != nil || revResp.StatusCode != http.StatusOK {
		t.Fatalf("revoke failed: err=%v status=%v", err, revResp)
	}
	_ = revResp.Body.Close()

	select {
	case <-sseEnded:
	case <-time.After(2 * time.Second):
		t.Fatal("revoked device B SSE stream was not disconnected")
	}

	// Handoff from B must be cleared.
	getHoReq, _ := http.NewRequest(http.MethodGet, ts.URL+"/api/sync/v1/handoff", nil)
	getHoReq.Header.Set("Authorization", "Bearer "+devA.DeviceToken)
	getHoResp, err := http.DefaultClient.Do(getHoReq)
	if err != nil || getHoResp.StatusCode != http.StatusOK {
		t.Fatalf("get handoff failed: err=%v", err)
	}
	var hoOut struct {
		Handoff any `json:"handoff"`
	}
	_ = json.NewDecoder(getHoResp.Body).Decode(&hoOut)
	_ = getHoResp.Body.Close()
	if hoOut.Handoff != nil {
		t.Fatalf("expected revoked device handoff cleared, got %+v", hoOut.Handoff)
	}
}

func TestDevicesRevPersistsAcrossRestartNoFalse304(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "persist.db")
	openSrv := func() (*Server, *store.Store) {
		st, err := store.Open(dbPath, time.Now)
		if err != nil {
			t.Fatal(err)
		}
		cfg := config.Config{
			CORSOrigins:        []string{"*"},
			MaxDevicesPerGroup: 10,
			PairTTL:            5 * time.Minute,
			MaxBodyBytes:       config.DefaultMaxBodyBytes,
		}
		return NewServer(cfg, st, ratelimit.New(time.Now), time.Now, nil), st
	}

	doReq := func(srv *Server, method, path, token, body, ifNoneMatch string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		req.RemoteAddr = "203.0.113.50:1234"
		if body != "" {
			req.Header.Set("Content-Type", "application/json")
		}
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		if ifNoneMatch != "" {
			req.Header.Set("If-None-Match", ifNoneMatch)
		}
		rec := httptest.NewRecorder()
		srv.ServeHTTP(rec, req)
		return rec
	}

	srv1, st1 := openSrv()
	createRec := doReq(srv1, http.MethodPost, "/api/sync/v1/pair/create", "", `{"deviceName":"Mac","platform":"web"}`, "")
	created := decodeMap(t, createRec)
	token := created["deviceToken"].(string)

	pull1 := doReq(srv1, http.MethodGet, "/api/sync/v1/sync/pull?since_seq=0", token, "", "")
	etag1 := pull1.Header().Get("ETag")
	if etag1 == "" {
		t.Fatal("missing initial ETag")
	}
	_ = st1.Close()

	// Restart server on same SQLite file, rename cold, then pull with old ETag -> must NOT get 304.
	srv2, st2 := openSrv()
	defer func() { _ = st2.Close() }()

	renRec := doReq(srv2, http.MethodPatch, "/api/sync/v1/devices/me", token, `{"deviceName":"Mac Renamed"}`, "")
	if renRec.Code != http.StatusOK {
		t.Fatalf("cold rename failed: %d %s", renRec.Code, renRec.Body.String())
	}

	pull2 := doReq(srv2, http.MethodGet, "/api/sync/v1/sync/pull?since_seq=0", token, "", etag1)
	if pull2.Code != http.StatusOK {
		t.Fatalf("expected 200 after cold rename + restart, got %d (ETag collision!)", pull2.Code)
	}
	etag2 := pull2.Header().Get("ETag")
	if etag2 == etag1 {
		t.Fatalf("ETag did not change after cold rename: %s", etag2)
	}
}

func TestAttemptKeyReplayAndNonOracleErrorsAndAuthInspectHeadroom(t *testing.T) {
	env := newTestEnv(t, "")
	createKey := strings.Repeat("a", 64)
	claimKey := strings.Repeat("b", 64)

	// Exhaust AllowCreate (10/hr) after saving a valid attemptKey on the 1st call.
	rCreate := env.do(t, http.MethodPost, "/api/sync/v1/pair/create", "", "203.0.113.60", map[string]any{
		"deviceName": "Host",
		"platform":   "ios",
		"attemptKey": createKey,
	}, nil)
	if rCreate.Code != http.StatusOK {
		t.Fatalf("create failed: %d %s", rCreate.Code, rCreate.Body.String())
	}
	created := decodeMap(t, rCreate)
	code := created["code"].(string)

	for i := 0; i < 9; i++ {
		_ = env.do(t, http.MethodPost, "/api/sync/v1/pair/create", "", "203.0.113.60", map[string]any{
			"deviceName": "Host",
			"platform":   "ios",
		}, nil)
	}
	// Normal create is now rate-limited.
	rBlocked := env.do(t, http.MethodPost, "/api/sync/v1/pair/create", "", "203.0.113.60", map[string]any{
		"deviceName": "Host",
		"platform":   "ios",
	}, nil)
	if rBlocked.Code != http.StatusTooManyRequests {
		t.Fatalf("expected 429 on exhausted AllowCreate, got %d", rBlocked.Code)
	}
	// Valid attemptKey replay MUST still succeed without burning AllowCreate slot!
	rReplayCreate := env.do(t, http.MethodPost, "/api/sync/v1/pair/create", "", "203.0.113.60", map[string]any{
		"deviceName": "Host",
		"platform":   "ios",
		"attemptKey": createKey,
	}, nil)
	if rReplayCreate.Code != http.StatusOK {
		t.Fatalf("expected 200 on create attemptKey replay while rate-limited, got %d %s", rReplayCreate.Code, rReplayCreate.Body.String())
	}

	// Claim with attemptKey, then exhaust AllowClaim -> claim replay must still succeed.
	rClaim := env.do(t, http.MethodPost, "/api/sync/v1/pair/claim", "", "203.0.113.61", map[string]any{
		"code":       code,
		"deviceName": "Joiner",
		"platform":   "web",
		"attemptKey": claimKey,
	}, nil)
	if rClaim.Code != http.StatusOK {
		t.Fatalf("claim failed: %d %s", rClaim.Code, rClaim.Body.String())
	}
	claimed := decodeMap(t, rClaim)
	for i := 0; i < 4; i++ {
		_ = env.do(t, http.MethodPost, "/api/sync/v1/pair/claim", "", "203.0.113.61", map[string]any{
			"code":       "ZZZZZZZZ",
			"deviceName": "Joiner",
			"platform":   "web",
		}, nil)
	}
	rClaimBlocked := env.do(t, http.MethodPost, "/api/sync/v1/pair/claim", "", "203.0.113.61", map[string]any{
		"code":       "ZZZZZZZZ",
		"deviceName": "Joiner",
		"platform":   "web",
	}, nil)
	if rClaimBlocked.Code != http.StatusTooManyRequests {
		t.Fatalf("expected 429 on exhausted AllowClaim, got %d", rClaimBlocked.Code)
	}
	rReplayClaim := env.do(t, http.MethodPost, "/api/sync/v1/pair/claim", "", "203.0.113.61", map[string]any{
		"code":       code,
		"deviceName": "Joiner",
		"platform":   "web",
		"attemptKey": claimKey,
	}, nil)
	if rReplayClaim.Code != http.StatusOK || decodeMap(t, rReplayClaim)["deviceId"] != claimed["deviceId"] {
		t.Fatalf("expected 200 replay on claim attemptKey while rate-limited, got %d %s", rReplayClaim.Code, rReplayClaim.Body.String())
	}

	// Non-oracle business error (MERGE_CONFIRMATION_REQUIRED) must NOT trigger 15-minute cooldown.
	hostToken := created["deviceToken"].(string)
	env.now = env.now.Add(2 * time.Minute)
	other := decodeMap(t, env.do(t, http.MethodPost, "/api/sync/v1/pair/create", "", "203.0.113.62", map[string]any{
		"deviceName": "Other",
		"platform":   "android",
	}, nil))
	otherCode := other["code"].(string)
	for i := 0; i < 12; i++ {
		if i > 0 && i%5 == 0 {
			env.now = env.now.Add(61 * time.Second)
		}
		rec := env.do(t, http.MethodPost, "/api/sync/v1/pair/claim", hostToken, "203.0.113.63", map[string]any{
			"code":       otherCode,
			"deviceName": "Host",
			"platform":   "ios",
		}, nil)
		if rec.Code != http.StatusConflict {
			t.Fatalf("iter %d: expected 409 MERGE_CONFIRMATION_REQUIRED, got %d %s", i, rec.Code, rec.Body.String())
		}
	}
	// Still allowed to inspect right after 12 MERGE_CONFIRMATION_REQUIRED responses (no cooldown!).
	env.now = env.now.Add(61 * time.Second)
	for i := 0; i < 10; i++ {
		rec := env.do(t, http.MethodPost, "/api/sync/v1/pair/inspect", hostToken, "203.0.113.63", map[string]any{
			"code": otherCode,
		}, nil)
		if rec.Code != http.StatusOK {
			t.Fatalf("auth inspect %d/10 expected 200, got %d %s", i+1, rec.Code, rec.Body.String())
		}
	}
	// 11th authenticated inspect in the same minute returns 429.
	rec11 := env.do(t, http.MethodPost, "/api/sync/v1/pair/inspect", hostToken, "203.0.113.63", map[string]any{
		"code": otherCode,
	}, nil)
	if rec11.Code != http.StatusTooManyRequests {
		t.Fatalf("11th auth inspect expected 429, got %d", rec11.Code)
	}
}

func TestNoOpPushDoesNotPublishProgressUpdatedSSE(t *testing.T) {
	env := newTestEnv(t, "")
	created := decodeMap(t, env.do(t, http.MethodPost, "/api/sync/v1/pair/create", "", "203.0.113.70", map[string]any{
		"deviceName": "Mac",
		"platform":   "web",
	}, nil))
	token := created["deviceToken"].(string)
	groupID := created["groupId"].(string)

	ch, unsub := env.srv.Broker().Subscribe(groupID, "observer")
	defer unsub()

	// First push changes lesson 0001 and lastOpened -> MUST publish progress_updated.
	r1 := env.do(t, http.MethodPost, "/api/sync/v1/sync/push", token, "203.0.113.70", map[string]any{
		"lessons": []map[string]any{
			{"lessonId": "0001", "pb": map[string]any{"positionMs": 10000, "updatedAtMs": env.now.UnixMilli(), "baseSeq": 0}},
		},
		"lastOpened": map[string]any{"lessonId": "0001", "updatedAtMs": env.now.UnixMilli(), "baseSeq": 0},
	}, nil)
	if r1.Code != http.StatusOK {
		t.Fatalf("push 1 failed: %d", r1.Code)
	}
	select {
	case ev := <-ch:
		if ev.Type != "progress_updated" {
			t.Fatalf("expected progress_updated, got %s", ev.Type)
		}
	case <-time.After(time.Second):
		t.Fatal("expected progress_updated event on mutating push")
	}

	// Second push sends exact same values AND same lastOpened -> MUST NOT publish SSE.
	r2 := env.do(t, http.MethodPost, "/api/sync/v1/sync/push", token, "203.0.113.70", map[string]any{
		"lessons": []map[string]any{
			{"lessonId": "0001", "pb": map[string]any{"positionMs": 10000, "updatedAtMs": env.now.UnixMilli(), "baseSeq": 1}},
		},
		"lastOpened": map[string]any{"lessonId": "0001", "updatedAtMs": env.now.UnixMilli(), "baseSeq": 1},
	}, nil)
	if r2.Code != http.StatusOK {
		t.Fatalf("push 2 failed: %d", r2.Code)
	}
	select {
	case ev := <-ch:
		t.Fatalf("no-op push unexpectedly published SSE event: %+v", ev)
	case <-time.After(100 * time.Millisecond):
	}
}

func TestMetricsLoopbackOnly(t *testing.T) {
	env := newTestEnv(t, "")

	// Loopback allowed.
	okRec := env.do(t, http.MethodGet, "/metrics", "", "127.0.0.1", nil, nil)
	if okRec.Code != http.StatusOK {
		t.Fatalf("loopback /metrics = %d, want 200", okRec.Code)
	}

	// Direct non-loopback blocked.
	blockDirect := env.do(t, http.MethodGet, "/metrics", "", "203.0.113.80", nil, nil)
	if blockDirect.Code != http.StatusForbidden {
		t.Fatalf("non-loopback /metrics = %d, want 403", blockDirect.Code)
	}

	// Loopback proxy forwarding non-loopback client blocked.
	blockProxy := env.do(t, http.MethodGet, "/metrics", "", "127.0.0.1", nil, map[string]string{
		"X-Forwarded-For": "203.0.113.80",
	})
	if blockProxy.Code != http.StatusForbidden {
		t.Fatalf("proxied non-loopback /metrics = %d, want 403", blockProxy.Code)
	}
}
