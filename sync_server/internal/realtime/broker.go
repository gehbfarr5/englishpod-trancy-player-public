// Package realtime provides a lightweight in-memory pub/sub broker for SSE,
// long-polling wakeups, pairing notifications, and cross-device playback handoff.
package realtime

import (
	"sync"
	"sync/atomic"
	"time"
)

const (
	// HandoffTTL defines how long an active playback handoff state stays valid without refresh.
	HandoffTTL = 5 * time.Minute

	subscriberBuffer = 16
)

// Event represents a group-scoped realtime notification broadcast to online devices.
type Event struct {
	Type           string `json:"type"` // progress_updated | pair_consumed | devices_changed | handoff_updated
	GroupID        string `json:"groupId"`
	ServerSeq      int64  `json:"serverSeq,omitempty"`
	DevicesRev     int64  `json:"devicesRev,omitempty"`
	SourceDeviceID string `json:"sourceDeviceId,omitempty"`
	Code           string `json:"code,omitempty"`
	Payload        any    `json:"payload,omitempty"`
	TimestampMs    int64  `json:"timestampMs"`
}

// HandoffState captures a device's live playback state for seamless cross-device continuation.
type HandoffState struct {
	DeviceID    string `json:"deviceId"`
	DeviceName  string `json:"deviceName"`
	Platform    string `json:"platform"`
	LessonID    string `json:"lessonId"`
	Track       string `json:"track"` // pb | dg
	PositionMs  int64  `json:"positionMs"`
	IsPlaying   bool   `json:"isPlaying"`
	UpdatedAtMs int64  `json:"updatedAtMs"`
}

// BrokerStats summarizes active realtime connections and published event counts.
type BrokerStats struct {
	ActiveGroups      int   `json:"activeGroups"`
	ActiveSubscribers int64 `json:"activeSubscribers"`
	PublishedEvents   int64 `json:"publishedEvents"`
	DroppedEvents     int64 `json:"droppedEvents"`
	ActiveHandoffs    int   `json:"activeHandoffs"`
}

type subscriber struct {
	id        uint64
	deviceID  string
	ch        chan Event
	done      chan struct{}
	closeOnce sync.Once
}

func (s *subscriber) close() {
	s.closeOnce.Do(func() {
		close(s.done)
		close(s.ch)
	})
}

// Broker fans out events per sync group with zero external dependencies.
type Broker struct {
	mu      sync.RWMutex
	now     func() time.Time
	nextID  atomic.Uint64
	subs    map[string]map[uint64]*subscriber
	handoff map[string]HandoffState // groupID -> latest handoff state

	activeSubs      atomic.Int64
	publishedEvents atomic.Int64
	droppedEvents   atomic.Int64
}

// NewBroker constructs a Broker using time.Now or a custom clock when non-nil.
func NewBroker(now func() time.Time) *Broker {
	if now == nil {
		now = time.Now
	}
	return &Broker{
		now:     now,
		subs:    make(map[string]map[uint64]*subscriber),
		handoff: make(map[string]HandoffState),
	}
}

// Subscribe registers a listener for groupID and returns its event channel and an idempotent unsubscribe func.
func (b *Broker) Subscribe(groupID, deviceID string) (<-chan Event, func()) {
	ch, _, unsub := b.SubscribeWithDone(groupID, deviceID)
	return ch, unsub
}

// SubscribeWithDone registers a listener for groupID and returns its event channel,
// a done channel closed on unsubscribe or DisconnectDevice, and an idempotent unsubscribe func.
func (b *Broker) SubscribeWithDone(groupID, deviceID string) (<-chan Event, <-chan struct{}, func()) {
	id := b.nextID.Add(1)
	s := &subscriber{
		id:       id,
		deviceID: deviceID,
		ch:       make(chan Event, subscriberBuffer),
		done:     make(chan struct{}),
	}

	b.mu.Lock()
	groupMap := b.subs[groupID]
	if groupMap == nil {
		groupMap = make(map[uint64]*subscriber)
		b.subs[groupID] = groupMap
	}
	groupMap[id] = s
	b.mu.Unlock()
	b.activeSubs.Add(1)

	unsub := func() {
		b.mu.Lock()
		if gm, ok := b.subs[groupID]; ok {
			if existing, exists := gm[id]; exists {
				delete(gm, id)
				if len(gm) == 0 {
					delete(b.subs, groupID)
				}
				existing.close()
				b.activeSubs.Add(-1)
			}
		}
		b.mu.Unlock()
	}
	return s.ch, s.done, unsub
}

// DisconnectDevice immediately closes and removes all active subscriptions for deviceID in groupID.
func (b *Broker) DisconnectDevice(groupID, deviceID string) int {
	if groupID == "" || deviceID == "" {
		return 0
	}
	b.mu.Lock()
	defer b.mu.Unlock()

	gm, ok := b.subs[groupID]
	if !ok {
		return 0
	}
	disconnected := 0
	for id, s := range gm {
		if s.deviceID == deviceID {
			delete(gm, id)
			s.close()
			b.activeSubs.Add(-1)
			disconnected++
		}
	}
	if len(gm) == 0 {
		delete(b.subs, groupID)
	}
	return disconnected
}

// Publish broadcasts an event non-blockingly to all current subscribers of groupID.
func (b *Broker) Publish(groupID string, ev Event) {
	if groupID == "" {
		return
	}
	ev.GroupID = groupID
	if ev.TimestampMs == 0 {
		ev.TimestampMs = b.now().UnixMilli()
	}

	// Hold RLock during non-blocking sends so DisconnectDevice/unsub cannot close s.ch concurrently.
	b.mu.RLock()
	gm := b.subs[groupID]
	for _, s := range gm {
		select {
		case s.ch <- ev:
			b.publishedEvents.Add(1)
		default:
			b.droppedEvents.Add(1)
		}
	}
	b.mu.RUnlock()
}

// SetHandoff stores the latest active playback state for a group and broadcasts handoff_updated.
func (b *Broker) SetHandoff(groupID string, state HandoffState) {
	nowMs := b.now().UnixMilli()
	state.UpdatedAtMs = nowMs

	b.mu.Lock()
	b.handoff[groupID] = state
	b.mu.Unlock()

	b.Publish(groupID, Event{
		Type:           "handoff_updated",
		SourceDeviceID: state.DeviceID,
		Payload:        state,
		TimestampMs:    nowMs,
	})
}

// GetHandoff returns the non-expired active playback state for groupID, if any.
func (b *Broker) GetHandoff(groupID string) *HandoffState {
	nowMs := b.now().UnixMilli()
	b.mu.RLock()
	st, ok := b.handoff[groupID]
	b.mu.RUnlock()
	if !ok {
		return nil
	}
	if nowMs-st.UpdatedAtMs > HandoffTTL.Milliseconds() {
		b.mu.Lock()
		if cur, exists := b.handoff[groupID]; exists && nowMs-cur.UpdatedAtMs > HandoffTTL.Milliseconds() {
			delete(b.handoff, groupID)
		}
		b.mu.Unlock()
		return nil
	}
	cp := st
	return &cp
}

// ClearHandoffIfDevice removes the group's handoff entry if it belongs to deviceID and notifies peers.
func (b *Broker) ClearHandoffIfDevice(groupID, deviceID string) bool {
	if groupID == "" || deviceID == "" {
		return false
	}
	b.mu.Lock()
	st, ok := b.handoff[groupID]
	if !ok || st.DeviceID != deviceID {
		b.mu.Unlock()
		return false
	}
	delete(b.handoff, groupID)
	b.mu.Unlock()

	b.Publish(groupID, Event{
		Type:           "handoff_updated",
		SourceDeviceID: deviceID,
		Payload:        nil,
		TimestampMs:    b.now().UnixMilli(),
	})
	return true
}

// EvictExpiredHandoffs removes stale handoff entries during periodic maintenance.
func (b *Broker) EvictExpiredHandoffs() {
	nowMs := b.now().UnixMilli()
	cutoff := nowMs - HandoffTTL.Milliseconds()
	b.mu.Lock()
	for gid, st := range b.handoff {
		if st.UpdatedAtMs < cutoff {
			delete(b.handoff, gid)
		}
	}
	b.mu.Unlock()
}

// Stats returns a snapshot of realtime broker counters.
func (b *Broker) Stats() BrokerStats {
	b.mu.RLock()
	groups := len(b.subs)
	handoffs := len(b.handoff)
	b.mu.RUnlock()
	return BrokerStats{
		ActiveGroups:      groups,
		ActiveSubscribers: b.activeSubs.Load(),
		PublishedEvents:   b.publishedEvents.Load(),
		DroppedEvents:     b.droppedEvents.Load(),
		ActiveHandoffs:    handoffs,
	}
}
