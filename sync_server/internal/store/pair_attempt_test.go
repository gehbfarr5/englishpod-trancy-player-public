package store

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"
)

func TestPairAttemptRecoveryDoesNotCreateDuplicateDevices(t *testing.T) {
	ctx:=context.Background()
	now:=time.UnixMilli(1795400000000)
	st:=openTestStore(t,&now)
	createKey:=strings.Repeat("a",64)
	claimKey:=strings.Repeat("b",64)
	first,err:=st.CreatePairingTicket(ctx,nil,"A","ios",5*time.Minute,createKey)
	if err!=nil {t.Fatal(err)}
	again,err:=st.CreatePairingTicket(ctx,nil,"A","ios",5*time.Minute,createKey)
	if err!=nil || *first!=*again {t.Fatalf("create replay mismatch: %v",err)}
	if _,err=st.CreatePairingTicket(ctx,nil,"Other","ios",5*time.Minute,createKey); !errors.Is(err,ErrPairAttemptMismatch) {t.Fatalf("payload mismatch: %v",err)}
	claim,err:=st.ClaimPairingTicket(ctx,nil,first.Code,"B","web",10,"",claimKey)
	if err!=nil {t.Fatal(err)}
	replayed,err:=st.ClaimPairingTicket(ctx,nil,first.Code,"B","web",10,"",claimKey)
	if err!=nil || replayed.DeviceID!=claim.DeviceID || replayed.DeviceToken!=claim.DeviceToken || !replayed.Replayed {t.Fatalf("claim replay mismatch: %v",err)}
	if _,err=st.ClaimPairingTicket(ctx,nil,first.Code,"B","web",10,"",strings.Repeat("c",64)); !errors.Is(err,ErrCodeUsed) {t.Fatalf("different proof recovered used code: %v",err)}
	dev,err:=st.AuthenticateDevice(ctx,first.DeviceToken)
	if err!=nil {t.Fatal(err)}
	if err=st.RevokeDevice(ctx,dev,claim.DeviceID); err!=nil {t.Fatal(err)}
	if _,err=st.ClaimPairingTicket(ctx,nil,first.Code,"B","web",10,"",claimKey); !errors.Is(err,ErrDeviceRevoked) {t.Fatalf("revoked replay: %v",err)}
	now=now.Add(25*time.Hour)
	if _,err=st.CreatePairingTicket(ctx,nil,"A","ios",5*time.Minute,createKey); !errors.Is(err,ErrPairAttemptExpired) {t.Fatalf("expired attempt: %v",err)}
}
