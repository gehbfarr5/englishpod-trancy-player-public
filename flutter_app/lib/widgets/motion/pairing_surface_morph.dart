import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'motion_tokens.dart';

/// The same keyed surface moves between the entry control and the actual
/// destination. Layout and hit targets remain at their real destination.
class PairingSurfaceMorph extends StatefulWidget {
  const PairingSurfaceMorph({super.key,required this.stage,required this.child,
    required this.surface,required this.border,required this.desktop,this.onSettled});
  final String stage;
  final Widget child;
  final Color surface,border;
  final bool desktop;
  final VoidCallback? onSettled;
  @override
  State<PairingSurfaceMorph> createState()=>PairingSurfaceMorphState();
}

class PairingSurfaceMorphState extends State<PairingSurfaceMorph> with SingleTickerProviderStateMixin {
  late final AnimationController _animation=AnimationController(vsync:this,value:1);
  Rect? _source;
  final _surfaceKey=GlobalKey();
  int _epoch=0;

  @override
  void initState(){
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_){if(mounted&&_source==null&&_animation.value==1)widget.onSettled?.call();});
  }

  void capture(){
    final render=_surfaceKey.currentContext?.findRenderObject();
    if(render is _RenderPairingMorph&&render.attached&&render.hasSize){
      _source=render.paintedRect();
    }
  }

  @override
  void didUpdateWidget(covariant PairingSurfaceMorph oldWidget){
    super.didUpdateWidget(oldWidget);
    if(widget.stage==oldWidget.stage)return;
    final epoch=++_epoch;
    _animation.stop();
    if(_source==null||MediaQuery.disableAnimationsOf(context)){
      _source=null;_animation.value=1;
      WidgetsBinding.instance.addPostFrameCallback((_){if(mounted&&epoch==_epoch)widget.onSettled?.call();});
      return;
    }
    _animation.duration=Duration(milliseconds:widget.desktop?320:480);
    _animation.value=0;
    _animation.forward().whenCompleteOrCancel((){
      if(!mounted||epoch!=_epoch||_animation.value!=1)return;
      setState(()=>_source=null);
      widget.onSettled?.call();
    });
  }
  @override
  void dispose(){_epoch++;_animation.dispose();super.dispose();}
  @override
  Widget build(BuildContext context)=>AnimatedBuilder(
    animation:_animation,child:widget.child,
    builder:(ctx,child)=>_PairingMorphPaint(
      key:_surfaceKey,source:_source,progress:MotionTokens.continuous.transform(_animation.value),
      surface:widget.surface,border:widget.border,child:child!,
    ),
  );
}

class _PairingMorphPaint extends SingleChildRenderObjectWidget {
  const _PairingMorphPaint({super.key,required this.source,required this.progress,required this.surface,required this.border,required super.child});
  final Rect? source;
  final double progress;
  final Color surface,border;
  @override
  _RenderPairingMorph createRenderObject(BuildContext context)=>_RenderPairingMorph(source,progress,surface,border);
  @override
  void updateRenderObject(BuildContext context,_RenderPairingMorph renderObject){
    renderObject.update(source,progress,surface,border);
  }
}

class _RenderPairingMorph extends RenderProxyBox {
  _RenderPairingMorph(this.source,this.progress,this.surface,this.border);
  Rect? source;
  double progress;
  Color surface,border;
  void update(Rect? s,double p,Color c,Color b){
    source=s;progress=p;surface=c;border=b;markNeedsPaint();
  }
  Rect paintedRect(){
    final target=localToGlobal(Offset.zero)&size;
    return source==null?target:Rect.lerp(source,target,progress)!;
  }
  @override
  void paint(PaintingContext context,Offset offset){
    if(source==null||progress>=1||size.isEmpty){super.paint(context,offset);return;}
    final target=localToGlobal(Offset.zero)&size;
    final rect=Rect.lerp(source,target,progress)!;
    final delta=rect.topLeft-target.topLeft;
    final moving=(offset+delta)&rect.size;
    final shell=RRect.fromRectAndRadius(moving,Radius.circular(12+4*progress));
    final content=((progress-.45)/.55).clamp(0.0,1.0).toDouble();
    context.canvas.drawRRect(shell,Paint()..color=surface.withValues(alpha:surface.a*(1-content)));
    context.canvas.drawRRect(shell,Paint()..style=PaintingStyle.stroke..strokeWidth=1..color=border.withValues(alpha:border.a*(1-content)));
    if(content>0){
      final matrix = Matrix4.identity()
        ..translateByDouble(delta.dx, delta.dy, 0, 1)
        ..scaleByDouble(rect.width / size.width, rect.height / size.height, 1, 1);
      context.pushTransform(needsCompositing,offset,matrix,(ctx,o){
        ctx.pushOpacity(o,(content*255).round(),(ctx,o)=>super.paint(ctx,o));
      });
    }
  }
}
