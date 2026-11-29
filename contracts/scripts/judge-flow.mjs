import {spawn} from 'node:child_process';
import {cp,mkdir,mkdtemp,open,rm,symlink} from 'node:fs/promises';
import {once} from 'node:events';
import {createServer} from 'node:net';
import {resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {setTimeout as delay} from 'node:timers/promises';

const root=fileURLToPath(new URL('../../',import.meta.url));
await mkdir(resolve(root,'data'),{recursive:true});
const dir=await mkdtemp(resolve(root,'data','judge-'+Date.now()+'-'));
const services=[];
const port=async()=>{const s=createServer();s.listen(0,'127.0.0.1');await once(s,'listening');const p=s.address().port;s.close();await once(s,'close');return p;};
const rpcPort=await port(),apiPort=await port(),webPort=await port();
const url=p=>'http://127.0.0.1:'+p;
const env={...process.env,CHAIN_ID:'31337',RPC_HTTP_URL:url(rpcPort),NEXT_PUBLIC_CHAIN_ID:'31337',
  NEXT_PUBLIC_RPC_HTTP_URL:url(rpcPort),NEXT_PUBLIC_READ_API_URL:url(apiPort),FRONTEND_ORIGIN:url(webPort),
  HOST:'127.0.0.1',PORT:String(apiPort),DEPLOYMENT_MANIFEST:resolve(dir,'mandate.json'),
  INDEXER_DB_PATH:resolve(dir,'index.sqlite'),INDEXER_CONFIRMATIONS:'0',KEEPER_ENABLED:'false',KEEPER_POLL_MS:'300',
  FACTORY_ADDRESS:'',INDEXER_START_BLOCK:'',PILLAR_JUDGE_DIR:dir};
async function start(name,cmd,args,cwd=root){
  const log=await open(resolve(dir,name+'.log'),'w');
  const child=spawn(cmd,args,{cwd,env,stdio:['ignore',log.fd,log.fd]});await log.close();
  child.on('error',err=>console.error(name,err));services.push(child);return child;
}
async function finish(child,name){const [code]=await once(child,'exit');if(code!==0)throw new Error(name+' failed. See '+dir+'/'+name+'.log');}
async function ready(child,address,options){
  for(let i=0;i<180;i++){
    if(child.exitCode!==null||child.signalCode)throw new Error('Service stopped before readiness. Logs in '+dir);
    try{if((await fetch(address,{...options,signal:AbortSignal.timeout(2000)})).ok)return;}catch{}
    await delay(500);
  }
  throw new Error('Timed out waiting for '+address+'; logs in '+dir);
}
console.log('Judge run and receipts: '+dir);
try{
  const chain=await start('anvil','anvil',['--host','127.0.0.1','--port',String(rpcPort),'--gas-limit','30000000','--hardfork','cancun','--silent']);
  await ready(chain,url(rpcPort),{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({jsonrpc:'2.0',id:1,method:'eth_chainId',params:[]})});
  await finish(await start('bootstrap',process.execPath,['--import','tsx','../contracts/scripts/deploy-local.ts'],resolve(root,'backend')),'bootstrap');
  const api=await start('api',process.execPath,['--import','tsx','src/main.ts'],resolve(root,'backend'));
  await ready(api,url(apiPort)+'/health');
  const front=resolve(dir,'frontend');
  await mkdir(front);
  for(const name of ['src','shared','abi','package.json','tsconfig.json','next.config.ts','public']){
    await cp(resolve(root,'frontend',name),resolve(front,name),{recursive:true});
  }
  await symlink(resolve(root,'frontend/node_modules'),resolve(front,'node_modules'),'dir');
  await finish(await start('frontend-build',process.execPath,['node_modules/next/dist/bin/next','build','--webpack'],front),'frontend-build');
  const web=await start('web',process.execPath,['node_modules/next/dist/bin/next','start','--hostname','127.0.0.1','--port',String(webPort)],front);
  await ready(web,url(webPort));
  await finish(await start('wallet',process.execPath,['e2e/judge-flow.mjs'],resolve(root,'frontend')),'wallet');
  console.log('Wallet lifecycle passed. Evidence: '+resolve(dir,'receipts.json'));
}finally{
  for(const child of services.reverse()){
    if(child.exitCode!==null||child.signalCode)continue;
    const ended=once(child,'exit');child.kill('SIGTERM');
    const timer=setTimeout(()=>child.kill('SIGKILL'),4000);await ended;clearTimeout(timer);
  }
  await rm(resolve(dir,'frontend'),{recursive:true,force:true});
}
