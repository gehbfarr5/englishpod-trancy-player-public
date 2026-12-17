package api

import (
	"net/http"
	"testing"
	"time"
)

func TestRenameCurrentDevicePropagatesToPeerWithoutChangingIdentities(t *testing.T) {
	env := newTestEnv(t, "")
	request := func(method, path, token string, body any) map[string]any {
		t.Helper()
		resp := env.do(t, method, "/api/sync/v1/"+path, token, "203.0.113.41", body, nil)
		if resp.Code != http.StatusOK {
			t.Fatalf("%s %s: unexpected status %d", method, path, resp.Code)
		}
		return decodeMap(t, resp)
	}

	const oldName = "HarmonyOS"
	const model = "HUAWEI Pura X View"
	const customName = "Kitchen listening phone"
	host := request(http.MethodPost, "pair/create", "", map[string]any{
		"deviceName": oldName, "platform": "harmonyos",
	})
	peer := request(http.MethodPost, "pair/claim", "", map[string]any{
		"code": host["code"], "deviceName": customName, "platform": "ios",
	})
	hostID, peerID := host["deviceId"].(string), peer["deviceId"].(string)
	hostToken, peerToken := host["deviceToken"].(string), peer["deviceToken"].(string)

	checkBothLists := func(name string) {
		t.Helper()
		for _, viewer := range []struct{ id, token string }{{hostID, hostToken}, {peerID, peerToken}} {
			devices := request(http.MethodGet, "devices", viewer.token, nil)["devices"].([]any)
			if len(devices) != 2 {
				t.Fatalf("expected two devices, got %d", len(devices))
			}
			byID := make(map[string]map[string]any)
			for _, item := range devices {
				row := item.(map[string]any)
				byID[row["deviceId"].(string)] = row
			}
			for _, want := range []struct{ id, name, platform string }{
				{hostID, name, "harmonyos"}, {peerID, customName, "ios"},
			} {
				row := byID[want.id]
				if row["deviceName"] != want.name || row["platform"] != want.platform ||
					row["isCurrent"] != (want.id == viewer.id) {
					t.Fatalf("viewer %s: expected %+v, got %v", viewer.id, want, row)
				}
			}
		}
	}
	checkBothLists(oldName)

	// Older clients send their current model when requesting another ticket.
	// Only an explicit PATCH should change an existing member's stored label.
	request(http.MethodPost, "pair/create", hostToken, map[string]any{
		"deviceName": model, "platform": "harmonyos",
	})
	checkBothLists(oldName)

	events, unsubscribe := env.srv.broker.Subscribe(host["groupId"].(string), peerID)
	defer unsubscribe()
	updated := request(http.MethodPatch, "devices/me", hostToken, map[string]any{
		"deviceName": model,
	})["device"].(map[string]any)
	if updated["deviceId"] != hostID || updated["deviceName"] != model || updated["isCurrent"] != true {
		t.Fatalf("unexpected rename response: %v", updated)
	}
	select {
	case event := <-events:
		if event.Type != "devices_changed" || event.SourceDeviceID != hostID {
			t.Fatalf("unexpected event on peer: %+v", event)
		}
	case <-time.After(time.Second):
		t.Fatal("peer did not receive a device change notification")
	}
	checkBothLists(model)
}
