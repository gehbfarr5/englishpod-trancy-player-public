package store

import (
	"context"
	"errors"
	"testing"
	"time"
)

func TestSyncUXReplacementTicketIsIssuerScopedAndAtomic(t *testing.T) {
	ctx := context.Background()
	now := time.UnixMilli(1795400000000)
	st := openTestStore(t, &now)

	a, err := st.CreatePairingTicket(ctx, nil, "A", "ios", 5*time.Minute)
	if err != nil {
		t.Fatal(err)
	}
	devA, err := st.AuthenticateDevice(ctx, a.DeviceToken)
	if err != nil {
		t.Fatal(err)
	}
	b, err := st.ClaimPairingTicket(ctx, nil, a.Code, "B", "web", 10)
	if err != nil {
		t.Fatal(err)
	}
	devB, err := st.AuthenticateDevice(ctx, b.DeviceToken)
	if err != nil {
		t.Fatal(err)
	}
	oldA, err := st.CreatePairingTicket(ctx, devA, "", "ios", 5*time.Minute)
	if err != nil {
		t.Fatal(err)
	}
	ticketB, err := st.CreatePairingTicket(ctx, devB, "", "web", 5*time.Minute)
	if err != nil {
		t.Fatal(err)
	}
	replacementA, err := st.CreatePairingTicket(ctx, devA, "", "ios", 5*time.Minute)
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		code string
		want string
	}{
		{a.Code, "consumed"},
		{oldA.Code, "expired"},
		{ticketB.Code, "pending"},
		{replacementA.Code, "pending"},
	} {
		status, err := st.GetPairingStatus(ctx, devA, tc.code)
		if err != nil {
			t.Fatalf("status: %v", err)
		}
		if status.Status != tc.want {
			t.Fatalf("status = %s; want %s", status.Status, tc.want)
		}
	}
	if _, err := st.ClaimPairingTicket(ctx, nil, oldA.Code, "C", "android", 10); !errors.Is(err, ErrCodeExpired) {
		t.Fatalf("superseded ticket claim = %v; want ErrCodeExpired", err)
	}
	if _, err := st.ClaimPairingTicket(ctx, nil, replacementA.Code, "C", "android", 10); err != nil {
		t.Fatalf("replacement claim: %v", err)
	}
}
