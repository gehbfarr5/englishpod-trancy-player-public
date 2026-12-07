import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:englishpod_trancy/widgets/sync/sync_showcase.dart';

void main(){
  test('C2 exactly three cards update Web, Android, iPhone; reset seamlessly',(){
    expect(SyncShowcaseC2.cycleMs,6800);
    expect(SyncShowcaseC2.updateMs,[2700,2150,1450]);
    expect(SyncShowcaseC2.expanded(0),0);
    expect(SyncShowcaseC2.expanded(1270),1);
    expect(SyncShowcaseC2.offset(0,0),const Offset(-20,-35));
    expect(SyncShowcaseC2.offset(2,4000),const Offset(25,66));
    expect(SyncShowcaseC2.updated(2,1450),isTrue);
    expect(SyncShowcaseC2.updated(1,1450),isFalse);
    expect(SyncShowcaseC2.updated(1,2150),isTrue);
    expect(SyncShowcaseC2.updated(0,2150),isFalse);
    expect(SyncShowcaseC2.updated(0,2700),isTrue);
    expect(SyncShowcaseC2.progress(0,3000),inExclusiveRange(.35,.72));
    expect(SyncShowcaseC2.status(4000),'All devices in sync');
    for(var i=0;i<3;i++){
      expect(SyncShowcaseC2.progress(i,4000),closeTo(.72,1e-9));
      expect(SyncShowcaseC2.progress(i,6800),closeTo(.35,1e-9));
      expect(SyncShowcaseC2.confirmed(i,6800),0);
      expect(SyncShowcaseC2.updated(i,6200),isFalse);
      expect(SyncShowcaseC2.offset(i,6800),SyncShowcaseC2.offset(i,0));
    }
  });
}
