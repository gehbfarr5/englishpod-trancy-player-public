// Real release Web bundle + local Go server. No production, no browser packages,
// no production credentials or user records. Evidence is not visual acceptance.
import {spawn, spawnSync} from 'node:child_process';
import {mkdir, writeFile, readFile, mkdtemp} from 'node:fs/promises';
import {createWriteStream} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import assert from 'node:assert/strict';

const bundle=process.env.EP_VQA_BUNDLE, out=process.env.EP_VQA_EVIDENCE;
assert(bundle&&out);
await mkdir(out,{recursive:true});
const scratch=await mkdtemp(join(tmpdir(),'ep-vqa-'));
const sha=(await readFile(join(bundle,'source-sha.txt'),'utf8')).trim();
assert(/^[a-f0-9]{40}$/.test(sha));
const report={schema:'ep-sync-vqa-browser-v1',sha,resourceKind:'synthetic-wav',backend:'isolated-loopback',scenarios:[],blockedOrigins:[],errors:[]};
const processes=[];
let ws;
const sleep=ms=>new Promise(r=>setTimeout(r,ms));
function launch(command,args,env=process.env){
  const p=spawn(command,args,{env,stdio:['ignore','pipe','pipe']});
  const log=createWriteStream(join(scratch,command.split('/').at(-1)+'.log'));
  p.stdout.pipe(log);p.stderr.pipe(log);processes.push(p);return p;
}
async function ready(url,anyStatus=false){
  for(let i=0;i<100;i++){try{const r=await fetch(url,{signal:AbortSignal.timeout(1000)});if(r.ok||anyStatus)return r}catch{}await sleep(200)}
  throw Error('Local runtime unavailable: '+url);
}
let next=0; const pending=new Map(), listeners=new Map();
function send(method,params={},sessionId){
  const id=++next;
  return new Promise((resolve,reject)=>{
    const timer=setTimeout(()=>{pending.delete(id);reject(Error('CDP timeout '+method))},15000);
    pending.set(id,{resolve,reject,timer});
    ws.send(JSON.stringify({id,method,params,...(sessionId?{sessionId}:{})}));
  });
}
function on(session,event,fn){listeners.set(session+'|'+event,fn)}
async function connect(url){
  ws=new WebSocket(url);
  await new Promise((r,j)=>{ws.onopen=r;ws.onerror=j});
  ws.onmessage=e=>{
    const m=JSON.parse(e.data);
    if(m.id){const p=pending.get(m.id);if(p){clearTimeout(p.timer);pending.delete(m.id);m.error?p.reject(Error(JSON.stringify(m.error))):p.resolve(m.result)}}
    else{const fn=listeners.get((m.sessionId||'')+'|'+m.method);if(fn)Promise.resolve(fn(m.params)).catch(e=>report.errors.push(String(e)))}
  };
}
const base='http://127.0.0.1:8765/';
const seen=new Set();
async function page(label,width,height,scheme,reduced='no-preference'){
  const {browserContextId}=await send('Target.createBrowserContext');
  const {targetId}=await send('Target.createTarget',{url:'about:blank',browserContextId});
  const {sessionId:s}=await send('Target.attachToTarget',{targetId,flatten:true});
  const p={s,label,browserContextId,targetId};
  await send('Page.enable',{},s);
  await send('Runtime.enable',{},s);
  await send('DOM.enable',{},s);
  await send('Accessibility.enable',{},s);
  await send('Network.enable',{},s);
  on(s,'Fetch.requestPaused',async e=>{
    const u=new URL(e.request.url);
    if(u.hostname==='127.0.0.1'&&['8765','8787'].includes(u.port)){
      await send('Fetch.continueRequest',{requestId:e.requestId},s);
    }else{
      seen.add(u.origin);
      await send('Fetch.failRequest',{requestId:e.requestId,errorReason:'BlockedByClient'},s);
    }
  });
  on(s,'Runtime.exceptionThrown',e=>{
    report.errors.push(label+': '+String(e.exceptionDetails?.text||'JS exception').slice(0,200));
  });
  await send('Fetch.enable',{patterns:[{urlPattern:'*'}]},s);
  await send('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:false},s);
  await send('Emulation.setEmulatedMedia',{features:[{name:'prefers-color-scheme',value:scheme},{name:'prefers-reduced-motion',value:reduced}]},s);
  // Grant clipboard access only to the disposable local page.
  try{await send('Browser.grantPermissions',{permissions:['clipboardReadWrite','clipboardSanitizedWrite'],origin:'http://127.0.0.1:8765',browserContextId})}catch{}
  await send('Page.navigate',{url:base},s);
  await wait(p,/^Progress sync\b/,30000);
  return p;
}
async function ax(p){
  return (await send('Accessibility.getFullAXTree',{},p.s)).nodes.filter(n=>!n.ignored);
}
function name(n){return n.name?.value||''}
function matching(nodes,pattern){
  return nodes.filter(n=>n.backendDOMNodeId&&pattern.test(name(n)));
}
async function wait(p,pattern,timeout=10000){
  const end=Date.now()+timeout;
  while(Date.now()<end){
    const nodes=await ax(p),m=matching(nodes,pattern);
    if(m.length)return m;
    await sleep(150);
  }
  const labels=(await ax(p)).map(name).filter(Boolean).map(x=>x.replace(/[A-Z0-9]{4}-[A-Z0-9]{4}/g,'[test-code]')).slice(0,75);
  throw Error(p.label+' missing '+pattern+' labels='+JSON.stringify(labels));
}
async function clickNode(p,n){
  try{await send('DOM.scrollIntoViewIfNeeded',{backendNodeId:n.backendDOMNodeId},p.s)}catch{}
  const {model}=await send('DOM.getBoxModel',{backendNodeId:n.backendDOMNodeId},p.s);
  const q=model.border,x=(q[0]+q[4])/2,y=(q[1]+q[5])/2;
  await send('Input.dispatchMouseEvent',{type:'mousePressed',button:'left',clickCount:1,x,y},p.s);
  await send('Input.dispatchMouseEvent',{type:'mouseReleased',button:'left',clickCount:1,x,y},p.s);
}
async function click(p,pattern,index=0){
  const matches=await wait(p,pattern);
  const n=matches[index];
  assert(n,'No matching node '+index);
  await clickNode(p,n);
}
async function snap(p,label){
  const r=await send('Page.captureScreenshot',{format:'png',fromSurface:true,captureBeyondViewport:false},p.s);
  await writeFile(join(out,label+'.png'),Buffer.from(r.data,'base64'));
  console.log('Captured '+label);
}
async function scenario(id,fn){
  try{await fn();report.scenarios.push({id,status:'PASS'});console.log('PASS '+id)}
  catch(e){report.scenarios.push({id,status:'FAIL',error:String(e).slice(0,600)});console.error('FAIL '+id+': '+String(e).slice(0,600));throw e}
}
async function open(p){
  await click(p,/^Progress sync\b/);
  await wait(p,/^Show pairing code$/);
}
let A,B,C;
try{
  launch(join(bundle,'ep-syncd'),[],{PATH:process.env.PATH,HOME:scratch,SYNC_LISTEN_ADDR:'127.0.0.1:8787',SYNC_DB_PATH:join(scratch,'qa.sqlite'),SYNC_CORS_ORIGINS:'http://127.0.0.1:8765'});
  launch('python3',['-m','http.server','8765','--bind','127.0.0.1','--directory',join(bundle,'web')]);
  await ready(base);await ready('http://127.0.0.1:8787/',true);
  const chrome=spawnSync('which',['google-chrome'],{encoding:'utf8'}).stdout.trim();
  assert(chrome,'Hosted Chrome missing');
  launch(chrome,['--headless=new','--no-sandbox','--disable-dev-shm-usage','--disable-background-networking','--disable-component-update','--no-first-run','--no-default-browser-check','--remote-debugging-address=127.0.0.1','--remote-debugging-port=9222','--user-data-dir='+join(scratch,'chrome'),'about:blank']);
  const version=await (await ready('http://127.0.0.1:9222/json/version')).json();
  await connect(version.webSocketDebuggerUrl);
  await scenario('V01-mobile-paper-b2',async()=>{
    A=await page('A',430,880,'light');
    await snap(A,'01-paper-home');
    await click(A,/^Progress sync\b/);
    await snap(A,'02-paper-opening');
    await wait(A,/^Show pairing code$/);
    await sleep(650);
    await wait(A,/^Enter pairing code$/);
    await snap(A,'03-paper-intro');
  });
  let code;
  await scenario('V02-real-local-invitation',async()=>{
    await click(A,/^Show pairing code$/);
    await snap(A,'04-invitation-opening');
    const nodes=await wait(A,/\b[A-Z0-9]{4}-[A-Z0-9]{4}\b/);
    code=name(nodes[0]).match(/\b[A-Z0-9]{4}-[A-Z0-9]{4}\b/)[0];
    await sleep(600);
    await snap(A,'05-invitation-settled');
    await click(A,/^(Copy pairing code(?: Copy)?|Copy)$/);
    await sleep(250);
    await snap(A,'06-copy-feedback');
  });
  await scenario('V03-second-context-dark-claim',async()=>{
    B=await page('B',1180,800,'dark');
    await open(B);await sleep(600);await snap(B,'07-desktop-dark-intro');
    await click(B,/^Enter pairing code$/);
    await snap(B,'08-code-entry-opening');
    await sleep(700);
    await snap(B,'09-code-entry-settled');
    // Flutter Web also exposes a zero-sized autofill input. Locate the actual
    // semantic text field instead of treating that helper as a second field.
    const fields=[];
    for(const n of (await ax(B)).filter(n=>n.role?.value==='textbox'&&n.backendDOMNodeId)){
      const {node}=await send('DOM.describeNode',{backendNodeId:n.backendDOMNodeId},B.s);
      const attrs=node.attributes||[];
      if(attrs.some((value,i)=>value==='data-semantics-role'&&attrs[i+1]==='text-field')) fields.push(n);
    }
    assert.equal(fields.length,1,'Expected one accessible pairing-code field');
    assert(!fields[0].properties?.some(p=>p.name==='readonly'&&p.value?.value===true),'Pairing-code field must be editable');
    await clickNode(B,fields[0]);
    await send('Input.insertText',{text:code.replace('-','')},B.s);
    await sleep(150);
    await click(B,/^Connect$/);
    await wait(B,/^Devices \(2\)$/,20000);
    await snap(B,'10-real-claim-completed');
    await sleep(600);
    await snap(B,'11-two-device-management');
    await wait(A,/^Devices \(2\)$/,20000);
    await snap(A,'12-inviter-completed');
  });
  await scenario('V04-device-remove-cancel',async()=>{
    assert.equal((await ax(B)).filter(n=>/^Sync now$/.test(n.name?.value||'')).length,0,'Manual sync must not be shown');
    await snap(B,'13-automatic-sync-status');
    await click(B,/^Remove .+/);await sleep(500);
    await snap(B,'15-remove-confirmation');
    await click(B,/^Cancel$/);await wait(B,/^Devices \(2\)$/);
    await snap(B,'16-cancel-preserved-membership');
  });
  await scenario('V05-reduced-motion-and-viewport',async()=>{
    C=await page('C',390,844,'light','reduce');
    await open(C);await sleep(200);await snap(C,'17-reduced-motion');
    await send('Emulation.setDeviceMetricsOverride',{width:1280,height:720,deviceScaleFactor:1,mobile:false},C.s);
    await sleep(300);await wait(C,/^Show pairing code$/);await snap(C,'18-resize-desktop');
  });
}catch(e){
  report.errors.push(String(e).slice(0,800));
  for(const p of [A,B,C].filter(Boolean)){try{await snap(p,'failure-'+p.label)}catch{}}
  process.exitCode=1;
}finally{
  report.blockedOrigins=[...seen].sort();
  await writeFile(join(out,'report.json'),JSON.stringify(report,null,2));
  if(ws)ws.close();
  for(const p of processes.reverse())p.kill('SIGTERM');
}
