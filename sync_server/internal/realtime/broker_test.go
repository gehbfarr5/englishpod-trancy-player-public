package realtime

import (
	"testing"
	"time"
)

func TestDisconnectDeviceAndClearHandoff(t *testing.T) {
	now := time.UnixMilli(1795400000000)
	b := NewBroker(func() time.Time { return now })

	chA, doneA, unsubA := b.SubscribeWithDone("g1", "devA")
	defer unsubA()
	chB, doneB, unsubB := b.SubscribeWithDone("g1", "devB")
	defer unsubB()

	if st := b.Stats(); st.ActiveSubscribers != 2 {
		t.Fatalf("ActiveSubscribers = %d, want 2", st.ActiveSubscribers)
	}

	b.SetHandoff("g1", HandoffState{
		DeviceID:   "devB",
		DeviceName: "iPad",
		Platform:   "ipad",
		LessonID:   "0001",
		Track:      "pb",
		PositionMs: 12000,
		IsPlaying:  true,
	})
	// Drain initial handoff_updated event on both.
	<-chA
	<-chB

	// Clearing for devA must NOT remove devB's handoff.
	if b.ClearHandoffIfDevice("g1", "devA") {
		t.Fatal("ClearHandoffIfDevice cleared another device's handoff")
	}
	if b.GetHandoff("g1") == nil {
		t.Fatal("devB handoff was unexpectedly removed")
	}

	// Disconnect devB: closes doneB and chB, leaves devA connected.
	if n := b.DisconnectDevice("g1", "devB"); n != 1 {
		t.Fatalf("DisconnectDevice = %d, want 1", n)
	}
	select {
	case <-doneB:
	default:
		t.Fatal("doneB was not closed")
	}
	if _, ok := <-chB; ok {
		t.Fatal("chB was not closed")
	}
	if st := b.Stats(); st.ActiveSubscribers != 1 {
		t.Fatalf("ActiveSubscribers after disconnect = %d, want 1", st.ActiveSubscribers)
	}

	// Calling unsubB after DisconnectDevice must be idempotent and not underflow ActiveSubscribers.
	unsubB()
	if st := b.Stats(); st.ActiveSubscribers != 1 {
		t.Fatalf("ActiveSubscribers after duplicate unsub = %d, want 1", st.ActiveSubscribers)
	}

	// Clearing for devB removes handoff and notifies devA.
	if !b.ClearHandoffIfDevice("g1", "devB") {
		t.Fatal("expected ClearHandoffIfDevice to clear devB handoff")
	}
	if b.GetHandoff("g1") != nil {
		t.Fatal("expected handoff to be nil after clear")
	}
	select {
	case ev, ok := <-chA:
		if !ok || ev.Type != "handoff_updated" || ev.Payload != nil {
			t.Fatalf("unexpected clear event on devA: ok=%v ev=%+v", ok, ev)
		}
	case <-doneA:
		t.Fatal("devA was unexpectedly disconnected")
	case <-time.After(time.Second):
		t.Fatal("devA did not receive handoff clear event")
	}
}
