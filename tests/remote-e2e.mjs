// Independent crypto peer for exercising the real Swift network/file clients.
// Usage: node tests/remote-e2e.mjs <private-server-config.json>
import {readFileSync,writeFileSync,unlinkSync,mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {randomBytes,createHmac,createHash,hkdfSync,createCipheriv,createDecipheriv,timingSafeEqual} from 'node:crypto';
import {spawn} from 'node:child_process';
import {once} from 'node:events';
import WebSocket,{WebSocketServer} from '../relay/node_modules/ws/wrapper.mjs';

const config=JSON.parse(readFileSync(process.argv[2],'utf8'));
const base=config.serverURL;
async function api(path,body,token,method=body?'POST':'GET') {
 const r=await fetch(base+path,{method,headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},body:body?JSON.stringify(body):undefined,signal:AbortSignal.timeout(12000)});
 if(!r.ok)throw new Error('Relay API failed '+r.status);return r.json();
}
console.log('Checking public relay API');
const pair=await api('/v1/pairs',{name:'Integration fixture'},config.adminToken);
const key=randomBytes(32);
const dir=mkdtempSync(join(tmpdir(),'linkdesk-e2e-'));
const received=new Map();let stored;let phone;let child;let transferred=false;
const sockets=new Set();let active;let phoneToken;let peerNumber=0;
const sha=b=>createHash('sha256').update(b).digest('hex');
const proof=s=>createHmac('sha256',key).update(s).digest('base64url');
const fileID=sha(Buffer.from('test-file'));
const lan=new WebSocketServer({host:'127.0.0.1',port:0,maxPayload:1048576});
await once(lan,'listening');
function channel(ws,kind) {
 sockets.add(ws);const number=++peerNumber;let sendKey,receiveKey,seq=0n,last=-1n,authenticated=false;const outgoing=new Map();
 const seal=value=>{
  const header=Buffer.alloc(9);header[0]=1;header.writeBigUInt64BE(seq++,1);const nonce=Buffer.concat([Buffer.alloc(4),header.subarray(1)]);
  const cipher=createCipheriv('aes-256-gcm',sendKey,nonce);cipher.setAAD(header);
  return Buffer.concat([header,cipher.update(value),cipher.final(),cipher.getAuthTag()]);
 };
 const send=value=>{if(ws.readyState===WebSocket.OPEN&&sendKey)ws.send(seal(Buffer.concat([Buffer.from([1]),Buffer.from(JSON.stringify(value))])));};
 const status=()=>send({type:'status',name:'Integration phone '+number,accessibility:true});
 const offer=f=>send({type:'file.offer',id:f.id,name:'fixture.bin',size:stored.length,sha256:sha(stored)});
 const next=f=>{if(f.offset===stored.length){send({type:'file.complete',id:f.id});return;}const data=stored.subarray(f.offset,f.offset+65536);f.next=f.offset+data.length;send({type:'file.chunk',id:f.id,offset:f.offset,data:data.toString('base64')});};
 ws.on('message',(bytes,binary)=>{
  try {
   if(!binary){
    const value=JSON.parse(bytes.toString());if(value.type==='relay.status')return;
    if(value.type!=='hello'||value.role!=='mac')throw new Error('Unexpected hello');
    const expected=proof('LD1|hello|mac|'+pair.id+'|'+value.nonce);
    if(!timingSafeEqual(Buffer.from(expected),Buffer.from(value.proof)))throw new Error('Invalid HMAC');
    const nonce=randomBytes(32),phoneNonce=nonce.toString('base64url');
    const salt=createHash('sha256').update(Buffer.concat([Buffer.from(value.nonce,'base64url'),nonce])).digest();
    receiveKey=Buffer.from(hkdfSync('sha256',key,salt,'LD1|'+pair.id+'|mac-to-phone',32));sendKey=Buffer.from(hkdfSync('sha256',key,salt,'LD1|'+pair.id+'|phone-to-mac',32));seq=0n;last=-1n;authenticated=false;
    ws.send(JSON.stringify({type:'hello_reply',echo:value.nonce,nonce:phoneNonce,proof:proof('LD1|hello|phone|'+pair.id+'|'+value.nonce+'|'+phoneNonce)}));return;
   }
   const sequence=bytes.readBigUInt64BE(1);if(sequence<=last)throw new Error('Replay');
   const cipher=createDecipheriv('aes-256-gcm',receiveKey,Buffer.concat([Buffer.alloc(4),bytes.subarray(1,9)]));cipher.setAAD(bytes.subarray(0,9));cipher.setAuthTag(bytes.subarray(-16));
   const plain=Buffer.concat([cipher.update(bytes.subarray(9,-16)),cipher.final()]);last=sequence;if(plain[0]!==1)throw new Error('Invalid payload');const value=JSON.parse(plain.subarray(1).toString());
   if(!authenticated){if(value.type!=='ready')throw new Error('Expected ready');authenticated=true;send({type:'ready_ack'});status();return;}
   const id=value.id;
   switch(value.type){
    case 'ping':send({type:'pong',id});break;
    case 'route':active=ws;status();break;
    case 'stream':break;
    case 'test.replace':{
     const replacement=new WebSocket(base.replace(/^https:/,'wss:')+'/v1/connect/'+pair.id+'/phone',{headers:{Authorization:'Bearer '+phoneToken},handshakeTimeout:10000});
     channel(replacement,'relay');phone=replacement;break;
    }
    case 'control':if(value.action!=='home')throw new Error('Unexpected control');send({type:'control.result',id,ok:true});break;
    case 'files.list':send({type:'files.list',files:stored?[{id:fileID,name:'fixture.bin',size:stored.length}]:[]});break;
    case 'file.offer':{
     if(process.env.LINKDESK_TEST_TRACE)console.log('offer',kind,value.name,'bytes already received',received.get(id)?.bytes.length??0);
     let file=received.get(id);if(!file){file={name:value.name,size:value.size,hash:value.sha256,bytes:Buffer.alloc(0)};received.set(id,file);}
     if(file.done){send({type:'file.done',id,location:'Download/LinkDesk'});break;}
     send({type:'file.accept',id,offset:file.bytes.length});break;
    }
    case 'file.chunk':{
     const file=received.get(id),chunk=Buffer.from(value.data,'base64');if(process.env.LINKDESK_TEST_TRACE&&file.name==='failover.bin')console.log('chunk',kind,value.offset,chunk.length);if(value.offset===file.bytes.length)file.bytes=Buffer.concat([file.bytes,chunk]);
     if(kind==='lan'&&!transferred&&file.bytes.length>=65536){transferred=true;ws.close(1001,'Simulated LAN loss');break;}
     send({type:'file.ack',id,offset:file.bytes.length});break;
    }
    case 'file.complete':{
     if(process.env.LINKDESK_TEST_TRACE)console.log('complete',kind,received.get(id)?.bytes.length);
     const file=received.get(id);if(file.bytes.length!==file.size||sha(file.bytes)!==file.hash)throw new Error('File digest mismatch');file.done=true;stored=file.bytes;send({type:'file.done',id,location:'Download/LinkDesk'});break;
    }
    case 'file.get':{if(value.file!==fileID||!stored)throw new Error('Unexpected file');let f=outgoing.get(id);if(!f){f={id,offset:0};outgoing.set(id,f);}offer(f);break;}
    case 'file.accept':{const f=outgoing.get(id);f.offset=value.offset;next(f);break;}
    case 'file.ack':{const f=outgoing.get(id);if(f&&value.offset===f.next){f.offset=value.offset;next(f);}break;}
    case 'file.done':outgoing.delete(id);break;
    case 'file.error':throw new Error('Client rejected file');
   }
  } catch(error) { console.error('Independent peer failed:',error.message);ws.close(1008,'Test failed');process.exitCode=1; }
 });
 ws.on('error',()=>{});ws.on('close',()=>sockets.delete(ws));
}
lan.on('connection',ws=>channel(ws,'lan'));
try {
 const claimed=await api('/v1/claim',{ticket:pair.ticket,name:'Integration fixture'},'');
 phoneToken=claimed.phoneToken;
 phone=new WebSocket(base.replace(/^https:/,'wss:')+'/v1/connect/'+pair.id+'/phone',{headers:{Authorization:'Bearer '+claimed.phoneToken},maxPayload:1048576,handshakeTimeout:10000});channel(phone,'relay');await once(phone,'open');console.log('Public WSS phone transport connected');
 const file=join(dir,'fixture.json');writeFileSync(file,JSON.stringify({server:base,id:pair.id,token:pair.macToken,key:key.toString('base64url'),lanURL:'ws://127.0.0.1:'+lan.address().port+'/linkdesk'}),{mode:0o600});
 child=spawn(resolve('build/remote-integration-test'),[file],{stdio:['ignore','inherit','inherit']});
 const watchdog=setTimeout(()=>child.kill('SIGTERM'),240000);const [code]=await once(child,'exit');clearTimeout(watchdog);
 if(code!==0||!transferred)throw new Error('Swift integration failed');
} finally {
 for(const socket of sockets)socket.terminate();await new Promise(r=>lan.close(r));
 await api('/v1/pairs/'+pair.id,null,config.adminToken,'DELETE');rmSync(dir,{recursive:true,force:true});
}
