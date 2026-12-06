import { MOTION, InlineFeedbackPhase } from '../../core/motionTokens';

interface Frame {
  angle:number; scale:number; opacity:number; check:boolean; accent:boolean;
}
interface Runtime {
  timer?: ReturnType<typeof setTimeout>; frame:Frame; generation:number;
}
const initial = (): Frame => ({angle:0,scale:1,opacity:1,check:false,accent:false});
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
      const tick=()=>{
        if(generation!==rt.generation||!this.data.visible)return;
        const ms=Math.max(0,Date.now()-start);
        const raw=Math.min(1,ms/duration);
        const t=raw===1?1:ease(raw);
        const upright=Math.round(from.angle/360)*360;
        rt.frame={
          angle:phase==='running'?from.angle+54*t+Math.max(0,ms-duration)*360/MOTION.spinPeriod:lerp(from.angle,upright,t),
          scale:swap?(raw<.5?lerp(from.scale,.86,raw*2):lerp(.86,1,(raw-.5)*2)):lerp(from.scale,1,t),
          opacity:1,check:raw<.5?from.check:targetCheck,accent:phase!=='idle',
        };
        this.setData(rt.frame);
        if(phase==='running'||raw<1) rt.timer=setTimeout(tick,32);
        else rt.timer=undefined;
      };
      tick();
    },
  },
});
