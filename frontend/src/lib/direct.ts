import {createPublicClient,http,erc20Abi} from 'viem';
import {PillarHookAbi,PillarLensAbi,PillarVaultAbi,ServiceEscrowAbi} from '../../abi/index';
import {appChain} from './chain';
export async function directSnapshot(escrow:string|null){
  const m=await fetch('/deployment.json',{cache:'no-store'}).then(r=>{if(!r.ok)throw new Error('Local deployment manifest is missing');return r.json();});
  if(!escrow||m.escrow.toLowerCase()!==escrow.toLowerCase())throw new Error('Waiting for the indexer to load this mandate. This page will retry automatically.');
  const rpc=process.env.NEXT_PUBLIC_RPC_HTTP_URL??'http://127.0.0.1:8545';
  const client=createPublicClient({chain:appChain(Number(m.chainId),rpc),transport:http(rpc)});
  if(await client.getChainId()!==Number(m.chainId))throw new Error(`RPC chain does not match manifest chain ${m.chainId}`);const sourceBlock=await client.getBlockNumber({cacheTime:0}),sourceTimestamp=(await client.getBlock({blockNumber:sourceBlock})).timestamp;
  const terms=await client.readContract({address:m.escrow,abi:ServiceEscrowAbi,functionName:'getTerms',blockNumber:sourceBlock}) as any;
  const contracts=[
    {address:m.escrow,abi:ServiceEscrowAbi,functionName:'state'},{address:m.escrow,abi:ServiceEscrowAbi,functionName:'funded'},
    {address:m.escrow,abi:ServiceEscrowAbi,functionName:'previewSettlement'},{address:m.hook,abi:PillarHookAbi,functionName:'getConfig'},{address:m.hook,abi:PillarHookAbi,functionName:'getDepth'},
    {address:m.hook,abi:PillarHookAbi,functionName:'getClock'},{address:m.hook,abi:PillarHookAbi,functionName:'getPositions'},{address:m.vault,abi:PillarVaultAbi,functionName:'canRebalance'},
    {address:m.vault,abi:PillarVaultAbi,functionName:'operator'},{address:m.vault,abi:PillarVaultAbi,functionName:'lastRebalanceAt'},
    {address:m.lens,abi:PillarLensAbi,functionName:'slot0',args:[m.poolManager,m.poolId]},
    {address:m.token0.address,abi:erc20Abi,functionName:'balanceOf',args:[m.vault]},{address:m.token1.address,abi:erc20Abi,functionName:'balanceOf',args:[m.vault]},
    {address:m.escrow,abi:ServiceEscrowAbi,functionName:'claimable',args:[terms.buyer]},{address:m.escrow,abi:ServiceEscrowAbi,functionName:'claimable',args:[terms.managerRecipient]},{address:m.escrow,abi:ServiceEscrowAbi,functionName:'claimable',args:[terms.platformRecipient]}
  ] as const;
  const [state,funded,settlement,config,depth,clock,positions,readiness,operator,lastRebalanceAt,slot0,idle0,idle1,claimsBuyer,claimsManager,claimsPlatform]=await Promise.all(contracts.map(contract=>client.readContract({...contract,blockNumber:sourceBlock} as any)));
  const lifecycle=Number(state);return JSON.parse(JSON.stringify({chainId:m.chainId,sourceBlock:sourceBlock.toString(),sourceTimestamp,provisional:![3,4,5].includes(lifecycle),codeVersion:{compiler:m.compiler,sourceCommit:m.sourceCommit,termsHash:m.termsHash,policyHash:m.policyHash},addresses:{hook:m.hook,vault:m.vault,escrow:m.escrow,poolManager:m.poolManager},assets:{token0:m.token0,token1:m.token1,payment:m.paymentToken},terms,state:lifecycle,funded,settlement,config,depth,clock,positions,readiness,operator,lastRebalanceAt,slot0,balances:{idle0,idle1},claims:{buyer:claimsBuyer,manager:claimsManager,platform:claimsPlatform},timeline:[],qualificationIntervals:[],manifest:m},(_,v)=>typeof v==='bigint'?v.toString():v));
}
