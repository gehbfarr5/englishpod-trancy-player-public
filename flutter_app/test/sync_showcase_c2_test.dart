import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:englishpod_trancy/widgets/sync/sync_showcase.dart';
import 'package:englishpod_trancy/widgets/sync/sync_theme.dart';

final _tokens=SyncPaletteTokens.fromColors(
  isDark:false,bgWell:Colors.white,deckBg:Colors.white,deckBorder:Colors.grey,
  surface1:Colors.white,surface2:Colors.white,surface3:Colors.white,
  surfaceInset:Colors.white,border:Colors.grey,metroOutline:Colors.grey,
  textPrimary:Colors.black,textPassed:Colors.grey,textUpcoming:Colors.grey,
  accent:Colors.orange,accentFg:Colors.white,accentSoft:Colors.orangeAccent,
);

Finder _card(int index)=>find.byKey(ValueKey('showcase-platform-$index'));
bool _contains(WidgetTester tester,int index,String text)=>
    find.descendant(of:_card(index),matching:find.text(text)).evaluate().isNotEmpty;
int _cardFor(WidgetTester tester,String label)=>
    List.generate(3,(i)=>i).singleWhere((i)=>_contains(tester,i,label));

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
      // At the instant collapse starts, every visual begins reversing.
      expect(SyncShowcaseC2.updated(i,5700),isFalse);
      expect(SyncShowcaseC2.progress(i,5700),closeTo(.72,1e-9));
      expect(SyncShowcaseC2.confirmed(i,5700),1);
      expect(SyncShowcaseC2.progress(i,5860),inExclusiveRange(.35,.72));
      expect(SyncShowcaseC2.confirmed(i,5860),inExclusiveRange(0,1));
      expect(SyncShowcaseC2.expanded(5860),inExclusiveRange(0,1));
      expect(SyncShowcaseC2.progress(i,6320),closeTo(.35,1e-9));
      expect(SyncShowcaseC2.confirmed(i,6020),0);
      expect(SyncShowcaseC2.progress(i,6800),closeTo(.35,1e-9));
      expect(SyncShowcaseC2.confirmed(i,6800),0);
      expect(SyncShowcaseC2.updated(i,6200),isFalse);
      expect(SyncShowcaseC2.offset(i,6800),SyncShowcaseC2.offset(i,0));
    }
  });

  test('current platform stays in front; peer order may be reversed',(){
    for(final (platform,expected) in [('ios','ios'),('ipad','ios'),('android','android'),('web','web'),('harmonyos','harmonyos'),('wechat','wechat'),('windows','web')]){
      final a=SyncShowcaseC2.platformsFor(platform,reversePeers:false);
      final b=SyncShowcaseC2.platformsFor(platform,reversePeers:true);
      expect(a.last,expected);
      expect(b.last,expected);
      expect(a.length,3);
      expect(a.toSet().length,3);
      if (expected == 'harmonyos' || expected == 'wechat') {
        expect(a.toSet(), {expected, 'ios', 'android'});
      } else {
        expect(a.toSet(), {'ios', 'android', 'web'});
      }
      expect(a.take(2).toList(),b.take(2).toList().reversed.toList());
    }
  });

  testWidgets('C2 runtime advances by device and pauses in background', (tester) async {
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:SyncShowcase(
      tokens:_tokens,completedCount:999,totalCount:999,currentPlatform:'web'))));
    expect(_contains(tester,2,'Web'),isTrue);
    final web=_cardFor(tester,'Web'),android=_cardFor(tester,'Android'),iphone=_cardFor(tester,'iPhone');
    expect(find.text('How sync works · Example'),findsOneWidget);
    expect(find.text('008 · A New Job'),findsNWidgets(3));
    expect(find.text('999'),findsNothing);
    await tester.pump(const Duration(milliseconds:650));
    await tester.pump();
    await tester.pump(const Duration(milliseconds:800));
    expect(_contains(tester,web,'72%'),isTrue);
    expect(_contains(tester,android,'35%'),isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds:4));
    expect(_contains(tester,android,'35%'),isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds:700));
    expect(_contains(tester,android,'72%'),isTrue);
    expect(_contains(tester,iphone,'35%'),isTrue);
    await tester.pump(const Duration(milliseconds:550));
    expect(_contains(tester,iphone,'72%'),isTrue);
    await tester.pump(const Duration(milliseconds:620));
    await tester.pump(const Duration(milliseconds:16));
    await tester.pump(const Duration(milliseconds:2380));
    await tester.pump();
    expect(_contains(tester,web,'35%'),isTrue);
    expect(_contains(tester,android,'35%'),isTrue);
    expect(_contains(tester,iphone,'35%'),isTrue);
    await tester.pump(const Duration(milliseconds:501));
    expect(_contains(tester,web,'35%'),isTrue);
    await tester.pump(const Duration(milliseconds:600));
    await tester.pump(const Duration(milliseconds:650));
    await tester.pump();
    await tester.pump(const Duration(milliseconds:800));
    expect(_contains(tester,web,'72%'),isTrue);
    expect(_contains(tester,android,'35%'),isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds:8));
  });

  testWidgets('HarmonyOS uses its own mark on the front card', (tester) async {
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:SyncShowcase(
      tokens:_tokens,completedCount:0,totalCount:335,currentPlatform:'harmonyos'))));
    expect(_contains(tester,2,'HarmonyOS'),isTrue);
    expect(find.text('iPhone'),findsOneWidget);
    expect(find.text('Android'),findsOneWidget);
    expect(find.text('Web'),findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reduced motion displays a stable completed example', (tester) async {
    await tester.pumpWidget(MaterialApp(home:MediaQuery(
      data:const MediaQueryData(size:Size(430,880),disableAnimations:true),
      child:SyncShowcase(tokens:_tokens,completedCount:0,totalCount:335,currentPlatform:'ios'))));
    expect(_contains(tester,2,'iPhone'),isTrue);
    expect(find.text('72%'),findsNWidgets(3));
    await tester.pump(const Duration(seconds:8));
    expect(find.text('72%'),findsNWidgets(3));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
