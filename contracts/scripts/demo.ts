import {mkdir,writeFile} from 'node:fs/promises';import {resolve} from 'node:path';import type {Hex} from '../../frontend/vendor/viem.ts';
import {assertLocal,artifact,manifest,publicClient,receipt,rpc,wallet} from './local.ts';import {REPO_ROOT} from './paths.ts';import {ChainReader} from '../../frontend/src/server/chain/reader.ts';import {Keeper} from '../../frontend/src/server/keeper.ts';import {planRepair} from '../../frontend/src/server/strategy/planner.ts';import type {Config} from '../../frontend/src/server/config.ts';
await assertLocal();const m=await manifest();const token=await artifact('LocalToken'),router=await artifact('PoolSwapTest'),lens=await artifact('PillarLens'),hook=await artifact('PillarHook'),vault=await artifact('PillarVault'),escrow=await artifact('ServiceEscrow');
const manager=wallet(0),operator=wallet(2),transactions:Record<string,Hex>={};
async function write(account:typeof manager,address:any,abi:any,functionName:string,args:any[]=[]){const {request}=await publicClient.simulateContract({account:account.account,address,abi,functionName,args});const hash=await account.writeContract(request);await receipt(hash);return hash;}
async function nextBlockAt(timestamp:bigint){await (publicClient.request as any)({method:'evm_setNextBlockTimestamp',params:[Number(timestamp)]});}
async function mineAt(timestamp:bigint){await nextBlockAt(timestamp);await (publicClient.request as any)({method:'evm_mine',params:[]});}
for(const asset of [m.token0.address,m.token1.address])transactions[`approve-${asset}`]=await write(manager,asset,token.abi,'approve',[m.swapRouter,10n**30n]);
const [initialClock]=await publicClient.readContract({address:m.hook,abi:hook.abi,functionName:'getClock'}) as readonly [any,bigint],start=BigInt(initialClock.startTime);await nextBlockAt(start+600n);
const limit=await publicClient.readContract({address:m.lens,abi:lens.abi,functionName:'sqrtPriceAtTick',args:[-180]}) as bigint;
transactions.shortfall=await write(manager,m.swapRouter,router.abi,'swap',[m.poolKey,{zeroForOne:true,amountSpecified:-(10n**20n),sqrtPriceLimitX96:limit},{takeClaims:false,settleUsingBurn:false},'0x']);
let depth=await publicClient.readContract({address:m.hook,abi:hook.abi,functionName:'getDepth'}) as readonly [bigint,bigint,boolean,boolean];if(depth[2])throw new Error('Expected a real shortfall after the swap');
await mineAt(start+1199n);const reader=new ChainReader(publicClient as any,m),plan=await planRepair(reader);if(!plan)throw new Error('Planner skipped a shortfall');
const max=await publicClient.readContract({address:m.vault,abi:vault.abi,functionName:'maxPositionLiquidity'}) as bigint;
let insufficientInventory=false;try{await publicClient.simulateContract({account:operator.account,address:m.vault,abi:vault.abi,functionName:'rebalance',args:[{...plan,targets:[{...plan.targets[0],liquidity:max}]}]});}catch{insufficientInventory=true;}
if(!insufficientInventory)throw new Error('The insufficient-inventory demonstration unexpectedly simulated successfully');
// Public Anvil account 2 key; assertLocal above rejects any non-local/non-Anvil RPC.
const operatorKey='0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a' as const;const keeperConfig:Config={rpcUrl:rpc,logsRpcUrl:rpc,manifest:m,confirmations:0,keeperEnabled:true,keeperPrivateKey:operatorKey};const keeper=new Keeper(publicClient as any,reader,keeperConfig);
await nextBlockAt(start+1200n);const repair=await keeper.cycle();if(typeof repair!=='string'||!repair.startsWith('0x'))throw new Error(`Keeper did not broadcast a repair: ${repair}`);transactions.repair=repair as Hex;const repairReceipt=await receipt(transactions.repair);
if(repairReceipt.status!=='success')throw new Error(`Keeper repair reverted: ${repairReceipt.status}`);depth=await publicClient.readContract({address:m.hook,abi:hook.abi,functionName:'getDepth'}) as typeof depth;if(!depth[2])throw new Error('Repair did not restore service');
await mineAt(start+3600n);transactions.finalize=await write(manager,m.escrow,escrow.abi,'finalize');
const [result,provisional]=await publicClient.readContract({address:m.escrow,abi:escrow.abi,functionName:'previewSettlement'}) as readonly [any,boolean];
if(provisional||result.qualifiedSeconds!==3000n||result.managerPayment!==9500n*10n**6n||result.platformFee!==500n*10n**6n||result.buyerRefund!==2000n*10n**6n)throw new Error(`Settlement mismatch: ${JSON.stringify(result,(_,v)=>typeof v==='bigint'?v.toString():v)}`);
const evidence={chainId:31337,escrow:m.escrow,activationTimestamp:initialClock.startTime.toString(),transactions,repairExecutor:'keeper',keeperStatus:repairReceipt.status,shortfallSeconds:'600',insufficientInventorySimulationRejected:true,
  qualifiedSeconds:result.qualifiedSeconds.toString(),grossEarned:result.grossEarned.toString(),managerPayment:result.managerPayment.toString(),platformFee:result.platformFee.toString(),buyerRefund:result.buyerRefund.toString()};
await mkdir(resolve(REPO_ROOT,'deployments'),{recursive:true});await writeFile(resolve(REPO_ROOT,'deployments/demo-evidence.json'),JSON.stringify(evidence,null,2)+'\n');console.log(JSON.stringify(evidence,null,2));
