import {concat,encodeDeployData,getCreate2Address,keccak256,padHex,toHex,type Address,type Hex} from '../../frontend/vendor/viem.ts';
import {readFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {assertLocal,artifact,localAccount,publicClient,receipt,saveManifest,wallet} from './local.ts';
import {factoryRelease} from '../../frontend/src/server/chain/factory-release.ts';
import {REPO_ROOT} from './paths.ts';
import {sqrt,Q96} from '../../frontend/shared/math.ts';
import type {Manifest} from '../../frontend/shared/types.ts';

await assertLocal();
const manager=localAccount(0),buyer=localAccount(1),operator=localAccount(2),platform=localAccount(3);
const transactions:Hex[]=[];
async function deploy(name:string,args:readonly unknown[]=[]):Promise<Address>{
  const a=await artifact(name),w=wallet(0);
  const hash=await w.deployContract({abi:a.abi,bytecode:a.bytecode,args});transactions.push(hash);
  const r=await receipt(hash);if(!r.contractAddress)throw new Error(`${name} deployment returned no address`);return r.contractAddress;
}
const core=await deploy('PoolManager',[manager.address]);
const factory=await deploy('PillarFactory',[core,factoryRelease().hashes]);
const weth=await deploy('LocalToken',['WETH',18]);
const usdc=await deploy('LocalToken',['USDC',6]);
const [token0,token1]=BigInt(weth)<BigInt(usdc)?[weth,usdc]:[usdc,weth];
const symbols=new Map([[weth,'WETH'],[usdc,'USDC']]);
const decimals=new Map([[weth,18],[usdc,6]]);
const paymentToken=usdc;
const lens=await deploy('PillarLens');
const swapRouter=await deploy('PoolSwapTest',[core]);
const bootstrap=await deploy('PillarDeployer',[core,token0,token1,paymentToken]);
const price=Q96; // Local demo uses raw-unit parity; the UI shows the resulting decimal-adjusted orientation.
const hookArtifact=await artifact('PillarHook');
const config={currency0:token0,currency1:token1,fee:3000,tickSpacing:60,initialSqrtPriceX96:price,
  target0NetInput:10n**15n,target1NetInput:10n**15n,maxPriceMoveBps:100,durationSeconds:3600n};
const hookInit=encodeDeployData({abi:hookArtifact.abi,bytecode:hookArtifact.bytecode,args:[core,bootstrap,config]});
const initHash=keccak256(hookInit);let hookSalt:Hex='0x'+'00'.repeat(32) as Hex;let hook=bootstrap;
for(let i=0;i<100000;i++){
  const salt=padHex(toHex(i),{size:32});const address=getCreate2Address({from:bootstrap,salt,bytecodeHash:initHash});
  if((BigInt(address)&0x3fffn)===0x2fc0n){hookSalt=salt;hook=address;break;}
}
if(hook===bootstrap)throw new Error('Could not mine hook permissions');
const vaultArtifact=await artifact('PillarVault');const vaultSalt=keccak256(toHex('PILLAR_VAULT'));
const poolKey={currency0:token0,currency1:token1,fee:3000,tickSpacing:60,hooks:hook};
const poolId=keccak256(concat([padHex(token0,{size:32}),padHex(token1,{size:32}),padHex(toHex(3000),{size:32}),padHex(toHex(60),{size:32}),padHex(hook,{size:32})]));
const policy={minWidth:240,maxWidth:12000,maxCenterShift:600,maxTickDrift:60,cooldown:60,maxPlanLifetime:60,
  maxFractionMoved:10000,approvedPool:poolId,version:1};
const vaultInit=encodeDeployData({abi:vaultArtifact.abi,bytecode:vaultArtifact.bytecode,args:[core,hook,manager.address,bootstrap,policy]});
const vault=getCreate2Address({from:bootstrap,salt:vaultSalt,bytecodeHash:keccak256(vaultInit)});
const escrowArtifact=await artifact('ServiceEscrow');const escrowSalt=keccak256(toHex('PILLAR_ESCROW'));
const now=Number((await publicClient.getBlock()).timestamp);
const metricVersion=keccak256(toHex('POOL_RELATIVE_NET_INPUT_V1'));
const terms={buyer:buyer.address,manager:manager.address,managerRecipient:manager.address,platformRecipient:platform.address,
  paymentToken,budget:12000n*10n**6n,durationSeconds:3600n,activationDeadline:BigInt(now+3600),target0NetInput:10n**15n,
  target1NetInput:10n**15n,maxPriceMoveBps:100,platformFeeBps:500,metricVersion,poolId};
const escrowInit=encodeDeployData({abi:escrowArtifact.abi,bytecode:escrowArtifact.bytecode,args:[terms,hook,vault,bootstrap]});
const escrow=getCreate2Address({from:bootstrap,salt:escrowSalt,bytecodeHash:keccak256(escrowInit)});
const deployerArtifact=await artifact('PillarDeployer');
const w=wallet(0);const {request}=await publicClient.simulateContract({account:w.account,address:bootstrap,abi:deployerArtifact.abi,
  functionName:'deploy',args:[[hookInit,vaultInit,escrowInit],[hookSalt,vaultSalt,escrowSalt],poolKey,price]});
const stackHash=await w.writeContract(request);transactions.push(stackHash);const stackReceipt=await receipt(stackHash);
const registry=await deploy('CuratorRegistry',[escrow]);
const {request:bindRegistry}=await publicClient.simulateContract({account:w.account,address:escrow,abi:escrowArtifact.abi,functionName:'setRegistry',args:[registry]});
const bindHash=await w.writeContract(bindRegistry);transactions.push(bindHash);await receipt(bindHash);
const followerBook=await deploy('FollowerBook',[token0,token1,escrow]);
const {request:setFollower}=await publicClient.simulateContract({account:w.account,address:escrow,abi:escrowArtifact.abi,functionName:'setFollowerRecipient',args:[followerBook,1000]});
const followerHash=await w.writeContract(setFollower);transactions.push(followerHash);await receipt(followerHash);
const tokenArtifact=await artifact('LocalToken'),vaultAbi=vaultArtifact.abi,escrowAbi=escrowArtifact.abi;
for(const [to,amount,token] of [[manager.address,10n**30n,token0],[manager.address,10n**30n,token1],[buyer.address,12000n*10n**6n,paymentToken]] as const){
  const {request:r}=await publicClient.simulateContract({account:w.account,address:token,abi:tokenArtifact.abi,functionName:'mint',args:[to,amount]});
  const h=await w.writeContract(r);transactions.push(h);await receipt(h);
}
for(const token of [token0,token1]){const {request:r}=await publicClient.simulateContract({account:w.account,address:token,abi:tokenArtifact.abi,functionName:'approve',args:[vault,10n**30n]});const h=await w.writeContract(r);transactions.push(h);await receipt(h);}
for(const call of [['deposit',[10n**24n,10n**24n]],['addLiquidity',[-120,120,10n**18n]],['setOperator',[operator.address]]] as const){
  const {request:r}=await publicClient.simulateContract({account:w.account,address:vault,abi:vaultAbi,functionName:call[0],args:call[1]});const h=await w.writeContract(r);transactions.push(h);await receipt(h);
}
const buyerWallet=wallet(1);
for(const [address,abi,functionName,args] of [[paymentToken,tokenArtifact.abi,'approve',[escrow,terms.budget]],[escrow,escrowAbi,'fund',[]]] as const){
  const {request:r}=await publicClient.simulateContract({account:buyerWallet.account,address,abi,functionName,args});const h=await buyerWallet.writeContract(r);transactions.push(h);await receipt(h);
}
const {request:activate}=await publicClient.simulateContract({account:w.account,address:escrow,abi:escrowAbi,functionName:'activate'});
const activateHash=await w.writeContract(activate);transactions.push(activateHash);await receipt(activateHash);
const termsHash=await publicClient.readContract({address:escrow,abi:escrowAbi,functionName:'termsHash'}) as Hex;
const policyHash=await publicClient.readContract({address:vault,abi:vaultAbi,functionName:'policyHash'}) as Hex;
let sourceCommit='uncommitted';try{sourceCommit=(await import('node:child_process')).execFileSync('git',['rev-parse','--verify','HEAD'],{encoding:'utf8',stdio:['ignore','pipe','ignore']}).trim();}catch{}
const manifest:Manifest={factory,chainId:31337,network:'Anvil',mock:true,deploymentBlock:stackReceipt.blockNumber.toString(),deploymentBlockHash:stackReceipt.blockHash,
  poolManager:core,poolId,poolKey,hook,vault,escrow,deployer:bootstrap,lens,swapRouter,
  token0:{address:token0,symbol:symbols.get(token0)!,decimals:decimals.get(token0)!},token1:{address:token1,symbol:symbols.get(token1)!,decimals:decimals.get(token1)!},
  paymentToken:{address:paymentToken,symbol:'USDC',decimals:6},buyer:buyer.address,manager:manager.address,operator:operator.address,platform:platform.address,
  metricVersion,termsHash,policyHash,initialSqrtPriceX96:price.toString(),registry,followerBook,compiler:'0.8.26/cancun/optimizer-1-via-ir',sourceCommit,
  dependencies:JSON.parse(await readFile(resolve(REPO_ROOT,'dependencies.lock.json'),'utf8')),transactions};
await saveManifest(manifest);console.log(`Pillar local stack: ${escrow}`);
