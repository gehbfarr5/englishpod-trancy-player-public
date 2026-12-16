import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../optical_capsule.dart';
import 'motion_tokens.dart';

/// The origin is measured from the real capsule, not a hard-coded screen coordinate.
class ProgressCapsuleOrigin {
  const ProgressCapsuleOrigin({required this.surface,required this.label,
    required this.viewport,required this.text,required this.textStyle,
    this.dot,this.dotColor});
  final Rect surface,label;
  final Rect? dot;
  final Color? dotColor;
  final Size viewport;
  final String text;
  final TextStyle textStyle;
}

Rect? measuredCapsuleRect(GlobalKey key){
  final r=key.currentContext?.findRenderObject();
  if(r is! RenderBox||!r.attached||!r.hasSize)return null;
  final a=r.localToGlobal(Offset.zero),b=r.localToGlobal(Offset(r.size.width,r.size.height));
  if(!a.dx.isFinite||!a.dy.isFinite||!b.dx.isFinite||!b.dy.isFinite)return null;
  final rect=Rect.fromPoints(a,b);
  return rect.isEmpty?null:rect;
}

class ProgressCapsuleMorph extends StatelessWidget {
  const ProgressCapsuleMorph({super.key,required this.animation,required this.origin,
    required this.labelKey,required this.dotKey,required this.fill,required this.sourceFill,
    required this.border,required this.targetRadius,required this.targetTextStyle,
    this.targetDotColor,
    required this.child});
  final Animation<double> animation;
  final ProgressCapsuleOrigin origin;
  final GlobalKey labelKey,dotKey;
  final Color fill,sourceFill,border;
  final Color? targetDotColor;
  final double targetRadius;
  final TextStyle targetTextStyle;
  final Widget child;
  @override
  Widget build(BuildContext context){
    return AnimatedBuilder(animation:animation,child:child,builder:(ctx,child)=>
      _CapsulePaintWidget(origin:origin,labelKey:labelKey,dotKey:dotKey,
        progress:MotionTokens.continuous.transform(animation.value.clamp(0.0,1.0).toDouble()),
        fill:fill,sourceFill:sourceFill,border:border,targetRadius:targetRadius,targetTextStyle:targetTextStyle,targetDotColor:targetDotColor,child:child!));
  }
}

class _CapsulePaintWidget extends SingleChildRenderObjectWidget {
  const _CapsulePaintWidget({required this.origin,required this.labelKey,required this.dotKey,
    required this.progress,required this.fill,required this.sourceFill,required this.border,
    required this.targetRadius,required this.targetTextStyle,required this.targetDotColor,required super.child});
  final ProgressCapsuleOrigin origin;
  final GlobalKey labelKey,dotKey;
  final double progress,targetRadius;
  final Color fill,sourceFill,border;
  final Color? targetDotColor;
  final TextStyle targetTextStyle;
  @override
  _CapsulePaint createRenderObject(BuildContext context)=>_CapsulePaint(this);
  @override
  void updateRenderObject(BuildContext context,_CapsulePaint renderObject){renderObject.update(this);}
}

class _CapsulePaint extends RenderProxyBox {
  _CapsulePaint(this.spec);
  _CapsulePaintWidget spec;
  void update(_CapsulePaintWidget value){spec=value;markNeedsPaint();}
  @override
  void paint(PaintingContext context,Offset offset){
    final p=spec.progress;
    if(p>=1||size.isEmpty){super.paint(context,offset);return;}
    final target=localToGlobal(Offset.zero)&size;
    final moving=Rect.lerp(spec.origin.surface,target,p)!;
    final delta=moving.topLeft-target.topLeft;
    final local=(offset+delta)&moving.size;
    final radius=Radius.circular(spec.origin.surface.height/2+(spec.targetRadius-spec.origin.surface.height/2)*p);
    final shell=RRect.fromRectAndRadius(local,radius);
    context.canvas.drawRRect(shell,Paint()..color=Color.lerp(spec.sourceFill,spec.fill,p)!);
    context.canvas.drawRRect(shell,Paint()..style=PaintingStyle.stroke..strokeWidth=1..color=spec.border);
    final content=((p-.5)/.5).clamp(0.0,1.0).toDouble();
    if(content>0){
      final matrix = Matrix4.identity()
        ..translateByDouble(delta.dx, delta.dy, 0, 1)
        ..scaleByDouble(moving.width / size.width, moving.height / size.height, 1, 1);
      context.pushClipRRect(needsCompositing,offset,delta&moving.size,
        RRect.fromRectAndRadius(delta&moving.size,radius),(ctx,o){
          ctx.pushTransform(needsCompositing,o,matrix,(ctx,o){
            ctx.pushOpacity(o,(content*255).round(),(ctx,o)=>super.paint(ctx,o));
          });
        });
    }
    final labelTarget=measuredCapsuleRect(spec.labelKey);
    final end=labelTarget?.center??Offset(target.left+target.width/2,target.top+28);
    final center=Offset.lerp(spec.origin.label.center,end,p)!-target.topLeft+offset;
    final style=TextStyle.lerp(spec.origin.textStyle,spec.targetTextStyle,p)!;
    final text=TextPainter(text:TextSpan(text:spec.origin.text,style:style),
      textDirection:TextDirection.ltr,maxLines:1,textHeightBehavior:kOpticalCapsuleTextHeightBehavior)..layout(maxWidth:spec.origin.viewport.width);
    final labelAlpha=labelTarget==null?(1-p).clamp(0.0,1.0).toDouble():1.0;
    if(labelAlpha>0){
      if(labelAlpha<1)context.canvas.saveLayer(Rect.fromCenter(center:center,width:text.width+4,height:text.height+4),Paint()..color=Colors.white.withValues(alpha:labelAlpha));
      text.paint(context.canvas,center-Offset(text.width/2,text.height/2));
      if(labelAlpha<1)context.canvas.restore();
    }
    text.dispose();
    final dot=spec.origin.dot;
    if(dot!=null&&spec.origin.dotColor!=null){
      final endDot=measuredCapsuleRect(spec.dotKey);
      final point=Offset.lerp(dot.center,endDot?.center??end,p)!-target.topLeft+offset;
      final dotSize=dot.width+( (endDot?.width??dot.width)-dot.width)*p;
      final color=endDot==null?spec.origin.dotColor!.withValues(alpha:1-p):Color.lerp(spec.origin.dotColor,spec.targetDotColor??spec.origin.dotColor,p)!;
      context.canvas.drawCircle(point,dotSize/2,Paint()..color=color);
    }
  }
}
