import {readFile,writeFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {createPublicClient,createWalletClient,http,parseEventLogs,type Address,type Hex} from '../../frontend/vendor/viem.ts';
import {privateKeyToAccount} from '../../frontend/vendor/viem-accounts.ts';
import {PillarFactoryAbi} from '../../frontend/abi/index.ts';
import {factoryRelease,verifyFactory} from '../../frontend/src/server/chain/factory-release.ts';
import {REPO_ROOT} from './paths.ts';

const RPC=process.env.RPC_HTTP_URL??'https://unichain-sepolia-rpc.publicnode.com';
const CHAIN_ID=Number(process.env.CHAIN_ID??1301);
const KEY=process.env.PRIVATE_KEY as Hex|undefined;
if(!KEY||!/^0x[0-9a-fA-F]{64}$/.test(KEY))throw new Error('PRIVATE_KEY required');
const account=privateKeyToAccount(KEY);
const chain={id:CHAIN_ID,name:'Unichain Sepolia',nativeCurrency:{name:'Ether',symbol:'ETH',decimals:18},rpcUrls:{default:{http:[RPC]}}};
const publicClient=createPublicClient({chain,transport:http(RPC)});
const wallet=createWalletClient({account,chain,transport:http(RPC)});

const factoryRecord=JSON.parse(await readFile(resolve(REPO_ROOT,'deployments',`factory-${CHAIN_ID}.json`),'utf8'));
const factory=factoryRecord.address as Address;
if(await publicClient.getChainId()!==CHAIN_ID||factoryRecord.chainId!==CHAIN_ID)throw new Error('Factory and RPC must match CHAIN_ID');
if(!factoryRecord.poolManager)throw new Error('Legacy factory record. Use a factory with verified component approvals');
await verifyFactory(publicClient,factory,CHAIN_ID,factoryRecord.poolManager,factoryRelease());
const input=JSON.parse(process.env.MANDATE_JSON??'{}');
if(!input.creationCodes||!input.salts||!input.key||!input.terms||!input.policy||input.price==null||input.followerBps==null)throw new Error('Use the current /factory/build response as MANDATE_JSON');

const send=async(functionName:string,args:readonly unknown[])=>{
  const call={account,address:factory,abi:PillarFactoryAbi as any,functionName,args} as const;
  const gas=await publicClient.estimateContractGas(call);
  const limit=2n**24n;
  if(gas>limit)throw new Error(`${functionName} needs ${gas} gas, above the ${limit} transaction cap`);
  const {request}=await publicClient.simulateContract({...call,gas:gas+65536n<limit?gas+65536n:gas});
  const hash=await wallet.writeContract({...request,account} as any);
  const r=await publicClient.waitForTransactionReceipt({hash});
  if(r.status!=='success')throw new Error(`${functionName} failed`);
  return r;
};

const core=await send('createMandateCore',[
  input.creationCodes.slice(0,3),input.salts.slice(0,3),input.key,BigInt(input.price),input.terms,input.policy
]);
const created=(parseEventLogs({abi:PillarFactoryAbi as any,eventName:'MandateCreated',logs:core.logs}) as any[])
  .find(log=>log.address.toLowerCase()===factory.toLowerCase())?.args as any;
if(!created)throw new Error('Missing MandateCreated event');
const support=await send('attachSupport',[
  created.mandateId,input.creationCodes.slice(3),input.salts.slice(3),input.key,input.followerBps
]);
const out=resolve(REPO_ROOT,'deployments',`mandate-${CHAIN_ID}-${created.mandateId}.json`);
await writeFile(out,JSON.stringify({
  chainId:CHAIN_ID,factory,transactionHash:core.transactionHash,supportTransactionHash:support.transactionHash,
  mandate:Object.fromEntries(Object.entries(created).map(([k,v])=>[k,String(v)]))
},null,2)+'\n');
console.log(`Mandate created: ${created.mandateId} at escrow ${created.escrow}`);
