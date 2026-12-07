import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'motion_tokens.dart';

/// A stable keyed row, laid out at its actual destination. Motion is limited
/// to paint translation and clipping, never animated layout dimensions.
class DeviceRowMotion extends StatefulWidget {
  const DeviceRowMotion({super.key,required this.revision,required this.expanded,
    required this.desktop,required this.child,this.details});
  final int revision;
  final bool expanded,desktop;
  final Widget child;
  final Widget? details;
  @override
  State<DeviceRowMotion> createState()=>DeviceRowMotionState();
}

class DeviceRowMotionState extends State<DeviceRowMotion> with SingleTickerProviderStateMixin {
  late final AnimationController _motion=AnimationController(vsync:this,value:1);
  final _paintKey=GlobalKey();
  Rect? _source;
  void capture(){
    final r=_paintKey.currentContext?.findRenderObject();
    if(r is _RowPaint&&r.attached&&r.hasSize)_source=r.currentRect();
  }
  @override
  void didUpdateWidget(covariant DeviceRowMotion oldWidget){
    super.didUpdateWidget(oldWidget);
    if(oldWidget.revision==widget.revision)return;
    _motion.stop();
    final reduced=MediaQuery.disableAnimationsOf(context);
    if(reduced||_source==null){_source=null;_motion.value=1;return;}
    final changing=widget.expanded!=oldWidget.expanded;
    _motion.duration=Duration(milliseconds:changing?(widget.desktop?250:380):(widget.desktop?185:280));
    _motion.forward(from:0);
  }
  @override
  void dispose(){_motion.dispose();super.dispose();}
  @override
  Widget build(BuildContext context)=>AnimatedBuilder(animation:_motion,builder:(ctx,_){
    final p=MotionTokens.continuous.transform(_motion.value);
    final detailsOpacity=MediaQuery.disableAnimationsOf(context)?1.0:((p-.45)/.55).clamp(0.0,1.0).toDouble();
    return _RowPaintWidget(key:_paintKey,source:_source,progress:p,child:Column(
      mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,
      children:[widget.child,if(widget.details!=null) Opacity(opacity:detailsOpacity,child:widget.details!)],
    ));
  });
}

class _RowPaintWidget extends SingleChildRenderObjectWidget{
  const _RowPaintWidget({super.key,required this.source,required this.progress,required super.child});
  final Rect? source;
  final double progress;
  @override
  _RowPaint createRenderObject(BuildContext context)=>_RowPaint(source,progress);
  @override
  void updateRenderObject(BuildContext context,_RowPaint renderObject){renderObject.update(source,progress);}
}

class _RowPaint extends RenderProxyBox{
  _RowPaint(this.source,this.progress);
  Rect? source;
  double progress;
  void update(Rect? s,double p){source=s;progress=p;markNeedsPaint();}
  Rect currentRect(){
    final target=localToGlobal(Offset.zero)&size;
    return source==null?target:Rect.lerp(source,target,progress)!;
  }
  @override
  void paint(PaintingContext context,Offset offset){
    if(source==null||progress>=1||size.isEmpty){super.paint(context,offset);return;}
    final target=localToGlobal(Offset.zero)&size;
    final rect=currentRect();
    final delta=rect.topLeft-target.topLeft;
    // Clip reveals the new confirmation region without scaling the device name.
    context.pushClipRect(needsCompositing,offset,delta&rect.size,(ctx,o){
      ctx.pushTransform(needsCompositing,o,Matrix4.translationValues(delta.dx,delta.dy,0),(ctx,o)=>super.paint(ctx,o));
    },clipBehavior:Clip.hardEdge);
  }
}
