import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:englishpod_trancy/widgets/motion/device_disclosure.dart';
void main(){
 test('M03 anchored disclosure clamps both edges and safe area',(){
   const viewport=Size(320,500),safe=EdgeInsets.only(top:24,bottom:20);
   for(final r in [const Rect.fromLTWH(0,0,28,28),const Rect.fromLTWH(292,472,28,28)]){
     final target=disclosureTarget(r,viewport,safe,2);
     expect(target.left,greaterThanOrEqualTo(8));
     expect(target.right,lessThanOrEqualTo(312));
     expect(target.top,greaterThanOrEqualTo(32));
     expect(target.bottom,lessThanOrEqualTo(472));
   }
 });
 testWidgets('M03 opening and cancelling does not invoke an action', (tester)async{
   var selected='';
   await tester.pumpWidget(MaterialApp(home:Scaffold(body:Center(child:DeviceDisclosure(
     title:'Device',actions:const [DisclosureAction('remove','Remove device',ValueKey('remove'),destructive:true)],
     onSelected:(v)async{selected=v;},surface:Colors.white,sourceSurface:Colors.white,border:Colors.grey,
     text:Colors.black,muted:Colors.grey,warning:Colors.orange,enabled:true,desktop:true,
   )))));
   await tester.tap(find.byType(DeviceDisclosure));await tester.pumpAndSettle();
   expect(find.byKey(const ValueKey('remove')),findsOneWidget);
   await tester.tapAt(const Offset(5,5));await tester.pumpAndSettle();
   expect(selected,'');
   await tester.tap(find.byType(DeviceDisclosure));await tester.pumpAndSettle();
   await tester.tap(find.byKey(const ValueKey('remove')));await tester.pumpAndSettle();
   expect(selected,'remove');
 });
}
