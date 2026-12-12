import 'dart:async';
import 'dart:ui' show FontFeature;
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'sync_theme.dart';
import '../../services/sync/sync_presentation.dart';

const _platformLabels={'ios':'iPhone','android':'Android','web':'Web',
  'harmonyos':'HarmonyOS','wechat':'Mini Program'};

/// Generic illustrative platform symbols, not device identities.
/// The same marks are used for real devices in the separate result view.
class SyncPlatformMark extends StatelessWidget{
  const SyncPlatformMark(this.platform,{super.key,required this.color,this.size=18});
  final String platform;
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context)=>CustomPaint(size:Size.square(size),painter:_PlatformPainter(syncPlatformIcon(platform),color));
}
class _PlatformPainter extends CustomPainter{
  const _PlatformPainter(this.platform,this.color);
  final String platform;
  final Color color;
  @override
  void paint(Canvas c,Size size){
    c.save();c.scale(size.width/24,size.height/24);
    final p=Paint()..color=color..strokeWidth=1.65..style=PaintingStyle.stroke..strokeCap=StrokeCap.round..strokeJoin=StrokeJoin.round;
    if(platform=='web'){
      c.drawCircle(const Offset(12,12),9,p);c.drawOval(const Rect.fromLTWH(8,3,8,18),p);c.drawLine(const Offset(3,12),const Offset(21,12),p);
    }else if(platform=='apple'){
      final apple=Path()..moveTo(12,8)..cubicTo(8,5,4,8,4.8,13)..cubicTo(5.4,17,8,21,10.4,20)..cubicTo(12,19.2,12.5,19.2,14,20)..cubicTo(16.4,21,18.5,17,19.2,14.5)..cubicTo(15.2,12.4,16.8,8.8,18.4,8.5)..cubicTo(15.6,6,13.7,7.2,12,8)..close();
      c.drawPath(apple,p);
      c.drawPath(Path()..moveTo(12,6)..quadraticBezierTo(12,2,16,2)..quadraticBezierTo(16,6,12,6),p);
    }else if(platform=='android'){
      c.drawPath(Path()..moveTo(4,16)..lineTo(4,13)..arcTo(const Rect.fromLTWH(4,5,16,16),math.pi,math.pi,false)..lineTo(20,16)..close(),p);
      c.drawLine(const Offset(8,6),const Offset(6,3),p);c.drawLine(const Offset(16,6),const Offset(18,3),p);
      final fill=Paint()..color=color;c.drawCircle(const Offset(8.5,11.5),.8,fill);c.drawCircle(const Offset(15.5,11.5),.8,fill);
    }else if(platform=='harmonyos'){
      c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(2,2,20,20),const Radius.circular(5)),p);
      // Keep the original 24 x 24 frame. Leave a clear counter in O and
      // space between both curves in S even at the 17px showcase size.
      p.strokeWidth = 1.5;
      final hmos = Path()
        ..moveTo(5.5, 5.5)..lineTo(5.5, 10.75)
        ..moveTo(5.5, 8.1)..lineTo(10.25, 8.1)
        ..moveTo(10.25, 5.5)..lineTo(10.25, 10.75)
        ..moveTo(13.5, 10.75)..lineTo(13.5, 5.5)
        ..lineTo(16, 8.25)..lineTo(18.5, 5.5)..lineTo(18.5, 10.75)
        ..addOval(const Rect.fromLTRB(5.5, 13.4, 10.25, 18.8))
        ..moveTo(18.2, 14)
        ..cubicTo(16.9, 12.9, 13.65, 13.2, 13.65, 14.65)
        ..cubicTo(13.65, 16.6, 18.5, 15.35, 18.5, 17.4)
        ..cubicTo(18.5, 19.05, 15.15, 19.35, 13.55, 18.15);
      c.drawPath(hmos, p);
    }else{
      c.drawCircle(const Offset(12,12),9,p);
      c.drawPath(Path()..moveTo(8,10)..cubicTo(4,11,6,16,9,16)..cubicTo(12,16,12,13,12,10)..cubicTo(12,5,19,7,18,10)..quadraticBezierTo(17,12,15,12),p);
    }
    c.restore();
  }
  @override
  bool shouldRepaint(covariant _PlatformPainter oldDelegate)=>oldDelegate.platform!=platform||oldDelegate.color!=color;
}

/// C2 local illustration timeline. No connection to SyncEngine or persisted progress.
abstract final class SyncShowcaseC2 {
  static const cycleMs=6800;
  static const expandMs=650, collapseMs=5700, resetMs=collapseMs;
  static const updateMs=[2700,2150,1450];
  static const curve=Cubic(.22,1,.36,1);
  static const stageWidth=290.0,stageHeight=254.0,cardWidth=228.0,cardHeight=104.0;
  /// Back-to-front stack order. Known hosts use their own mark in front.
  static List<String> platformsFor(String platform,{required bool reversePeers}){
    final current=switch(platform){
      'ios'||'ipad'=>'ios','android'=>'android','harmonyos'||'ohos'=>'harmonyos',
      'wechat'=>'wechat',_=>'web'};
    final peers=current=='ios'?['android','web']:
      current=='android'?['ios','web']:['ios','android'];
    if(reversePeers){final first=peers[0];peers[0]=peers[1];peers[1]=first;}
    return [...peers,current];
  }
  static int timingIndex(String platform)=>switch(platform){'ios'=>0,'android'=>1,_=>2};
  static double ease(double value)=>curve.transform(value.clamp(0.0,1.0).toDouble());
  static double expanded(double ms)=>ms<collapseMs?ease((ms-expandMs)/620):1-ease((ms-collapseMs)/620);
  static bool updated(int index,double ms)=>ms>=updateMs[index]&&ms<resetMs;
  static double progress(int index,double ms){
    final v=ms<resetMs?ease((ms-updateMs[index])/620):1-ease((ms-resetMs)/620);
    return .35+.37*v;
  }
  static double confirmed(int index,double ms)=>ms<resetMs?ease((ms-updateMs[index])/320):1-ease((ms-resetMs)/320);
  static String status(double ms)=>ms>=2700&&ms<resetMs?'All devices in sync':ms>=1450&&ms<2700?'Progress syncing':'Progress across devices';
  static Offset offset(int index,double ms)=>Offset.lerp(
    const [Offset(-20,-35),Offset(0,-15),Offset(20,5)][index],
    const [Offset(-25,-66),Offset(0,0),Offset(25,66)][index],expanded(ms))!;
  static double scale(int index,double ms)=>[.91,.96,1.0][index]+(index==0 ? .01 : 0)*expanded(ms);
}

/// Exactly three illustrative cards. Actual progress is displayed by the
/// parent header only, not copied into this demo or into real device status.
class SyncShowcase extends StatefulWidget{
  const SyncShowcase({super.key,required this.tokens,required this.completedCount,required this.totalCount,required this.currentPlatform});
  final SyncPaletteTokens tokens;
  final String currentPlatform;
  // Kept for source compatibility. Neither value is used in this illustration.
  final int completedCount,totalCount;
  @override
  State<SyncShowcase> createState()=>_SyncShowcaseState();
}
class _SyncShowcaseState extends State<SyncShowcase> with SingleTickerProviderStateMixin,WidgetsBindingObserver{
  late final AnimationController _motion=AnimationController(vsync:this,duration:const Duration(milliseconds:SyncShowcaseC2.cycleMs));
  late List<String> _cardPlatforms;
  bool _enabled=false,_foreground=true,_reduced=false;
  Timer? _pause;
  int _epoch=0;
  double get _ms=>_motion.value*SyncShowcaseC2.cycleMs;
  @override
  void initState(){super.initState();
    _cardPlatforms=SyncShowcaseC2.platformsFor(widget.currentPlatform,reversePeers:math.Random().nextBool());
    WidgetsBinding.instance.addObserver(this);
    final state=WidgetsBinding.instance.lifecycleState;_foreground=state==null||state==AppLifecycleState.resumed;}
  @override
  void didUpdateWidget(covariant SyncShowcase oldWidget){
    super.didUpdateWidget(oldWidget);
    if(oldWidget.currentPlatform!=widget.currentPlatform){
      _cardPlatforms=SyncShowcaseC2.platformsFor(widget.currentPlatform,reversePeers:math.Random().nextBool());
    }
  }
  @override
  void didChangeDependencies(){
    super.didChangeDependencies();
    final reduced=MediaQuery.disableAnimationsOf(context);
    final enabled=!reduced&&TickerMode.of(context);
    if(enabled==_enabled&&reduced==_reduced)return;
    _enabled=enabled;_reduced=reduced;_schedule();
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state){
    final next=state==AppLifecycleState.resumed;
    if(next==_foreground)return;
    _foreground=next;_schedule();
  }
  void _schedule(){
    final epoch=++_epoch;
    _pause?.cancel();_pause=null;_motion.stop();
    if(_reduced){_motion.value=4000/SyncShowcaseC2.cycleMs;return;}
    if(!_enabled||!_foreground)return;
    _advance(epoch);
  }
  void _advance(int epoch){
    if(!mounted||epoch!=_epoch||!_enabled||!_foreground)return;
    var ms=_ms.round();
    if(ms>=SyncShowcaseC2.cycleMs){_motion.value=0;ms=0;}
    // Stop the ticker in the two still holds; the cycle remains 6.8 seconds.
    final holdEnd=ms<650?650:ms>=3320&&ms<5700?5700:null;
    if(holdEnd!=null){
      _pause=Timer(Duration(milliseconds:holdEnd-ms),(){
        if(!mounted||epoch!=_epoch)return;
        _motion.value=holdEnd/SyncShowcaseC2.cycleMs;_advance(epoch);
      });return;
    }
    final end=ms<3320?3320:SyncShowcaseC2.cycleMs;
    _motion.animateTo(end/SyncShowcaseC2.cycleMs,duration:Duration(milliseconds:end-ms),curve:Curves.linear)
      .whenCompleteOrCancel((){if(mounted&&epoch==_epoch&&_ms.round()==end)_advance(epoch);});
  }
  @override
  void dispose(){_epoch++;WidgetsBinding.instance.removeObserver(this);_pause?.cancel();_motion.dispose();super.dispose();}
  @override
  Widget build(BuildContext context){
    final t=widget.tokens;
    final media=MediaQuery.of(context);
    return Container(key:const ValueKey('sync_showcase'),padding:const EdgeInsets.fromLTRB(12,10,12,15),
      child:Column(mainAxisSize:MainAxisSize.min,children:[
        Text('How sync works · Example',style:TextStyle(color:t.textSecondary,fontSize:10.5,fontWeight:FontWeight.w600)),
        Semantics(label:'Illustration: the same example lesson advances from 35 to 72 percent on ${_cardPlatforms.map((p)=>_platformLabels[p]).join(', ')}. Not your actual progress.',
          child:ExcludeSemantics(child:LayoutBuilder(builder:(ctx,c){
            // Reserve room for the surrounding modal, caption and actions.
            final available=math.max(200.0,media.size.height-media.padding.vertical-media.viewInsets.bottom-410);
            final scale=math.min(1.0,math.min(c.maxWidth/SyncShowcaseC2.stageWidth,available/SyncShowcaseC2.stageHeight));
            return SizedBox(key:const ValueKey('showcase-c2-stage'),
              width:SyncShowcaseC2.stageWidth*scale,height:SyncShowcaseC2.stageHeight*scale,
              child:FittedBox(fit:BoxFit.contain,child:SizedBox(width:SyncShowcaseC2.stageWidth,height:SyncShowcaseC2.stageHeight,
                child:AnimatedBuilder(animation:_motion,builder:(ctx,_){
                  final ms=_ms;
                  return Stack(alignment:Alignment.center,clipBehavior:Clip.hardEdge,children:[
                    for(var i=0;i<3;i++) Transform.translate(
                      offset:SyncShowcaseC2.offset(i,ms)+const Offset(0,-5),
                      child:Transform.scale(scale:SyncShowcaseC2.scale(i,ms),child:_courseCard(i,ms,t)),
                    ),
                  ]);
                }),
              )));
          }))),
        ExcludeSemantics(child:AnimatedBuilder(animation:_motion,builder:(ctx,_)=>SizedBox(height:25,child:Row(mainAxisAlignment:MainAxisAlignment.center,children:[
          Container(width:5,height:5,decoration:BoxDecoration(shape:BoxShape.circle,color:t.accent)),
          const SizedBox(width:5),
          Text(SyncShowcaseC2.status(_ms),style:TextStyle(fontSize:10,fontWeight:FontWeight.w600,color:t.accent)),
        ])))),
        const SizedBox(height:3),
        Text('Pick up where you left off.',style:TextStyle(color:t.textPrimary,fontSize:14,fontWeight:FontWeight.w800)),
        const SizedBox(height:5),
        Text('Sync your progress across devices.\nNo account needed.',textAlign:TextAlign.center,style:TextStyle(color:t.textSecondary,fontSize:11,height:1.6)),
      ]));
  }
  Widget _courseCard(int i,double ms,SyncPaletteTokens t){
    final platform=_cardPlatforms[i],timingIndex=SyncShowcaseC2.timingIndex(platform);
    final check=SyncShowcaseC2.confirmed(timingIndex,ms),updated=SyncShowcaseC2.updated(timingIndex,ms);
    return Container(key:ValueKey('showcase-platform-$i'),width:SyncShowcaseC2.cardWidth,height:SyncShowcaseC2.cardHeight,
      padding:const EdgeInsets.symmetric(horizontal:12,vertical:10),
      decoration:BoxDecoration(color:t.cardFill,borderRadius:BorderRadius.circular(15),
        border:Border.all(color:Color.lerp(t.border,t.accent,check)!),
        boxShadow:[BoxShadow(color:Colors.black.withValues(alpha:t.isDark ? .35 : .09),blurRadius:15,offset:const Offset(0,5))]),
      child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Row(children:[
          SyncPlatformMark(platform,color:t.textSecondary,size:15),const SizedBox(width:6),
          Expanded(child:Text(_platformLabels[platform]!,style:TextStyle(fontSize:10,fontWeight:FontWeight.w600,color:t.textSecondary))),
          Opacity(opacity:check,child:Transform.scale(scale:_reduced?1:.6+.4*check,child:Container(width:17,height:17,
            decoration:BoxDecoration(shape:BoxShape.circle,color:t.accentSoft),
            child:Icon(Icons.check_rounded,color:t.accent,size:11)))),
        ]),
        const SizedBox(height:5),
        Text('008 · A New Job',maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:13,fontWeight:FontWeight.w700,color:t.textPrimary,height:1.15)),
        const SizedBox(height:9),
        SizedBox(height:4,child:ClipRRect(borderRadius:BorderRadius.circular(3),child:Stack(fit:StackFit.expand,children:[
          ColoredBox(color:t.folderBackFill),
          Transform.scale(scaleX:SyncShowcaseC2.progress(timingIndex,ms),alignment:Alignment.centerLeft,child:DecoratedBox(
            decoration:BoxDecoration(color:t.accent,borderRadius:BorderRadius.circular(3)))),
        ]))),
        const SizedBox(height:6),
        Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[
          Text(updated?'05:46 / 08:00':'02:48 / 08:00',style:TextStyle(fontSize:9.5,color:t.textSecondary,fontFeatures:const [FontFeature.tabularFigures()])),
          Text(updated?'72%':'35%',style:TextStyle(fontSize:9.5,color:t.textSecondary,fontFeatures:const [FontFeature.tabularFigures()])),
        ]),
      ]),
    );
  }
}

/// A one-shot illustration driven only by the result projection. No timer
/// decides success and no demo platform is shown as a connected device.
class PairCompletionMark extends StatefulWidget{
  const PairCompletionMark({super.key,required this.phase,required this.tokens});
  final PairFeedback phase;
  final SyncPaletteTokens tokens;
  @override
  State<PairCompletionMark> createState()=>_PairCompletionMarkState();
}
class _PairCompletionMarkState extends State<PairCompletionMark> with SingleTickerProviderStateMixin{
  late final AnimationController _motion=AnimationController(vsync:this,value:1,duration:const Duration(milliseconds:550));
  bool _played=false;
  @override
  void didChangeDependencies(){super.didChangeDependencies();_update();}
  @override
  void didUpdateWidget(covariant PairCompletionMark oldWidget){super.didUpdateWidget(oldWidget);if(widget.phase!=oldWidget.phase)_update();}
  void _update(){
    if(widget.phase!=PairFeedback.completed){_motion.stop();_motion.value=1;return;}
    if(MediaQuery.disableAnimationsOf(context)){_played=true;_motion.stop();_motion.value=1;return;}
    if(_played)return;_played=true;
    _motion.forward(from:0);
  }
  @override
  void dispose(){_motion.dispose();super.dispose();}
  @override
  Widget build(BuildContext context){
    final t=widget.tokens;
    return SizedBox(width:54,height:54,child:AnimatedBuilder(animation:_motion,builder:(ctx,_)=>CustomPaint(
      painter:_CompletionPainter(widget.phase,Curves.easeOutCubic.transform(_motion.value),t))));
  }
}
class _CompletionPainter extends CustomPainter{
  const _CompletionPainter(this.phase,this.progress,this.t);
  final PairFeedback phase;
  final double progress;
  final SyncPaletteTokens t;
  @override
  void paint(Canvas c,Size size){
    final center=size.center(Offset.zero);
    final successful=phase==PairFeedback.completed||phase==PairFeedback.alreadyConnected;
    final color=successful?t.accent:phase==PairFeedback.pending||phase==PairFeedback.unknown||phase==PairFeedback.disconnected?t.warning:t.textSecondary;
    final pen=Paint()..color=color..strokeWidth=2.5..style=PaintingStyle.stroke..strokeCap=StrokeCap.round..strokeJoin=StrokeJoin.round;
    c.drawCircle(center,24,Paint()..color=color.withValues(alpha:.10));
    if(successful){
      c.drawCircle(center,23,pen);
      final path=Path()..moveTo(center.dx-10,center.dy)..lineTo(center.dx-2,center.dy+8)..lineTo(center.dx+12,center.dy-7);
      final metric=path.computeMetrics().first;c.drawPath(metric.extractPath(0,metric.length*progress),pen);
    }else{
      c.drawCircle(center,23,pen);
      if(phase==PairFeedback.pending||phase==PairFeedback.unknown||phase==PairFeedback.disconnected){
        c.drawLine(center-const Offset(0,9),center+const Offset(0,3),pen);c.drawCircle(center+const Offset(0,10),1.3,Paint()..color=color);
      }else{c.drawArc(Rect.fromCircle(center:center,radius:11),-math.pi/2,math.pi*1.4,false,pen);}
    }
  }
  @override
  bool shouldRepaint(covariant _CompletionPainter oldDelegate)=>oldDelegate.phase!=phase||oldDelegate.progress!=progress||oldDelegate.t!=t;
}
