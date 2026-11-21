import {readFile,writeFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {createPublicClient,createWalletClient,http,parseEventLogs,type Address,type Hex} from '../../backend/vendor/viem.ts';
import {privateKeyToAccount} from '../../backend/vendor/viem-accounts.ts';
import {PillarFactoryAbi} from '../../backend/abi/index.ts';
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
const input=JSON.parse(process.env.MANDATE_JSON??'{}');
if(!input.initCodes||!input.salts||!input.key||!input.terms)throw new Error('MANDATE_JSON must contain initCodes, salts, key, terms');

const {request}=await publicClient.simulateContract({account,address:factory,abi:PillarFactoryAbi as any,
  functionName:'createMandate',args:[input.initCodes,input.salts,input.key,BigInt(input.price??'79228162514264337593543950336'),input.terms,1000]});
const hash=await wallet.writeContract(request);
const r=await publicClient.waitForTransactionReceipt({hash});
if(r.status!=='success')throw new Error('createMandate failed');
const parsed=parseEventLogs({abi:PillarFactoryAbi as any,logs:r.logs}) as any[];
const created=parsed.find(log=>log.eventName==='MandateCreated');
const mandate=created?.args as any;
const out=resolve(REPO_ROOT,'deployments',`mandate-${CHAIN_ID}-${mandate?.mandateId??Date.now()}.json`);
await writeFile(out,JSON.stringify({chainId:CHAIN_ID,factory,transactionHash:hash,mandate:mandate?Object.fromEntries(Object.entries(mandate).map(([k,v])=>[k,String(v)])):null},null,2)+'\n');
console.log(`Mandate created: ${mandate?.mandateId} at escrow ${mandate?.escrow}`);
