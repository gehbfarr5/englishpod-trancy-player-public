import { MOTION, InlineFeedbackPhase } from '../../core/motionTokens';

interface Frame {
  angle:number; scale:number; opacity:number; check:boolean; accent:boolean;
  angleStep:number; scaleStep:number; opacityStep:number; morph:number; morphStep:number;
}
interface Runtime {
  timer?: ReturnType<typeof setTimeout>; frame:Frame; generation:number;
}
const initial = (): Frame => ({angle:0,scale:1,opacity:1,check:false,accent:false,angleStep:0,scaleStep:7,opacityStep:4,morph:0,morphStep:0});
const runtime = new WeakMap<object,Runtime>();
function state(instance:object):Runtime {
  let rt=runtime.get(instance);
  if (!rt) { rt={frame:initial(),generation:0}; runtime.set(instance,rt); }
  return rt;
}
function stop(rt:Runtime):void {
  rt.generation++;
  if(rt.timer!==undefined) clearTimeout(rt.timer);
  rt.timer=undefined;
}
const lerp=(a:number,b:number,t:number)=>a+(b-a)*t;
// Solve the x component of cubic-bezier(.32,.72,0,1) to obtain its y.
function ease(t:number):number {
  let lo=0,hi=1;
  for(let i=0;i<12;i++) {
    const m=(lo+hi)/2;
    const x=3*(1-m)*(1-m)*m*.32+m*m*m;
    if(x<t) lo=m; else hi=m;
  }
  const m=(lo+hi)/2;
  return 3*(1-m)*(1-m)*m*.72+3*(1-m)*m*m+m*m*m;
}

Component({
  properties:{
    phase:{type:String,value:'idle',observer(){this.restart();}},
    enabled:{type:Boolean,value:true},
    visible:{type:Boolean,value:true,observer(){this.restart();}},
  },
  data:initial(),
  lifetimes:{
    attached(){this.restart();},
    detached(){stop(state(this));runtime.delete(this);},
  },
  pageLifetimes:{
    hide(){stop(state(this));},
    show(){this.restart();},
  },
  methods:{
    onAction(){
      if(this.data.enabled && this.data.phase!=='running') this.triggerEvent('action');
    },
    restart(){
      const rt=state(this);
      stop(rt);
      if(!this.data.visible){rt.frame=initial();this.setData(rt.frame);return;}
      const phase=this.data.phase as InlineFeedbackPhase;
      const start=Date.now();
      const from={...rt.frame};
      const generation=rt.generation;
      const duration=phase==='running'?MOTION.feedbackStart:phase==='success'?MOTION.feedbackSuccess:MOTION.feedbackReset;
      const targetCheck=phase==='success';
      const swap=from.check!==targetCheck;
      const targetMorph=targetCheck?1:0;
      const tick=()=>{
        if(generation!==rt.generation||!this.data.visible)return;
        const ms=Math.max(0,Date.now()-start);
        const raw=Math.min(1,ms/duration);
        const t=raw===1?1:ease(raw);
        const upright=Math.round(from.angle/360)*360;
        const angle=phase==='running'?from.angle+54*t+Math.max(0,ms-duration)*360/MOTION.spinPeriod:lerp(from.angle,upright,t);
        const scale=swap?(raw<.5?lerp(from.scale,.86,raw*2):lerp(.86,1,(raw-.5)*2)):lerp(from.scale,1,t);
        // Reduced/unknown hosts only see this short opacity feedback.
        const reducedRaw=Math.min(1,ms/MOTION.reduced);
        const opacity=swap?(reducedRaw<.5?lerp(from.opacity,.65,reducedRaw*2):lerp(.65,1,(reducedRaw-.5)*2)):lerp(from.opacity,1,reducedRaw);
        const morph=lerp(from.morph,targetMorph,t);
        rt.frame={
          angle,scale,opacity,check:raw<.5?from.check:targetCheck,accent:phase!=='idle',
          morph,morphStep:Math.round(morph*24),
          angleStep:((Math.round(angle/3)%120)+120)%120,
          scaleStep:Math.min(7,Math.max(0,Math.round((scale-.86)/.02))),
          opacityStep:Math.min(4,Math.max(0,Math.round((opacity-.65)/.35*4))),
        };
        this.setData(rt.frame);
        if(phase==='running'||raw<1) rt.timer=setTimeout(tick,32);
        else rt.timer=undefined;
      };
      tick();
    },
  },
});
