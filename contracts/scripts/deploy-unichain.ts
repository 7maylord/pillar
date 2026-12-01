import {mkdir,readFile,writeFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {
  concat,createPublicClient,createWalletClient,encodeDeployData,getCreate2Address,
  http,keccak256,padHex,toHex,type Address,type Chain,type Hex
} from '../../frontend/vendor/viem.ts';
import {privateKeyToAccount} from '../../frontend/vendor/viem-accounts.ts';
import {CONTRACTS_DIR,REPO_ROOT} from './paths.ts';
import {Q96} from '../../frontend/shared/math.ts';
import type {Manifest} from '../../frontend/shared/types.ts';

const RPC_HTTP_URL=process.env.RPC_HTTP_URL??'https://unichain-sepolia-rpc.publicnode.com';
const CHAIN_ID=Number(process.env.CHAIN_ID??1301);
const PRIVATE_KEY=process.env.PRIVATE_KEY as Hex|undefined;
if(!PRIVATE_KEY||!/^0x[0-9a-fA-F]{64}$/.test(PRIVATE_KEY))throw new Error('PRIVATE_KEY must be a 32-byte hex key');
const POOL_MANAGER=(process.env.POOL_MANAGER??'0x00B036B58a818B1BC34d502D3fE730Db729e62AC') as Address;
const AUTO_ACTIVATE=process.env.AUTO_ACTIVATE==='true';

const chain={id:CHAIN_ID,name:'Unichain Sepolia',nativeCurrency:{name:'Ether',symbol:'ETH',decimals:18},
  rpcUrls:{default:{http:[RPC_HTTP_URL]}}} as Chain;
const account=privateKeyToAccount(PRIVATE_KEY);
const publicClient=createPublicClient({chain,transport:http(RPC_HTTP_URL)});
const wallet=createWalletClient({account,chain,transport:http(RPC_HTTP_URL)});
if(await publicClient.getChainId()!==CHAIN_ID)throw new Error(`RPC chain does not match CHAIN_ID ${CHAIN_ID}`);

const manager=account.address;
const buyer=(process.env.BUYER_ADDRESS??manager) as Address;
const operator=(process.env.OPERATOR_ADDRESS??manager) as Address;
const platform=(process.env.PLATFORM_ADDRESS??manager) as Address;
const transactions:Hex[]=[];

async function artifact(name:string):Promise<{abi:any;bytecode:Hex}>{
  const a=JSON.parse(await readFile(resolve(CONTRACTS_DIR,'out',`${name}.sol`,`${name}.json`),'utf8'));
  return {abi:a.abi,bytecode:a.bytecode.object};
}
async function receipt(hash:Hex){
  const r=await publicClient.waitForTransactionReceipt({hash});
  if(r.status!=='success')throw new Error(`Transaction failed: ${hash}`);
  return r;
}
async function deploy(name:string,args:readonly unknown[]=[]):Promise<Address>{
  const a=await artifact(name);
  const hash=await wallet.deployContract({abi:a.abi,bytecode:a.bytecode,args});
  transactions.push(hash);
  const r=await receipt(hash);
  if(!r.contractAddress)throw new Error(`${name} deployment returned no address`);
  console.log(`${name}: ${r.contractAddress}`);
  return r.contractAddress;
}
async function call(address:Address,abi:any,functionName:string,args:readonly unknown[]=[]){
  const {request}=await publicClient.simulateContract({account,address,abi,functionName,args});
  const hash=await wallet.writeContract(request);
  transactions.push(hash);
  return receipt(hash);
}

// Testnet beta uses mock assets minted by this script unless real addresses are supplied.
let token0=(process.env.TOKEN0??'0x0000000000000000000000000000000000000000') as Address;
let token1=(process.env.TOKEN1??'0x0000000000000000000000000000000000000000') as Address;
const tokenArtifact=await artifact('TestToken');
let symbols:Record<string,string>,decimals:Record<string,number>;
if(token0==='0x0000000000000000000000000000000000000000'||token1==='0x0000000000000000000000000000000000000000'){
  const weth=await deploy('TestToken',['WETH',18]);
  const usdc=await deploy('TestToken',['USDC',6]);
  [token0,token1]=BigInt(weth)<BigInt(usdc)?[weth,usdc]:[usdc,weth];
  symbols={[weth]:'WETH',[usdc]:'USDC'};
  decimals={[weth]:18,[usdc]:6};
}else{
  symbols={[token0]:process.env.SYMBOL0??'T0',[token1]:process.env.SYMBOL1??'T1'};
  decimals={[token0]:Number(process.env.DECIMALS0??18),[token1]:Number(process.env.DECIMALS1??6)};
}
// Budget is denominated in 6-decimal units; always bind the 6-decimal mock as payment.
const paymentToken=decimals[token0]===6?token0:token1;
const lens=await deploy('PillarLens');
const swapRouter=await deploy('PoolSwapTest',[POOL_MANAGER]);
const bootstrap=await deploy('PillarDeployer',[POOL_MANAGER,token0,token1,paymentToken]);

const config={currency0:token0,currency1:token1,fee:3000,tickSpacing:60,initialSqrtPriceX96:Q96,
  target0NetInput:10n**15n,target1NetInput:10n**15n,maxPriceMoveBps:100,durationSeconds:3600n};
const hookArtifact=await artifact('PillarHook');
const hookInit=encodeDeployData({abi:hookArtifact.abi,bytecode:hookArtifact.bytecode,args:[POOL_MANAGER,bootstrap,config]});
const initHash=keccak256(hookInit);let hookSalt:Hex='0x'+'00'.repeat(32) as Hex;let hook=bootstrap;
for(let i=0;i<100000;i++){
  const salt=padHex(toHex(i),{size:32});
  const address=getCreate2Address({from:bootstrap,salt,bytecodeHash:initHash});
  if((BigInt(address)&0x3fffn)===0x2fc0n){hookSalt=salt;hook=address;break;}
}
if(hook===bootstrap)throw new Error('Could not mine hook permissions');
const vaultArtifact=await artifact('PillarVault');const vaultSalt=keccak256(toHex('PILLAR_VAULT'));
const poolKey={currency0:token0,currency1:token1,fee:3000,tickSpacing:60,hooks:hook};
const poolId=keccak256(concat([padHex(token0,{size:32}),padHex(token1,{size:32}),padHex(toHex(3000),{size:32}),padHex(toHex(60),{size:32}),padHex(hook,{size:32})]));
const policy={minWidth:240,maxWidth:12000,maxCenterShift:600,maxTickDrift:60,cooldown:60,maxPlanLifetime:60,
  maxFractionMoved:10000,approvedPool:poolId,version:1};
const vaultInit=encodeDeployData({abi:vaultArtifact.abi,bytecode:vaultArtifact.bytecode,args:[POOL_MANAGER,hook,manager,bootstrap,policy]});
const vault=getCreate2Address({from:bootstrap,salt:vaultSalt,bytecodeHash:keccak256(vaultInit)});
const escrowArtifact=await artifact('ServiceEscrow');const escrowSalt=keccak256(toHex('PILLAR_ESCROW'));
const now=Number((await publicClient.getBlock()).timestamp);
const metricVersion=keccak256(toHex('POOL_RELATIVE_NET_INPUT_V1'));
const terms={buyer,manager,managerRecipient:manager,platformRecipient:platform,paymentToken,
  budget:12000n*10n**6n,durationSeconds:3600n,activationDeadline:BigInt(now+3600),target0NetInput:10n**15n,
  target1NetInput:10n**15n,maxPriceMoveBps:100,platformFeeBps:500,metricVersion,poolId};
const escrowInit=encodeDeployData({abi:escrowArtifact.abi,bytecode:escrowArtifact.bytecode,args:[terms,hook,vault,bootstrap]});
const escrow=getCreate2Address({from:bootstrap,salt:escrowSalt,bytecodeHash:keccak256(escrowInit)});
const deployerArtifact=await artifact('PillarDeployer');
await call(bootstrap,deployerArtifact.abi,'deploy',[[hookInit,vaultInit,escrowInit],[hookSalt,vaultSalt,escrowSalt],poolKey,Q96]);

const registry=await deploy('CuratorRegistry',[escrow]);
await call(escrow,escrowArtifact.abi,'setRegistry',[registry]);
const followerBook=await deploy('FollowerBook',[token0,token1,escrow]);
await call(escrow,escrowArtifact.abi,'setFollowerRecipient',[followerBook,1000]);

if(process.env.TOKEN0===undefined||process.env.TOKEN1===undefined){
  for(const [to,amount,token] of [[manager,10n**30n,token0],[manager,10n**30n,token1],[buyer,12000n*10n**6n,paymentToken]] as const){
    await call(token,tokenArtifact.abi,'mint',[to,amount]);
  }
}
for(const token of [token0,token1])await call(token,tokenArtifact.abi,'approve',[vault,10n**30n]);
for(const [fn,args] of [['deposit',[10n**24n,10n**24n]],['addLiquidity',[-120,120,10n**18n]],['setOperator',[operator]]] as const){
  await call(vault,vaultArtifact.abi,fn,args);
}
// Buyer approval and funding are separate transactions; the buyer may be a different signer.
await call(paymentToken,tokenArtifact.abi,'approve',[escrow,terms.budget]);
await call(escrow,escrowArtifact.abi,'fund',[]);
if(AUTO_ACTIVATE)await call(escrow,escrowArtifact.abi,'activate',[]);

const termsHash=await publicClient.readContract({address:escrow,abi:escrowArtifact.abi,functionName:'termsHash'}) as Hex;
const policyHash=await publicClient.readContract({address:vault,abi:vaultArtifact.abi,functionName:'policyHash'}) as Hex;
let sourceCommit='uncommitted';try{sourceCommit=(await import('node:child_process')).execFileSync('git',['rev-parse','--verify','HEAD'],{encoding:'utf8',stdio:['ignore','pipe','ignore']}).trim();}catch{}
const deployedBlock=await publicClient.getBlockNumber();
const deployedHash=(await publicClient.getBlock({blockNumber:deployedBlock})).hash;
const manifest:Manifest={chainId:CHAIN_ID,network:'Unichain Sepolia',mock:true,deploymentBlock:deployedBlock.toString(),deploymentBlockHash:deployedHash,
  poolManager:POOL_MANAGER,poolId,poolKey,hook,vault,escrow,deployer:bootstrap,lens,swapRouter,
  token0:{address:token0,symbol:symbols[token0],decimals:decimals[token0]},token1:{address:token1,symbol:symbols[token1],decimals:decimals[token1]},
  paymentToken:{address:paymentToken,symbol:symbols[paymentToken]??'USDC',decimals:decimals[paymentToken]??6},
  buyer,manager,operator,platform,metricVersion,termsHash,policyHash,initialSqrtPriceX96:Q96.toString(),registry,followerBook,
  compiler:'0.8.26/cancun/optimizer-1-via-ir',sourceCommit,
  dependencies:JSON.parse(await readFile(resolve(REPO_ROOT,'dependencies.lock.json'),'utf8')),transactions};
for(const directory of [resolve(REPO_ROOT,'deployments'),resolve(REPO_ROOT,'frontend/public')])await mkdir(directory,{recursive:true});
await writeFile(resolve(REPO_ROOT,'deployments',`${CHAIN_ID}.json`),JSON.stringify(manifest,null,2)+'\n');
await writeFile(resolve(REPO_ROOT,'frontend/public/deployment.json'),JSON.stringify(manifest,null,2)+'\n');
console.log(`Pillar testnet stack deployed: ${escrow}`);
