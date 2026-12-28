// Controller for a temporary one-room SFU. No API credentials in arguments,
// command logs, evidence or files. PCM is generated locally in memory.
import {spawn} from 'node:child_process';
import {once} from 'node:events';
import {createServer,connect} from 'node:net';
import {randomBytes,createHash} from 'node:crypto';
import {createInterface} from 'node:readline';
import {writeFileSync,readFileSync,mkdtempSync} from 'node:fs';
import {setTimeout as delay} from 'node:timers/promises';
import {createRequire} from 'node:module';
import {resolve,join} from 'node:path';
import {fileURLToPath} from 'node:url';
const require=createRequire(join(resolve(process.argv[2]),'_fixture.cjs'));
const {AccessToken,RoomServiceClient}=require('livekit-server-sdk');
const OpusScript=require('opusscript');
const peerPath=fileURLToPath(new URL('../../../build/ice/peer.exe',import.meta.url));
const kitPath=resolve(process.argv[3]);
const out=resolve(process.argv[4]);
const tmp=mkdtempSync(fileURLToPath(new URL('../../../build/ice/run-',import.meta.url)));
const digest=p=>createHash('sha256').update(readFileSync(p)).digest('hex');
check(digest(kitPath)==='951f9466cd4450b3c3c7f1a5830a05a9bb97cc11d93cf1be9ebcd3b47cc316d1','sfu-hash');
const hold=Number(process.argv[5]||5);
check(Number.isInteger(hold)&&hold>=3&&hold<=1800,'duration');
const room='grn3-'+randomBytes(8).toString('hex'), key='grn3'+randomBytes(8).toString('hex'), secret=randomBytes(32).toString('hex');
const reserve=createServer();
reserve.listen(0,'127.0.0.1'); await once(reserve,'listening');
const port=reserve.address().port;
reserve.close(); await once(reserve,'close');
const sockets=new Set();
let accepted=0;
const proxy=createServer(socket=>{
  accepted++;
  const upstream=connect(port,'127.0.0.1');
  sockets.add(socket);
  const close=()=>{sockets.delete(socket); socket.destroy(); upstream.destroy()};
  for(const s of [socket,upstream]){s.on('error',close);s.on('close',close)}
  socket.pipe(upstream).pipe(socket);
});
proxy.listen(0,'127.0.0.1'); await once(proxy,'listening');
const address='ws://127.0.0.1:'+proxy.address().port, base='http://127.0.0.1:'+port;
const spec=[
  'port: '+port, "bind_addresses: ['127.0.0.1']", 'keys:', '  '+key+': '+secret,
  'rtc:', "  node_ip: '127.0.0.1'", '  use_external_ip: false','  enable_loopback_candidate: true',
  "  stun_servers: ['127.0.0.1:54111']", '  ips:', "    includes: ['127.0.0.1/32']", '  tcp_port: 0', '  udp_port: 0',
  '  port_range_start: 54112', '  port_range_end: 54142'
].join('\n');
const liveEnv={SystemRoot:process.env.SystemRoot,TEMP:tmp,TMP:tmp,APPDATA:tmp,LOCALAPPDATA:tmp,USERPROFILE:tmp};
const sfu=spawn(kitPath,[],{
  cwd:tmp,env:{...liveEnv,LIVEKIT_CONFIG:spec},stdio:'ignore',windowsHide:true
});
const api=new RoomServiceClient(base,key,secret);
let stage='setup';
const report={controller:process.pid,started:new Date().toISOString(),sfu:sfu.pid,port,proxy:proxy.address().port,peerHash:digest(peerPath),sfuHash:digest(kitPath),synthetic:true,sampleRate:48000,channels:1,events:[],samples:[]};
const start=performance.now();
const at=()=>Math.round(performance.now()-start);
const send=o=>console.log('LAB '+JSON.stringify(o));
const event=name=>report.events.push({name,ms:at()});
const flush=()=>writeFileSync(out,JSON.stringify(report,null,2));
function peer(role) {
  const child=spawn(peerPath,[role],{cwd:tmp,env:liveEnv,windowsHide:true,stdio:['pipe','pipe','ignore']});
  report[role+'Pid']=child.pid;
  const lines=createInterface({input:child.stdout});
  const reader=lines[Symbol.asyncIterator]();
  child.on('exit',code=>event(role+'-exit-'+code));
  async function ask(command,fields={}) {
    child.stdin.write(JSON.stringify({command,...fields})+'\n');
    const {value,done}=await reader.next();
    check(!done,role+'-closed');
    const data=JSON.parse(value);
    check(!data.failed,role+'-'+data.failed);
    return data;
  }
  return {ask,child};
}
const rx=peer('rx'), tx=peer('tx');
const children=[rx.child,tx.child,sfu];
const finish=()=>{ for(const child of children) if(child.exitCode===null) child.kill() };
const watchdog=setTimeout(()=>{report.timeout=stage;flush();finish();process.exit(4)},(60+hold)*1000);
function check(ok,label){if(!ok)throw new Error('check-'+label)}
function source(hz) {
  const encoder=new OpusScript(48000,1,OpusScript.Application.AUDIO);
  try{
    return Array.from({length:300},(_,j)=>{
      const pcm=Buffer.alloc(1920);
      for(let i=0;i<960;i++)pcm.writeInt16LE(Math.round(9000*Math.sin(2*Math.PI*hz*(960*j+i)/48000)),2*i);
      return encoder.encode(pcm,960).toString('base64');
    });
  }finally{encoder.delete()}
}
async function jwt(identity,canPublish){
  const token=new AccessToken(key,secret,{identity,ttl:(hold+90)+'s'});
  token.addGrant({roomJoin:true,room,canPublish,canSubscribe:true,canPublishData:false});
  return token.toJwt();
}
async function stats(name) {
  const snapshot={name,ms:at(),tx:await tx.ask('stats'),rx:await rx.ask('stats')};
  report.samples.push(snapshot);
  flush();
  return snapshot;
}
async function duplex(name,seconds) {
  const a=await stats(name+'-start');
  await delay(seconds*1000);
  const b=await stats(name+'-end');
  for(const [role,want,reject] of [['tx','hz1600','hz1000'],['rx','hz1000','hz1600']]) {
    const delta=field=>b[role][field]-a[role][field];
    check(b[role].connected && b[role].published && !b[role].localMuted,role+'-connected');
    check(delta('txPackets')>=seconds*35 && delta('rxPackets')>=seconds*35,role+'-rtp');
    check(delta(want)>=seconds*35 && delta(reject)<3 && !delta('invalid'),role+'-decoded');
  }
}
async function run() {
  let ready=false;
  for(let n=0;n<80&&!ready;n++){
    try {ready=(await fetch(base,{signal:AbortSignal.timeout(300)})).ok}
    catch{} if(!ready)await delay(100);
  }
  check(ready&&sfu.exitCode===null,'sfu-ready');
  await api.createRoom({name:room,maxParticipants:2,emptyTimeout:15});
  stage='join';
  await rx.ask('join',{address,grant:await jwt('rx',true)});
  await tx.ask('join',{address,grant:await jwt('tx',true)});
  const a=await stats('joined');
  check(!a.tx.published&&!a.rx.published&&!a.rx.rxPackets&&!a.tx.rxPackets,'join-muted');
  event('join-muted');
  stage='publish';
  const low=source(1000),high=source(1600);
  await Promise.all([tx.ask('enable',{frames:[low,low]}),rx.ask('enable',{frames:[high,high]})]);
  await delay(700);
  await duplex('duplex',3);
  stage='mute';
  await tx.ask('mute');
  await delay(1100);
  const b=await stats('mute-start');
  await delay(1800);
  const c=await stats('mute-end');
  const muted=(await api.getParticipant(room,'tx')).tracks;
  check(muted.length===1&&muted[0].muted&&c.tx.localMuted&&c.rx.remoteMuted>0,'mute-sfu');
  check(c.tx.txPackets===b.tx.txPackets&&c.rx.hz1000===b.rx.hz1000&&c.rx.rxPackets===b.rx.rxPackets,'mute-rtp');
  check(c.tx.hz1600-b.tx.hz1600>60,'unmuted-direction');
  stage='resume';
  await tx.ask('resume');
  await duplex('unmuted',3);
  stage='reconnect';
  report.priorConnections=accepted;
  check(sockets.size===2,'two-sockets');
  for(const socket of [...sockets]) socket.destroy();
  event('drop-both-signaling-sockets');
  for(let i=0;i<80 && (accepted<report.priorConnections+2 || sockets.size!==2);++i)await delay(150);
  report.afterConnections=accepted;
  check(accepted>=report.priorConnections+2 && sockets.size===2,'reconnected-links');
  await delay(1000);
  await duplex('reconnected',hold);
  for (const role of ['tx','rx']) {
    const peer=report.samples.at(-1)[role];
    check(peer.reconnected>0&&peer.reconnecting>0,role+'-reconnected');
  }
  stage='revoke';
  await api.updateParticipant(room,'tx',{permission:{canPublish:false,canSubscribe:false,canPublishData:false}});
  await delay(1300);
  const state=await api.getParticipant(room,'tx');
  const d=await stats('denied-start');
  await delay(1600);
  const e=await stats('denied-end');
  check(!state.permission.canPublish&&!state.tracks.length&&e.rx.unsubscribed>0,'revoked');
  check(d.rx.hz1000===e.rx.hz1000&&d.rx.rxPackets===e.rx.rxPackets&&d.tx.txPackets===e.tx.txPackets,'revoked-media');
  await api.removeParticipant(room,'tx');
  await delay(900);
  check(!(await tx.ask('stats')).connected&&(await api.listParticipants(room)).length===1,'removed');
  stage='leave';
  report.closed=[(await tx.ask('exit')).closed,(await rx.ask('exit')).closed];
  await delay(700);
  report.remaining=(await api.listParticipants(room)).length;
  check(report.closed.every(Boolean)&&report.remaining===0&&rx.child.exitCode===0&&tx.child.exitCode===0,'release');
  report.complete=true;
}
try {
  flush();
  await run();
  send({ok:true});
} catch(e) {
  report.failure={stage,name:e.name,kind:/^check-[\w-]+$/.test(e.message)?e.message:'sdk'};
  send({ok:false,...report.failure});
  process.exitCode=1;
} finally {
  clearTimeout(watchdog);
  for (const socket of sockets) socket.destroy();
  proxy.close();
  finish();
  flush();
}
