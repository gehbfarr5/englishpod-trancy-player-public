/** C2 example-only timeline; no engine state or real progress is accepted. */
export const C2_CYCLE_MS=6800;
export const C2_BOUNDARIES=[650,1450,2150,2700,5700,6800] as const;
export const C2_PLATFORMS=[{key:'apple',label:'iPhone',updateAt:2700},{key:'android',label:'Android',updateAt:2150},{key:'web',label:'Web',updateAt:1450}] as const;
export type ShowcasePlatform={key:'apple'|'android'|'web'|'harmonyos'|'miniprogram';label:string;updateAt:number};
const extraPlatforms:ShowcasePlatform[]=[{key:'harmonyos',label:'HarmonyOS',updateAt:1450},{key:'miniprogram',label:'Mini Program',updateAt:1450}];

/** Back-to-front order; known hosts retain their own mark. */
export function showcasePlatformsFor(platform:string,reversePeers:boolean):ShowcasePlatform[]{
  const current=platform==='ios'||platform==='ipad'?'apple':platform==='android'?'android':
    platform==='harmonyos'||platform==='ohos'?'harmonyos':platform==='wechat'?'miniprogram':'web';
  const all:ShowcasePlatform[]=[...C2_PLATFORMS,...extraPlatforms];
  const peerKeys=current==='apple'?['android','web']:current==='android'?['apple','web']:['apple','android'];
  const peers=peerKeys.map(key=>all.find(item=>item.key===key)!);
  if(reversePeers)peers.reverse();
  return [...peers,all.find(item=>item.key===current)!];
}

export function showcaseFrameAt(elapsed:number,platforms:readonly ShowcasePlatform[]=C2_PLATFORMS){
  const ms=((Math.max(0,elapsed)%C2_CYCLE_MS)+C2_CYCLE_MS)%C2_CYCLE_MS;
  return {expanded:ms>=650&&ms<5700,
    cards:platforms.map(p=>{const updated=ms>=p.updateAt&&ms<5700;
      return {key:p.key,label:p.label,updated,time:updated?'05:46 / 08:00':'02:48 / 08:00',percent:updated?'72%':'35%'};}),
    status:ms>=2700&&ms<5700?'All devices in sync':ms>=1450&&ms<2700?'Progress syncing':'Progress across devices',
  };
}
export function nextShowcaseDelay(elapsed:number):number{
  const ms=Math.max(0,elapsed)%C2_CYCLE_MS;
  return Math.max(1,(C2_BOUNDARIES.find(t=>t>ms)??C2_CYCLE_MS)-ms);
}
