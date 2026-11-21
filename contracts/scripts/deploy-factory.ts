import {readFile,writeFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {createPublicClient,createWalletClient,http} from '../../backend/vendor/viem.ts';
import {privateKeyToAccount} from '../../backend/vendor/viem-accounts.ts';
import {CONTRACTS_DIR,REPO_ROOT} from './paths.ts';
import type {Address,Hex} from '../../backend/vendor/viem.ts';

const RPC=process.env.RPC_HTTP_URL??'https://unichain-sepolia-rpc.publicnode.com';
const CHAIN_ID=Number(process.env.CHAIN_ID??1301);
const KEY=process.env.PRIVATE_KEY as Hex|undefined;
if(!KEY||!/^0x[0-9a-fA-F]{64}$/.test(KEY))throw new Error('PRIVATE_KEY required');
const account=privateKeyToAccount(KEY);
const chain={id:CHAIN_ID,name:'Unichain Sepolia',nativeCurrency:{name:'Ether',symbol:'ETH',decimals:18},rpcUrls:{default:{http:[RPC]}}};
const publicClient=createPublicClient({chain,transport:http(RPC)});
const wallet=createWalletClient({account,chain,transport:http(RPC)});

async function artifact(name:string){const a=JSON.parse(await readFile(resolve(CONTRACTS_DIR,'out',`${name}.sol`,`${name}.json`),'utf8'));return {abi:a.abi,bytecode:a.bytecode.object};}

const factoryArtifact=await artifact('PillarFactory');
let factory=(process.env.FACTORY_ADDRESS??'0x0000000000000000000000000000000000000000') as Address;
if(factory==='0x0000000000000000000000000000000000000000'){
  const hash=await wallet.deployContract({abi:factoryArtifact.abi,bytecode:factoryArtifact.bytecode});
  const r=await publicClient.waitForTransactionReceipt({hash});
  if(r.status!=='success'||!r.contractAddress)throw new Error('Factory deployment failed');
  factory=r.contractAddress;
  console.log(`PillarFactory: ${factory}`);
}
const out=resolve(REPO_ROOT,'deployments',`factory-${CHAIN_ID}.json`);
await writeFile(out,JSON.stringify({chainId:CHAIN_ID,address:factory,deployer:account.address},null,2)+'\n');
console.log(`Factory record written to ${out}`);
