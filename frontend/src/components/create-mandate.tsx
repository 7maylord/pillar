'use client';
import {useState} from 'react';
import {createPublicClient,createWalletClient,custom,http,getAddress,parseEventLogs,parseUnits,type Address} from 'viem';
import {PillarFactoryAbi} from '../../abi/index';
import {json} from '../../shared/types';
import {actionError} from '../../shared/errors';
import {appChain,chainHex} from '../lib/chain';
import {sqrt,Q96} from '../../shared/math';
import {short} from '../lib/format';

const API=process.env.NEXT_PUBLIC_READ_API_URL??'http://127.0.0.1:3001';
// Unichain Sepolia applies EIP-7825 to ordinary wallet transactions.
const SEPOLIA_TRANSACTION_GAS_CAP=2n**24n;
// Explicit wallet gas limits. The core deployment estimates near 11.5M; 15M is
// safely below the EIP-7825 cap and prevents wallets from proposing a higher limit.
const CORE_GAS_LIMIT=15_000_000n;
const SUPPORT_GAS_LIMIT=3_000_000n;
declare global{interface Window{ethereum?:{request(args:{method:string;params?:unknown[]}):Promise<unknown>}}}

export function CreateMandate({chainId,factory,tokens,payment,platform,onCreated}:{
  chainId:number;factory:Address|null;tokens:readonly {address:Address;symbol:string;decimals:number}[];payment:{address:Address;symbol:string;decimals:number};platform:Address;onCreated:(escrow:Address)=>void;
}){
  const [open,setOpen]=useState(false),[status,setStatus]=useState(''),[submitting,setSubmitting]=useState(false);
  const [buyer,setBuyer]=useState(''),[price,setPrice]=useState('1'),[target0,setTarget0]=useState('1'),[target1,setTarget1]=useState('1');
  const [budget,setBudget]=useState('12000'),[duration,setDuration]=useState('180'),[activationWindow,setActivationWindow]=useState('86400');
  const rpc=process.env.NEXT_PUBLIC_RPC_HTTP_URL??'https://unichain-sepolia-rpc.publicnode.com';
  const chain=appChain(chainId,rpc);
  const connect=async()=>{if(!window.ethereum)throw new Error('Install an injected wallet');const [a]=await window.ethereum.request({method:'eth_requestAccounts'}) as Address[];
    const current=await window.ethereum.request({method:'eth_chainId'});if(current!==chainHex(chainId))await window.ethereum.request({method:'wallet_switchEthereumChain',params:[{chainId:chainHex(chainId)}]});return a;};

  const submit=async()=>{
    if(submitting)return;
    setSubmitting(true);
    try{
      if(!factory)throw new Error('No factory is configured');
      if(tokens.length!==2)throw new Error('Two pool tokens are required');
      setStatus('Mining hook address…');
      const a=await connect();
      const publicClient=createPublicClient({chain,transport:http(rpc)});
      const block=await publicClient.getBlock();
      const now=Number(block.timestamp);
      const [t0,t1]=BigInt(tokens[0].address)<BigInt(tokens[1].address)?[tokens[0],tokens[1]]:[tokens[1],tokens[0]];
      const rawPrice=sqrt(parseUnits(price,18)*10n**BigInt(t1.decimals)*Q96*Q96/(10n**18n*10n**BigInt(t0.decimals)));
      const body={input:{
        token0:t0.address,token1:t1.address,manager:a,buyer:buyer?getAddress(buyer):a,managerRecipient:a,
        platformRecipient:platform,paymentToken:payment.address,budget:parseUnits(budget,payment.decimals),
        durationSeconds:BigInt(duration),activationDeadline:BigInt(now+Number(activationWindow)),
        target0NetInput:parseUnits(target0,t0.decimals),target1NetInput:parseUnits(target1,t1.decimals),
        maxPriceMoveBps:100,platformFeeBps:500,initialSqrtPriceX96:rawPrice,followerBps:1000
      }};
      const response=await fetch(`${API}/factory/build`,{method:'POST',headers:{'content-type':'application/json'},body:json(body)});
      if(!response.ok)throw new Error((await response.json()).error??'Build failed');
      const built=await response.json();
      setStatus('Checking the gas needed to deploy the mandate core…');
      const wallet=createWalletClient({account:a,chain,transport:custom(window.ethereum!)});
      const limit=chainId===1301&&SEPOLIA_TRANSACTION_GAS_CAP<block.gasLimit?SEPOLIA_TRANSACTION_GAS_CAP:block.gasLimit;
      const sendCapped=async(call:any,label:string,gasLimit:bigint)=>{
        const gas=await publicClient.estimateContractGas(call);
        if(gas>gasLimit)throw new Error(`${label} needs ${gas.toLocaleString()} gas; the fixed wallet limit is ${gasLimit.toLocaleString()}.`);
        if(gasLimit>=limit)throw new Error(`${label} gas limit must remain below the chain cap of ${limit.toLocaleString()}.`);
        const {request}=await publicClient.simulateContract({...call,gas:gasLimit});
        setStatus(`Confirm in your wallet: ${label} (gas limit ${gasLimit.toLocaleString()}).`);
        const hash=await wallet.writeContract(request);
        setStatus(`Pending ${label}: ${hash.slice(0,10)}…`);
        const receipt=await publicClient.waitForTransactionReceipt({hash});
        if(receipt.status!=='success')throw new Error(`${label} transaction failed`);
        return receipt;
      };
      const coreCodes=built.creationCodes.slice(0,3) as [string,string,string];
      const coreSalts=built.salts.slice(0,3) as [string,string,string];
      const coreReceipt=await sendCapped({account:a,address:factory,abi:PillarFactoryAbi,functionName:'createMandateCore',
        args:[coreCodes,coreSalts,built.key,BigInt(built.price),built.terms,built.policy]},'create mandate core',CORE_GAS_LIMIT);
      const created=parseEventLogs({abi:PillarFactoryAbi,eventName:'MandateCreated',logs:coreReceipt.logs})
        .find(log=>log.address.toLowerCase()===factory.toLowerCase())?.args;
      if(!created)throw new Error('Missing mandate creation event');
      const supportCodes=built.creationCodes.slice(3) as [string,string];
      const supportSalts=built.salts.slice(3) as [string,string];
      await sendCapped({account:a,address:factory,abi:PillarFactoryAbi,functionName:'attachSupport',
        args:[created.mandateId,supportCodes,supportSalts,built.key,built.followerBps]},'attach curator and follower book',SUPPORT_GAS_LIMIT);
      setStatus(`Mandate created · escrow ${short(String(created.escrow))}`);
      onCreated(created.escrow);
    }catch(e){setStatus(actionError(e));}
    finally{setSubmitting(false);}
  };

  if(!open)return <button className="ghost" disabled={!factory} onClick={()=>setOpen(true)}>Create mandate</button>;
  return <section className="panel"><div className="section-head"><div><span className="eyebrow">Factory</span><h2>Create a new mandate</h2></div><button className="ghost" onClick={()=>setOpen(false)}>Close</button></div>
    <p className="muted">One factory transaction deploys a fresh hook, vault, escrow, registry and follower book. The hook address is mined off-chain for the required permissions.</p>
    <div className="control"><label>Budget ({payment.symbol})<input value={budget} onChange={e=>setBudget(e.target.value)} inputMode="decimal"/></label>
      <label>Buyer wallet (defaults to connected wallet)<input value={buyer} onChange={e=>setBuyer(e.target.value)}/></label>
      <label>Initial price ({tokens[1]?.symbol} per {tokens[0]?.symbol})<input value={price} onChange={e=>setPrice(e.target.value)}/></label>
      <label>Depth target ({tokens[0]?.symbol})<input value={target0} onChange={e=>setTarget0(e.target.value)}/></label>
      <label>Depth target ({tokens[1]?.symbol})<input value={target1} onChange={e=>setTarget1(e.target.value)}/></label>
      <label>Service duration (seconds)<input value={duration} onChange={e=>setDuration(e.target.value)} inputMode="numeric"/></label>
      <label>Activation window (seconds)<input value={activationWindow} onChange={e=>setActivationWindow(e.target.value)} inputMode="numeric"/></label></div>
    <button disabled={!factory||submitting} onClick={()=>void submit()}>Mine &amp; create</button>
    <p className="tx-status" aria-live="polite">{status||'Connect a wallet, then mine and create.'}</p>
  </section>;
}
