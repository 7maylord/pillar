import {readFile,mkdir,writeFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {createPublicClient,createWalletClient,http,type Abi,type Hex,type Address} from '../../frontend/vendor/viem.ts';
import {anvil} from '../../frontend/vendor/viem-chains.ts';
import {mnemonicToAccount} from '../../frontend/vendor/viem-accounts.ts';
import type {Manifest} from '../../frontend/shared/types.ts';
import {CONTRACTS_DIR,REPO_ROOT} from './paths.ts';
export const rpc=process.env.RPC_HTTP_URL??'http://127.0.0.1:8545';
export const publicClient=createPublicClient({chain:anvil,transport:http(rpc)});
export async function assertLocal(){
  if(!['localhost','127.0.0.1','[::1]'].includes(new URL(rpc).hostname))throw new Error('Local test credentials require a loopback RPC');
  if(await publicClient.getChainId()!==31337)throw new Error('Expected Anvil chain 31337');
  const version=await publicClient.request({method:'web3_clientVersion'});
  if(!version.toLowerCase().includes('anvil'))throw new Error('Expected an Anvil client');
}
// Public Anvil test mnemonic; assertLocal must run before creating/signing with these accounts.
export function localAccount(index:number){return mnemonicToAccount('test test test test test test test test test test test junk',{addressIndex:index});}
export function wallet(index=0){return createWalletClient({chain:anvil,transport:http(rpc),account:localAccount(index)});}
export async function artifact(name:string):Promise<{abi:Abi;bytecode:Hex}>{
  const a=JSON.parse(await readFile(resolve(CONTRACTS_DIR,'out',`${name}.sol`,`${name}.json`),'utf8'));
  return {abi:a.abi,bytecode:a.bytecode.object};
}
export async function receipt(hash:Hex){const r=await publicClient.waitForTransactionReceipt({hash});if(r.status!=='success')throw new Error(`Transaction failed: ${hash}`);return r;}
export async function send(index:number,address:Address,abi:Abi,functionName:string,args:readonly unknown[]=[]){
  const w=wallet(index);const {request}=await publicClient.simulateContract({account:w.account,address,abi,functionName,args});
  return receipt(await w.writeContract(request));
}
const manifestPath=()=>resolve(REPO_ROOT,process.env.DEPLOYMENT_MANIFEST??'deployments/31337.json');
export async function manifest(){return JSON.parse(await readFile(manifestPath(),'utf8')) as Manifest;}
export async function saveManifest(m:Manifest){
  const data=JSON.stringify(m,null,2)+'\n';await mkdir(resolve(REPO_ROOT,'deployments'),{recursive:true});await mkdir(resolve(REPO_ROOT,'frontend/public'),{recursive:true});
  await writeFile(manifestPath(),data);if(!process.env.DEPLOYMENT_MANIFEST)await writeFile(resolve(REPO_ROOT,'frontend/public/deployment.json'),data);
}
