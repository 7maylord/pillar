import {readFile,writeFile} from 'node:fs/promises';
import {existsSync} from 'node:fs';
import {resolve} from 'node:path';
import {createPublicClient,createWalletClient,encodeDeployData,http,keccak256} from '../../frontend/vendor/viem.ts';
import {factoryRelease,verifyFactory} from '../../frontend/src/server/chain/factory-release.ts';
import {privateKeyToAccount} from '../../frontend/vendor/viem-accounts.ts';
import {CONTRACTS_DIR,REPO_ROOT} from './paths.ts';
import type {Address,Hex} from '../../frontend/vendor/viem.ts';

const RPC=process.env.RPC_HTTP_URL??'https://unichain-sepolia-rpc.publicnode.com';
const CHAIN_ID=Number(process.env.CHAIN_ID??1301);
const KEY=process.env.PRIVATE_KEY as Hex|undefined;
if(!KEY||!/^0x[0-9a-fA-F]{64}$/.test(KEY))throw new Error('PRIVATE_KEY required');
const account=privateKeyToAccount(KEY);
const chain={id:CHAIN_ID,name:'Unichain Sepolia',nativeCurrency:{name:'Ether',symbol:'ETH',decimals:18},rpcUrls:{default:{http:[RPC]}}};
const publicClient=createPublicClient({chain,transport:http(RPC)});
const wallet=createWalletClient({account,chain,transport:http(RPC)});

async function artifact(name:string){const a=JSON.parse(await readFile(resolve(CONTRACTS_DIR,'out',`${name}.sol`,`${name}.json`),'utf8'));return {abi:a.abi,bytecode:a.bytecode.object,deployed:a.deployedBytecode.object as Hex};}

if(await publicClient.getChainId()!==CHAIN_ID)throw new Error('RPC chain differs from CHAIN_ID');
const sepoliaPoolManager='0x00B036B58a818B1BC34d502D3fE730Db729e62AC';
const poolManager=(process.env.POOL_MANAGER??(CHAIN_ID===1301?sepoliaPoolManager:undefined)) as Address|undefined;
if(!poolManager)throw new Error('POOL_MANAGER is required for this chain');
if(CHAIN_ID===1301&&poolManager.toLowerCase()!==sepoliaPoolManager.toLowerCase())throw new Error('Unexpected Unichain Sepolia PoolManager');
const release=factoryRelease();
const factoryArtifact=await artifact('PillarFactory');
// The approved hashes come from frontend/abi/release.ts. A stale copy would deploy a factory that
// approves yesterday's components, so refuse unless it matches the current Foundry build.
const components=await Promise.all(['PillarHook','PillarVault','ServiceEscrow','CuratorRegistry','FollowerBook'].map(artifact));
if(keccak256(factoryArtifact.deployed)!==release.runtimeHash||components.some((c,i)=>keccak256(c.bytecode)!==release.hashes[i]))
  throw new Error('frontend/abi/release.ts is stale: run `forge build` then `pnpm abi:export` before deploying');
const out=resolve(REPO_ROOT,'deployments',`factory-${CHAIN_ID}.json`);
const previous=existsSync(out)?JSON.parse(await readFile(out,'utf8')):undefined;
const recorded=previous?.factoryRuntimeHash===release.runtimeHash&&previous.chainId===CHAIN_ID?previous.address:undefined;
let factory=(process.env.FACTORY_ADDRESS||recorded||'0x0000000000000000000000000000000000000000') as Address;
let deployment: {deployer:Address;transactionHash:Hex;deploymentBlock:string}|undefined;
if(previous?.address?.toLowerCase()===factory.toLowerCase()&&previous.transactionHash)deployment={
  deployer:previous.deployer,transactionHash:previous.transactionHash,deploymentBlock:previous.deploymentBlock
};
if(process.argv.includes('--check')){
  const m=JSON.parse(await readFile(resolve(REPO_ROOT,'deployments',`${CHAIN_ID}.json`),'utf8'));
  if(m.chainId!==CHAIN_ID||m.poolManager.toLowerCase()!==poolManager.toLowerCase())throw new Error('Manifest PoolManager or chain mismatch');
  for(const address of [poolManager,m.lens,m.swapRouter,m.token0.address,m.token1.address]){
    const code=await publicClient.getBytecode({address});if(!code||code==='0x')throw new Error('Missing infrastructure at '+address);
  }
  if(factory!=='0x0000000000000000000000000000000000000000'){
    await verifyFactory(publicClient,factory,CHAIN_ID,poolManager,release);
    console.log('Existing approved factory verified',factory);
  }else{
    const gas=await publicClient.estimateGas({account:account.address,data:encodeDeployData({abi:factoryArtifact.abi,bytecode:factoryArtifact.bytecode,args:[poolManager,release.hashes]})});
    const [fees,balance]=await Promise.all([publicClient.estimateFeesPerGas(),publicClient.getBalance({address:account.address})]);
    if(balance<gas*fees.maxFeePerGas)throw new Error('Insufficient deployment balance at the current estimated fee');
    console.log('Factory deployment simulation passed on chain',CHAIN_ID,'estimated gas',gas.toString());
  }
  process.exit(0);
}
if(factory==='0x0000000000000000000000000000000000000000'){
  const hash=await wallet.deployContract({abi:factoryArtifact.abi,bytecode:factoryArtifact.bytecode,args:[poolManager,release.hashes]});
  const r=await publicClient.waitForTransactionReceipt({hash});
  if(r.status!=='success'||!r.contractAddress)throw new Error('Factory deployment failed');
  factory=r.contractAddress;
  deployment={deployer:account.address,transactionHash:hash,deploymentBlock:String(r.blockNumber)};
  console.log(`PillarFactory: ${factory}`);
}
await verifyFactory(publicClient,factory,CHAIN_ID,poolManager,release);
await writeFile(out,JSON.stringify({chainId:CHAIN_ID,address:factory,...deployment,poolManager,componentCreationCodeHashes:release.hashes,factoryRuntimeHash:release.runtimeHash},null,2)+'\n');
console.log(`Factory record written to ${out}`);
