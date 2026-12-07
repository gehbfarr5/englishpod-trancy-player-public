import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'motion_tokens.dart';

class DisclosureAction {
  final String id, label;
  final Key key;
  final bool destructive;
  const DisclosureAction(this.id, this.label, this.key, {this.destructive = false});
}

/// Measures the source in root-overlay coordinates. The surface is laid out
/// once at its final size; only its paint transform changes during disclosure.
Rect disclosureTarget(Rect source, Size viewport, EdgeInsets safe, int count) {
  final width = math.min(210.0, math.max(28.0, viewport.width-safe.horizontal-16));
  final height = math.min(42.0*(count+1)+16, math.max(28.0,viewport.height-safe.vertical-16));
  final left = (source.right-width).clamp(safe.left+8,math.max(safe.left+8,viewport.width-safe.right-8-width)).toDouble();
  final top = (source.bottom+height <= viewport.height-safe.bottom-8 ? source.top : source.bottom-height)
      .clamp(safe.top+8,math.max(safe.top+8,viewport.height-safe.bottom-8-height)).toDouble();
  return Rect.fromLTWH(left,top,width,height);
}

class DeviceDisclosure extends StatefulWidget {
  const DeviceDisclosure({super.key,required this.title,required this.actions,required this.onSelected,
    required this.surface,required this.sourceSurface,required this.border,required this.text,
    required this.muted,required this.warning,required this.enabled,required this.desktop});
  final String title;
  final List<DisclosureAction> actions;
  final Future<void> Function(String) onSelected;
  final Color surface,sourceSurface,border,text,muted,warning;
  final bool enabled,desktop;
  @override
  State<DeviceDisclosure> createState()=>_DeviceDisclosureState();
}

class _DeviceDisclosureState extends State<DeviceDisclosure> {
  final _anchor=GlobalKey();
  final _focus=FocusNode();
  bool _open=false;
  Future<void> _show() async {
    if(_open||!widget.enabled)return;
    final navigator=Navigator.of(context,rootNavigator:true);
    final overlay=navigator.overlay?.context.findRenderObject();
    final box=_anchor.currentContext?.findRenderObject();
    if(box is! RenderBox||overlay is! RenderBox||!box.hasSize)return;
    final source=box.localToGlobal(Offset.zero,ancestor:overlay)&box.size;
    final reduced=MediaQuery.disableAnimationsOf(context);
    final duration=Duration(milliseconds:reduced?150:widget.desktop?250:380);
    final title=widget.title;
    final actions=widget.actions;
    final surface=widget.surface, sourceSurface=widget.sourceSurface,border=widget.border,
      text=widget.text,muted=widget.muted,warning=widget.warning;
    setState(()=>_open=true);
    final route=RawDialogRoute<String>(
      barrierDismissible:true,barrierLabel:'Close device menu',barrierColor:Colors.transparent,
      transitionDuration:duration,transitionBuilder:(_,__,___,child)=>child,
      pageBuilder:(ctx,animation,secondary){
        return LayoutBuilder(builder:(ctx,constraints){
          final safe=MediaQuery.paddingOf(ctx);
          final target=disclosureTarget(source,Size(constraints.maxWidth,constraints.maxHeight),safe,actions.length);
          return Material(type:MaterialType.transparency,child:AnimatedBuilder(
            animation:animation,
            builder:(ctx,_){
              final p=MotionTokens.continuous.transform(animation.value.clamp(0.0,1.0).toDouble());
              final rect=reduced?target:Rect.lerp(source,target,p)!;
              final contentOpacity=reduced?p:((p-.5)/.5).clamp(0.0,1.0).toDouble();
              final radius=BorderRadius.circular(8+8*p);
              return Stack(clipBehavior:Clip.none,children:[
                Positioned.fromRect(rect:target,child:Transform.translate(
                  offset:rect.topLeft-target.topLeft,
                  child:Transform.scale(alignment:Alignment.topLeft,scaleX:rect.width/target.width,scaleY:rect.height/target.height,
                    child:Opacity(opacity:reduced?p:1,child:DecoratedBox(
                      decoration:BoxDecoration(color:Color.lerp(sourceSurface,surface,p),borderRadius:radius,
                        border:Border.all(color:border.withValues(alpha:border.a*p))),
                      child:ClipRRect(borderRadius:radius,child:Opacity(opacity:contentOpacity,
                        child:ExcludeSemantics(excluding:contentOpacity<.5,child:IgnorePointer(ignoring:contentOpacity<.5,
                          child:Padding(padding:const EdgeInsets.all(8),child:SingleChildScrollView(child:Column(
                            mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,
                            children:[
                              SizedBox(height:42,child:Align(alignment:Alignment.centerLeft,child:Padding(
                                padding:const EdgeInsets.symmetric(horizontal:10),child:Text(title,maxLines:1,overflow:TextOverflow.ellipsis,
                                  style:TextStyle(color:muted,fontSize:12,fontWeight:FontWeight.w600))))),
                              for(var i=0;i<actions.length;i++) Opacity(
                                opacity:reduced?1:((animation.value-.5-i*25/duration.inMilliseconds)/.35).clamp(0.0,1.0).toDouble(),
                                child:SizedBox(height:42,child:TextButton(key:actions[i].key,autofocus:i==0,
                                  style:TextButton.styleFrom(alignment:Alignment.centerLeft,foregroundColor:actions[i].destructive?warning:text),
                                  onPressed:()=>Navigator.of(ctx).pop(actions[i].id),child:Text(actions[i].label))),
                              ),
                            ],
                          ))),
                        ))),
                      )),
                    )),
                  ),
                )),
                if(!reduced&&p<.35) Positioned.fromRect(rect:source,child:IgnorePointer(child:Transform.translate(
                  offset:rect.center-source.center,child:Opacity(opacity:1-p/.35,child:Icon(Icons.more_vert_rounded,size:17,color:muted)),
                ))),
              ]);
            },
          ));
        });
      },
    );
    final action=await navigator.push(route);
    await route.completed;
    if(!mounted)return;
    setState(()=>_open=false);
    _focus.requestFocus();
    if(action!=null&&widget.enabled)await widget.onSelected(action);
  }
  @override
  void dispose(){_focus.dispose();super.dispose();}
  @override
  Widget build(BuildContext context)=>Semantics(button:true,label:'Device actions',expanded:_open,
    child:InkWell(key:_anchor,focusNode:_focus,onTap:widget.enabled?_show:null,borderRadius:BorderRadius.circular(8),
      child:SizedBox(width:28,height:28,child:Opacity(opacity:_open?0:1,child:Icon(Icons.more_vert_rounded,size:17,color:widget.muted)))));
}
