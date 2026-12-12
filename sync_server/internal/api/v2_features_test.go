package api

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/config"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/lessons"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/ratelimit"
	"github.com/gehbfarr5/englishpod-trancy-player-public/sync_server/internal/store"
)

func newFileBackedTestServer(t *testing.T) (*Server, *store.Store, *httptest.Server) {
	t.Helper()
	dbPath := filepath.Join(t.TempDir(), "ep-sync-v2.db")
	st, err := store.Open(dbPath, time.Now)
	if err != nil {
		t.Fatalf("open file sqlite: %v", err)
	}
	t.Cleanup(func() { _ = st.Close() })

	cfg := config.Config{
		CORSOrigins:        []string{"*"},
		MaxDevicesPerGroup: 10,
		PairTTL:            5 * time.Minute,
		MaxBodyBytes:       config.DefaultMaxBodyBytes,
		MaxLongPoll:        5 * time.Second,
	}
	lim := ratelimit.New(time.Now)
	srv := NewServer(cfg, st, lim, time.Now, nil)
	ts := httptest.NewServer(srv)
	t.Cleanup(ts.Close)
	return srv, st, ts
}

func TestV2Full335PushBidirectionalSyncGzipAndETag304(t *testing.T) {
	srv, st, ts := newFileBackedTestServer(t)

	// 1. Create group
	resp, err := http.Post(ts.URL+"/api/sync/v1/pair/create", "application/json",
		strings.NewReader(`{"deviceName":"MacBook","platform":"web"}`))
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("pair/create failed: err=%v status=%d", err, resp.StatusCode)
	}
	var created struct {
		GroupID     string `json:"groupId"`
		DeviceID    string `json:"deviceId"`
		DeviceToken string `json:"deviceToken"`
		Code        string `json:"code"`
	}
	_ = json.NewDecoder(resp.Body).Decode(&created)
	_ = resp.Body.Close()

	// 2. Push ALL 335 lessons with gzip-compressed request body (previously failed with 413 > 64KB!)
	nowMs := time.Now().UnixMilli()
	allIDs := lessons.All()
	allLessons := make([]map[string]any, 0, len(allIDs))
	for _, id := range allIDs {
		allLessons = append(allLessons, map[string]any{
			"lessonId":        id,
			"lessonCompleted": true,
			"completedAtMs":   nowMs,
			"pb": map[string]any{
				"positionMs":   123456,
				"segmentIndex": 12,
				"durationMs":   600000,
				"updatedAtMs":  nowMs,
				"baseSeq":      0,
			},
			"dg": map[string]any{
				"positionMs":   45678,
				"segmentIndex": 5,
				"durationMs":   180000,
				"updatedAtMs":  nowMs,
				"baseSeq":      0,
			},
		})
	}

	rawJSON, _ := json.Marshal(map[string]any{
		"sinceSeq": 0,
		"lessons":  allLessons,
		"lastOpened": map[string]any{
			"lessonId":    "0365",
			"updatedAtMs": nowMs,
			"baseSeq":     0,
		},
	})
	if len(rawJSON) <= 64*1024 {
		t.Fatalf("expected 335-lesson payload > 64KB, got %d bytes", len(rawJSON))
	}

	var gzBuf bytes.Buffer
	gzw := gzip.NewWriter(&gzBuf)
	_, _ = gzw.Write(rawJSON)
	_ = gzw.Close()

	syncReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/sync/v1/sync", &gzBuf)
	syncReq.Header.Set("Authorization", "Bearer "+created.DeviceToken)
	syncReq.Header.Set("Content-Type", "application/json")
	syncReq.Header.Set("Content-Encoding", "gzip")
	syncReq.Header.Set("Accept-Encoding", "gzip")

	client := &http.Client{Transport: &http.Transport{DisableCompression: true}}
	syncResp, err := client.Do(syncReq)
	if err != nil {
		t.Fatalf("bidirectional sync request failed: %v", err)
	}
	defer func() { _ = syncResp.Body.Close() }()
	if syncResp.StatusCode != http.StatusOK {
		b, _ := io.ReadAll(syncResp.Body)
		t.Fatalf("expected 200 on 335-lesson bidirectional sync, got %d: %s", syncResp.StatusCode, string(b))
	}
	if syncResp.Header.Get("Content-Encoding") != "gzip" {
		t.Fatalf("expected gzip Content-Encoding, got %q", syncResp.Header.Get("Content-Encoding"))
	}
	etag := syncResp.Header.Get("ETag")
	if etag == "" {
		t.Fatalf("expected non-empty ETag header")
	}

	gzr, err := gzip.NewReader(syncResp.Body)
	if err != nil {
		t.Fatalf("open gzip response: %v", err)
	}
	var syncBody struct {
		GroupID         string   `json:"groupId"`
		ServerSeq       int64    `json:"serverSeq"`
		AcceptedLessons []string `json:"acceptedLessons"`
		Lessons         []any    `json:"lessons"`
	}
	if err := json.NewDecoder(gzr).Decode(&syncBody); err != nil {
		t.Fatalf("decode gzip sync response: %v", err)
	}
	_ = gzr.Close()
	if len(syncBody.AcceptedLessons) != 335 || len(syncBody.Lessons) != 335 || syncBody.ServerSeq != 1 {
		t.Fatalf("unexpected sync result: accepted=%d lessons=%d seq=%d",
			len(syncBody.AcceptedLessons), len(syncBody.Lessons), syncBody.ServerSeq)
	}

	// 3. No-op pull with matching If-None-Match must short-circuit to 304 Not Modified (0 bytes).
	pullReq, _ := http.NewRequest(http.MethodGet, ts.URL+"/api/sync/v1/sync/pull?since_seq=1", nil)
	pullReq.Header.Set("Authorization", "Bearer "+created.DeviceToken)
	pullReq.Header.Set("If-None-Match", etag)
	pullResp, err := client.Do(pullReq)
	if err != nil {
		t.Fatalf("etag pull failed: %v", err)
	}
	body304, _ := io.ReadAll(pullResp.Body)
	_ = pullResp.Body.Close()
	if pullResp.StatusCode != http.StatusNotModified || len(body304) != 0 {
		t.Fatalf("expected 304 with empty body, got status=%d len=%d", pullResp.StatusCode, len(body304))
	}

	// 4. Verify in-memory auth cache + pull cache short-circuit stats and batched FlushLastSeen.
	stats := st.Stats()
	if stats.AuthCacheHits < 1 || stats.PullCacheShortHits < 1 {
		t.Fatalf("expected cache hits > 0, got %+v", stats)
	}
	if err := st.FlushLastSeen(context.Background()); err != nil {
		t.Fatalf("FlushLastSeen error: %v", err)
	}
	if srv.notModified.Load() < 1 || srv.gzipResponses.Load() < 1 {
		t.Fatalf("expected metrics increments, got notModified=%d gzip=%d",
			srv.notModified.Load(), srv.gzipResponses.Load())
	}
}

func TestV2RealtimeSSELongPollAndHandoff(t *testing.T) {
	_, _, ts := newFileBackedTestServer(t)

	// Device A creates group, Device B claims it
	rA, _ := http.Post(ts.URL+"/api/sync/v1/pair/create", "application/json",
		strings.NewReader(`{"deviceName":"iPhone","platform":"ios"}`))
	var devA struct {
		DeviceToken string `json:"deviceToken"`
		Code        string `json:"code"`
	}
	_ = json.NewDecoder(rA.Body).Decode(&devA)
	_ = rA.Body.Close()

	rB, _ := http.Post(ts.URL+"/api/sync/v1/pair/claim", "application/json",
		strings.NewReader(fmt.Sprintf(`{"code":%q,"deviceName":"iPad","platform":"ipad"}`, devA.Code)))
	var devB struct {
		DeviceToken string `json:"deviceToken"`
	}
	_ = json.NewDecoder(rB.Body).Decode(&devB)
	_ = rB.Body.Close()

	// 1. Open SSE stream on Device B
	sseCtx, sseCancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer sseCancel()
	sseReq, _ := http.NewRequestWithContext(sseCtx, http.MethodGet, ts.URL+"/api/sync/v1/events", nil)
	sseReq.Header.Set("Authorization", "Bearer "+devB.DeviceToken)
	sseResp, err := http.DefaultClient.Do(sseReq)
	if err != nil {
		t.Fatalf("open SSE failed: %v", err)
	}
	defer func() { _ = sseResp.Body.Close() }()
	scanner := bufio.NewScanner(sseResp.Body)

	// Wait for connected handshake
	gotConnected := false
	for scanner.Scan() {
		line := scanner.Text()
		if strings.HasPrefix(line, "event: connected") {
			gotConnected = true
			break
		}
	}
	if !gotConnected {
		t.Fatalf("did not receive SSE connected event")
	}

	// 2. Start long-poll pull on Device B concurrently (wait=3s)
	lpDone := make(chan int64, 1)
	go func() {
		req, _ := http.NewRequest(http.MethodGet, ts.URL+"/api/sync/v1/sync/pull?since_seq=0&wait=3", nil)
		req.Header.Set("Authorization", "Bearer "+devB.DeviceToken)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			lpDone <- -1
			return
		}
		defer func() { _ = resp.Body.Close() }()
		var body struct {
			ServerSeq int64 `json:"serverSeq"`
		}
		_ = json.NewDecoder(resp.Body).Decode(&body)
		lpDone <- body.ServerSeq
	}()

	time.Sleep(80 * time.Millisecond)

	// 3. Device A pushes progress -> must immediately wake both SSE and long-poll!
	tPush := time.Now()
	pushReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/sync/v1/sync/push", strings.NewReader(fmt.Sprintf(`{
		"lessons":[{"lessonId":"0001","pb":{"positionMs":42000,"updatedAtMs":%d,"baseSeq":0}}]
	}`, time.Now().UnixMilli())))
	pushReq.Header.Set("Authorization", "Bearer "+devA.DeviceToken)
	pushReq.Header.Set("Content-Type", "application/json")
	pushResp, err := http.DefaultClient.Do(pushReq)
	if err != nil || pushResp.StatusCode != http.StatusOK {
		t.Fatalf("push failed: err=%v status=%d", err, pushResp.StatusCode)
	}
	_ = pushResp.Body.Close()

	select {
	case seq := <-lpDone:
		if seq != 1 {
			t.Fatalf("expected long-poll seq=1, got %d", seq)
		}
		if time.Since(tPush) > 1*time.Second {
			t.Fatalf("long-poll took too long to wake: %v", time.Since(tPush))
		}
	case <-time.After(2 * time.Second):
		t.Fatalf("long-poll did not wake up after push")
	}

	gotProgressEvent := false
	for scanner.Scan() {
		if strings.HasPrefix(scanner.Text(), "event: progress_updated") {
			gotProgressEvent = true
			break
		}
	}
	if !gotProgressEvent {
		t.Fatalf("SSE did not receive progress_updated event")
	}

	// 4. Test Handoff POST + GET
	hoReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/sync/v1/handoff",
		strings.NewReader(`{"lessonId":"0042","track":"pb","positionMs":98765,"isPlaying":true}`))
	hoReq.Header.Set("Authorization", "Bearer "+devA.DeviceToken)
	hoReq.Header.Set("Content-Type", "application/json")
	hoResp, err := http.DefaultClient.Do(hoReq)
	if err != nil || hoResp.StatusCode != http.StatusOK {
		t.Fatalf("handoff set failed: err=%v status=%d", err, hoResp.StatusCode)
	}
	_ = hoResp.Body.Close()

	getHoReq, _ := http.NewRequest(http.MethodGet, ts.URL+"/api/sync/v1/handoff", nil)
	getHoReq.Header.Set("Authorization", "Bearer "+devB.DeviceToken)
	getHoResp, err := http.DefaultClient.Do(getHoReq)
	if err != nil || getHoResp.StatusCode != http.StatusOK {
		t.Fatalf("handoff get failed: err=%v status=%d", err, getHoResp.StatusCode)
	}
	var hoOut struct {
		Handoff struct {
			LessonID   string `json:"lessonId"`
			Track      string `json:"track"`
			PositionMs int64  `json:"positionMs"`
			IsPlaying  bool   `json:"isPlaying"`
		} `json:"handoff"`
	}
	_ = json.NewDecoder(getHoResp.Body).Decode(&hoOut)
	_ = getHoResp.Body.Close()
	if hoOut.Handoff.LessonID != "0042" || hoOut.Handoff.PositionMs != 98765 || !hoOut.Handoff.IsPlaying {
		t.Fatalf("unexpected handoff payload: %+v", hoOut.Handoff)
	}
}

func TestLongPollWakesForDeviceChangesWithoutProgress(t *testing.T) {
	_, _, ts := newFileBackedTestServer(t)
	created, err := http.Post(ts.URL+"/api/sync/v1/pair/create", "application/json",
		strings.NewReader(`{"deviceName":"iPhone","platform":"ios"}`))
	if err != nil {
		t.Fatal(err)
	}
	var first struct {
		Token string `json:"deviceToken"`
		Code  string `json:"code"`
	}
	if err := json.NewDecoder(created.Body).Decode(&first); err != nil {
		t.Fatal(err)
	}
	_ = created.Body.Close()
	joined, err := http.Post(ts.URL+"/api/sync/v1/pair/claim", "application/json",
		strings.NewReader(fmt.Sprintf(`{"code":%q,"deviceName":"Android","platform":"android"}`, first.Code)))
	if err != nil {
		t.Fatal(err)
	}
	var second struct {
		Token string `json:"deviceToken"`
	}
	if err := json.NewDecoder(joined.Body).Decode(&second); err != nil {
		t.Fatal(err)
	}
	_ = joined.Body.Close()

	read := func(url string) (*http.Response, error) {
		req, _ := http.NewRequest(http.MethodGet, url, nil)
		req.Header.Set("Authorization", "Bearer "+second.Token)
		return http.DefaultClient.Do(req)
	}
	initial, err := read(ts.URL + "/api/sync/v1/sync/pull?since_seq=0")
	if err != nil {
		t.Fatal(err)
	}
	var before struct {
		Seq int64 `json:"serverSeq"`
		Rev int64 `json:"devicesRev"`
	}
	if err := json.NewDecoder(initial.Body).Decode(&before); err != nil {
		t.Fatal(err)
	}
	_ = initial.Body.Close()
	if before.Rev == 0 {
		t.Fatal("expected an initialized devices revision")
	}

	done := make(chan int64, 1)
	go func() {
		resp, err := read(fmt.Sprintf("%s/api/sync/v1/sync/pull?since_seq=%d&since_devices_rev=%d&wait=3", ts.URL, before.Seq, before.Rev))
		if err != nil {
			done <- -1
			return
		}
		defer func() { _ = resp.Body.Close() }()
		var result struct {
			Rev int64 `json:"devicesRev"`
		}
		if json.NewDecoder(resp.Body).Decode(&result) != nil {
			done <- -1
			return
		}
		done <- result.Rev
	}()
	time.Sleep(100 * time.Millisecond)
	rename, _ := http.NewRequest(http.MethodPatch, ts.URL+"/api/sync/v1/devices/me", strings.NewReader(`{"deviceName":"iPhone updated"}`))
	rename.Header.Set("Authorization", "Bearer "+first.Token)
	rename.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(rename)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("rename status = %d", resp.StatusCode)
	}
	select {
	case rev := <-done:
		if rev <= before.Rev {
			t.Fatalf("expected revision greater than %d, got %d", before.Rev, rev)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("device change did not wake long-poll")
	}
	// A client that missed an event catches up immediately with its old revision.
	start := time.Now()
	stale, err := read(fmt.Sprintf("%s/api/sync/v1/sync/pull?since_seq=%d&since_devices_rev=%d&wait=3", ts.URL, before.Seq, before.Rev))
	if err != nil {
		t.Fatal(err)
	}
	_ = stale.Body.Close()
	if time.Since(start) > time.Second {
		t.Fatal("stale device revision waited for timeout")
	}
}
