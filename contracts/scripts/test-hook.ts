/**
 * One-command Unichain Sepolia smoke test for the Pillar hook stack.
 *
 *   PRIVATE_KEY=0x... pnpm test:hook
 *
 * Optional: RPC_HTTP_URL=https://... CHAIN_ID=1301
 *
 * The key only signs transactions; nothing is sent anywhere. The script uses
 * the deployed long-lived factory and public mock assets, then walks the full
 * service lifecycle: mint -> create -> fund -> follow -> seed -> activate ->
 * swap -> repair -> finalize -> claim -> follower redeem/yield.
 */
import {readFile,writeFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {
  createPublicClient,createWalletClient,http,getAddress,parseEventLogs,parseUnits,
  type Abi,type Address,type Hex
} from '../../frontend/vendor/viem.ts';
import {privateKeyToAccount} from '../../frontend/vendor/viem-accounts.ts';
import {factoryRelease,verifyFactory} from '../../frontend/src/server/chain/factory-release.ts';
import {buildMandateCreation} from '../../frontend/src/server/strategy/mandates.ts';
import {ChainReader} from '../../frontend/src/server/chain/reader.ts';
import {evaluateRepair} from '../../frontend/src/server/strategy/planner.ts';
import {Q96,floorTick,liquidityFor,sqrt} from '../../frontend/shared/math.ts';
import type {Manifest} from '../../frontend/shared/types.ts';
import {
  PillarFactoryAbi,PillarHookAbi,PillarVaultAbi,ServiceEscrowAbi,FollowerBookAbi,
  PillarLensAbi,PoolSwapTestAbi,TestTokenAbi
} from '../../frontend/abi/index.ts';
import {REPO_ROOT} from './paths.ts';

const RPC=process.env.RPC_HTTP_URL??'https://sepolia.unichain.org';
const CHAIN_ID=Number(process.env.CHAIN_ID??1301);
const KEY=process.env.PRIVATE_KEY as Hex|undefined;
if(!KEY||!/^0x[0-9a-fA-F]{64}$/.test(KEY))throw new Error('PRIVATE_KEY=0x<64 hex chars> is required');
if(CHAIN_ID!==1301)throw new Error('This test is pinned to Unichain Sepolia (CHAIN_ID=1301)');

const account=privateKeyToAccount(KEY);
const chain={id:CHAIN_ID,name:'Unichain Sepolia',nativeCurrency:{name:'Ether',symbol:'ETH',decimals:18},rpcUrls:{default:{http:[RPC]}}};
const client=createPublicClient({chain,transport:http(RPC)});
const wallet=createWalletClient({account,chain,transport:http(RPC)});
if(await client.getChainId()!==CHAIN_ID)throw new Error('RPC chain does not match CHAIN_ID');
const balance=await client.getBalance({address:account.address});
if(balance<parseUnits('0.002',18))throw new Error('Need at least 0.002 testnet ETH for gas; use a Unichain Sepolia faucet');

const record=JSON.parse(await readFile(resolve(REPO_ROOT,'deployments',`factory-${CHAIN_ID}.json`),'utf8'));
const reference=JSON.parse(await readFile(resolve(REPO_ROOT,'deployments',`${CHAIN_ID}.json`),'utf8'));
const factory=getAddress(record.address);
const poolManager=getAddress(reference.poolManager);
await verifyFactory(client,factory,CHAIN_ID,poolManager,factoryRelease());
const token0=getAddress(reference.token0.address),token1=getAddress(reference.token1.address);
const payment=getAddress(reference.paymentToken.address);
const lens=getAddress(reference.lens),swapRouter=getAddress(reference.swapRouter);
const release=factoryRelease();

const receipts:Record<string,Hex>={};
const gasFor=async(call:any,cap=2n**24n)=>{
  const gas=await client.estimateContractGas(call);
  if(gas>cap)throw new Error(`Transaction needs ${gas} gas, above cap ${cap}`);
  return gas+65536n<cap?gas+65536n:gas;
};
const send=async(label:string,address:Address,abi:Abi,functionName:string,args:readonly unknown[],fixedGas?:bigint)=>{
  process.stdout.write(`${label} … `);
  const call={account,address,abi,functionName,args} as const;
  const gas=fixedGas??await gasFor(call);
  const {request}=await client.simulateContract({...call,gas} as any);
  const hash=await wallet.writeContract({...request,account} as any);
  const r=await client.waitForTransactionReceipt({hash});
  if(r.status!=='success'||r.to?.toLowerCase()!==address.toLowerCase())throw new Error(`${label} failed: ${hash}`);
  receipts[label]=hash;
  console.log(hash);
  return r;
};
const waitFor=async(label:string,check:()=>Promise<boolean>,timeoutMs=120_000)=>{
  const deadline=Date.now()+timeoutMs;
  while(Date.now()<deadline){if(await check()){console.log(`${label}: yes`);return;}
    await new Promise(r=>setTimeout(r,1500));}
  throw new Error(`Timed out waiting for ${label}`);
};

const user=account.address;
const now=Number((await client.getBlock()).timestamp);
const rawPrice=sqrt(parseUnits('1',18)*10n**BigInt(reference.token1.decimals)*Q96*Q96/(10n**18n*10n**BigInt(reference.token0.decimals)));
const built=buildMandateCreation({
  poolManager,factory,token0,token1,manager:user,buyer:user,managerRecipient:user,
  platformRecipient:user,paymentToken:payment,budget:parseUnits('12000',6),
  durationSeconds:180n,activationDeadline:BigInt(now+86400),
  target0NetInput:parseUnits('0.1',6),target1NetInput:parseUnits('0.1',18),
  maxPriceMoveBps:100,platformFeeBps:500,initialSqrtPriceX96:rawPrice,followerBps:1000
},release.bytecodes);

console.log(`Tester: ${user} · chain ${CHAIN_ID} · factory ${factory}`);
await send('mint-usdc',token0,TestTokenAbi as Abi,'mint',[user,parseUnits('20000',6)]);
await send('mint-weth',token1,TestTokenAbi as Abi,'mint',[user,parseUnits('20',18)]);

const core=await send('create-mandate-core',factory,PillarFactoryAbi as Abi,'createMandateCore',[
  built.creationCodes.slice(0,3),built.salts.slice(0,3),built.key,BigInt(built.price),built.terms,built.policy
],15_000_000n);
const created=(parseEventLogs({abi:PillarFactoryAbi as any,eventName:'MandateCreated',logs:core.logs}) as any[])
  .find(l=>l.address.toLowerCase()===factory.toLowerCase())?.args as any;
if(!created)throw new Error('Missing MandateCreated event');
const hook=getAddress(created.hook),vault=getAddress(created.vault),escrow=getAddress(created.escrow);

await send('attach-support',factory,PillarFactoryAbi as Abi,'attachSupport',[
  created.mandateId,built.creationCodes.slice(3),built.salts.slice(3),built.key,1000
],3_000_000n);
const state=await client.readContract({address:factory,abi:PillarFactoryAbi as Abi,functionName:'mandates',args:[created.mandateId]}) as readonly [Address,Address,Address,Address,Address,Address,Hex];
const registry=getAddress(state[3]),followerBook=getAddress(state[4]);
if(followerBook==='0x0000000000000000000000000000000000000000')throw new Error('Support was not attached');
const poolId=state[6] as Hex;
console.log(`Mandate #${created.mandateId}: escrow ${escrow} · follower book ${followerBook}`);

await send('approve-follower',payment,TestTokenAbi as Abi,'approve',[followerBook,parseUnits('100',6)]);
await send('follow-deposit',followerBook,FollowerBookAbi as Abi,'deposit',[parseUnits('100',6),0n]);
await send('approve-vault-usdc',token0,TestTokenAbi as Abi,'approve',[vault,parseUnits('1000',6)]);
await send('approve-vault-weth',token1,TestTokenAbi as Abi,'approve',[vault,parseUnits('1',18)]);
await send('deposit-liquidity',vault,PillarVaultAbi as Abi,'deposit',[parseUnits('1000',6),parseUnits('1',18)]);

const lensSlot=await client.readContract({address:lens,abi:PillarLensAbi as Abi,functionName:'slot0',args:[poolManager,poolId]}) as readonly [bigint,number,number,number];
const sqrtPrice=lensSlot[0];
if(sqrtPrice===0n)throw new Error('Pool is not initialized');
const tick=Math.floor(2*Math.log(Number(sqrtPrice)/(2**96))/Math.log(1.0001));
const center=floorTick(tick,60),low=center-120,high=center+120;
const [lowerPrice,upperPrice]=await Promise.all([
  client.readContract({address:lens,abi:PillarLensAbi as Abi,functionName:'sqrtPriceAtTick',args:[low]}),
  client.readContract({address:lens,abi:PillarLensAbi as Abi,functionName:'sqrtPriceAtTick',args:[high]})
]) as [bigint,bigint];
const liquidity=liquidityFor(parseUnits('500',6),parseUnits('0.5',18),sqrtPrice,lowerPrice,upperPrice);
await send('seed-range',vault,PillarVaultAbi as Abi,'addLiquidity',[low,high,liquidity]);

await send('approve-budget',payment,TestTokenAbi as Abi,'approve',[escrow,parseUnits('12000',6)]);
await send('fund',escrow,ServiceEscrowAbi as Abi,'fund',[]);
await waitFor('depth qualified',async()=>Boolean((await client.readContract({address:hook,abi:PillarHookAbi as Abi,functionName:'getDepth'}) as unknown as readonly [bigint,bigint,boolean,boolean])[2]));
await send('activate',escrow,ServiceEscrowAbi as Abi,'activate',[]);
console.log('Service window: 180 seconds. Creating a shortfall now.');

const swapLimit=await client.readContract({address:lens,abi:PillarLensAbi as Abi,functionName:'sqrtPriceAtTick',args:[low-60]});
await send('approve-swap',token0,TestTokenAbi as Abi,'approve',[swapRouter,parseUnits('2000',6)]);
await send('mock-swap',swapRouter,PoolSwapTestAbi as Abi,'swap',[
  built.key,{zeroForOne:true,amountSpecified:-parseUnits('2000',6),sqrtPriceLimitX96:swapLimit},
  {takeClaims:false,settleUsingBurn:false},'0x'
]);
await waitFor('shortfall detected',async()=>{
  const depth=await client.readContract({address:hook,abi:PillarHookAbi as Abi,functionName:'getDepth'}) as unknown as readonly [bigint,bigint,boolean,boolean];
  return !depth[2];
});
await new Promise(r=>setTimeout(r,4000));

const manifest:Manifest={
  chainId:CHAIN_ID,network:'Unichain Sepolia',mock:true,deploymentBlock:String(core.blockNumber),
  deploymentBlockHash:core.blockHash,poolManager,poolId,
  poolKey:{...built.key,hooks:hook},hook,vault,escrow,deployer:factory,lens,swapRouter,
  token0:{address:token0,symbol:'USDC',decimals:6},token1:{address:token1,symbol:'WETH',decimals:18},
  paymentToken:{address:payment,symbol:'USDC',decimals:6},buyer:user,manager:user,operator:user,platform:user,
  metricVersion:built.terms.metricVersion,termsHash:await client.readContract({address:escrow,abi:ServiceEscrowAbi as Abi,functionName:'termsHash'}) as Hex,
  policyHash:await client.readContract({address:vault,abi:PillarVaultAbi as Abi,functionName:'policyHash'}) as Hex,
  initialSqrtPriceX96:rawPrice.toString(),registry,followerBook,compiler:'0.8.26/cancun/optimizer-1-via-ir',sourceCommit:'tester',dependencies:{},transactions:[]
};
const decision=await evaluateRepair(new ChainReader(client,manifest),true);
if(decision.status!=='repair'||!decision.plan)throw new Error(`Repair unavailable: ${decision.status}`);
await send('repair',vault,PillarVaultAbi as Abi,'rebalance',[decision.plan]);
await waitFor('depth restored',async()=>Boolean((await client.readContract({address:hook,abi:PillarHookAbi as Abi,functionName:'getDepth'}) as unknown as readonly [bigint,bigint,boolean,boolean])[2]));

const clock=await client.readContract({address:hook,abi:PillarHookAbi as Abi,functionName:'getClock'}) as unknown as readonly [{started:boolean;isSealed:boolean;startTime:bigint;endTime:bigint},bigint];
const end=Number(clock[0].endTime);
const remaining=end*1000-Date.now();
if(remaining>0)await new Promise(r=>setTimeout(r,remaining+3000));
await send('finalize',escrow,ServiceEscrowAbi as Abi,'finalize',[]);
await send('claim-manager',escrow,ServiceEscrowAbi as Abi,'claimFor',[user]);
await send('claim-platform',escrow,ServiceEscrowAbi as Abi,'claimFor',[user]);
await send('claim-buyer',escrow,ServiceEscrowAbi as Abi,'claimFor',[user]);
await send('pull-follower-yield',followerBook,FollowerBookAbi as Abi,'pullYield',[]);
await send('claim-follower-yield',followerBook,FollowerBookAbi as Abi,'claimYield',[]);
await send('redeem-follower',followerBook,FollowerBookAbi as Abi,'redeem',[parseUnits('100',6)]);

const settlement=await client.readContract({address:escrow,abi:ServiceEscrowAbi as Abi,functionName:'previewSettlement'}) as readonly [any,boolean];
const out=resolve(REPO_ROOT,'data',`tester-${CHAIN_ID}-${created.mandateId}.json`);
await writeFile(out,JSON.stringify({
  chainId:CHAIN_ID,tester:user,factory,mandateId:String(created.mandateId),escrow,hook,vault,registry,followerBook,
  receipts,settlement:Object.fromEntries(Object.entries(settlement[0]).map(([k,v])=>[k,String(v)]))
},null,2)+'\n');
console.log(`PASS · refund ${settlement[0].buyerRefund} raw · evidence ${out}`);
