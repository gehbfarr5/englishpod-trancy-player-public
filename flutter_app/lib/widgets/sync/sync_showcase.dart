import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'sync_theme.dart';
import '../../services/sync/sync_presentation.dart';

const _platforms=['web','ios','android','harmonyos','wechat'];
const _labels=['Web','iPhone','Android','HarmonyOS','Mini Program'];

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
      c.drawPath(Path()..moveTo(6,8)..lineTo(6,16)..moveTo(6,12)..lineTo(10,12)..moveTo(10,8)..lineTo(10,16)..moveTo(13,16)..lineTo(13,8)..lineTo(16,12)..lineTo(19,8)..lineTo(19,16),p);
    }else{
      c.drawCircle(const Offset(12,12),9,p);
      c.drawPath(Path()..moveTo(8,10)..cubicTo(4,11,6,16,9,16)..cubicTo(12,16,12,13,12,10)..cubicTo(12,5,19,7,18,10)..quadraticBezierTo(17,12,15,12),p);
    }
    c.restore();
  }
  @override
  bool shouldRepaint(covariant _PlatformPainter oldDelegate)=>oldDelegate.platform!=platform||oldDelegate.color!=color;
}

/// An explicitly illustrative, local-only demo. It does not start or report
/// a sync request. The sample count is the real local course count.
class SyncShowcase extends StatefulWidget{
  const SyncShowcase({super.key,required this.tokens,required this.completedCount,required this.totalCount});
  final SyncPaletteTokens tokens;
  final int completedCount,totalCount;
  @override
  State<SyncShowcase> createState()=>_SyncShowcaseState();
}
class _SyncShowcaseState extends State<SyncShowcase> with SingleTickerProviderStateMixin,WidgetsBindingObserver{
  late final AnimationController _motion=AnimationController(vsync:this,duration:const Duration(milliseconds:1600));
  bool _enabled=false,_foreground=true;
  Timer? _pause;
  @override
  void initState(){super.initState();WidgetsBinding.instance.addObserver(this);}
  @override
  void didChangeDependencies(){super.didChangeDependencies();final next=!MediaQuery.disableAnimationsOf(context)&&TickerMode.of(context);
    if(next!=_enabled){_enabled=next;_schedule();}}
  @override
  void didChangeAppLifecycleState(AppLifecycleState state){_foreground=state==AppLifecycleState.resumed;_schedule();}
  void _schedule(){
    _pause?.cancel();_motion.stop();
    if(!_enabled||!_foreground){_motion.value=0;return;}
    _motion.forward(from:0).whenCompleteOrCancel((){
      if(mounted&&_enabled&&_foreground&&_motion.value==1)_pause=Timer(const Duration(milliseconds:2200),_schedule);
    });
  }
  @override
  void dispose(){WidgetsBinding.instance.removeObserver(this);_pause?.cancel();_motion.dispose();super.dispose();}
  @override
  Widget build(BuildContext context){
    final t=widget.tokens;
    return Container(key:const ValueKey('sync_showcase'),padding:const EdgeInsets.fromLTRB(12,10,12,10),
      decoration:BoxDecoration(color:t.surfaceInset,borderRadius:BorderRadius.circular(16),border:Border.all(color:t.border)),
      child:Column(mainAxisSize:MainAxisSize.min,children:[
        Text('How sync works',style:TextStyle(color:t.textSecondary,fontSize:10.5,fontWeight:FontWeight.w700)),
        SizedBox(height:132,child:LayoutBuilder(builder:(ctx,c){
          final width=(c.maxWidth-38).clamp(100.0,250.0).toDouble();
          return AnimatedBuilder(animation:_motion,builder:(ctx,_){
            final pulse=math.sin(math.pi*_motion.value);
            // Expose each card's leading icon and name at rest, not just its border.
            return Stack(alignment:Alignment.topCenter,children:[
              for(var i=0;i<5;i++)
                Transform.translate(offset:Offset((i-2)*4*pulse,i*23.0),
                  child:Container(key:ValueKey('showcase-platform-$i'),width:width,height:38,
                    padding:const EdgeInsets.symmetric(horizontal:10),
                    decoration:BoxDecoration(color:t.cardFill,borderRadius:BorderRadius.circular(11),border:Border.all(color:t.border)),
                    child:Row(children:[
                      Align(alignment:Alignment.topCenter,child:Padding(padding:const EdgeInsets.only(top:3),child:SyncPlatformMark(_platforms[i],color:t.accent,size:16))),
                      const SizedBox(width:8),
                      Expanded(child:Align(alignment:Alignment.topLeft,child:Padding(padding:const EdgeInsets.only(top:5),child:Text(_labels[i],maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(color:t.textPrimary,fontSize:11,fontWeight:FontWeight.w700))))),
                      Align(alignment:Alignment.topCenter,child:Padding(padding:const EdgeInsets.only(top:5),child:Text('${widget.completedCount} / ${widget.totalCount}',style:TextStyle(color:t.textSecondary,fontSize:10)))),
                    ]),
                  )),
            ]);
          });
        })),
        Text('Pick up where you left off.',style:TextStyle(color:t.textPrimary,fontSize:12,fontWeight:FontWeight.w700)),
        Text('Sync across devices. No account needed.',textAlign:TextAlign.center,style:TextStyle(color:t.textSecondary,fontSize:11)),
      ]));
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
