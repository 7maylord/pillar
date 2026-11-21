'use client';
import {useState} from 'react';
import {createPublicClient,createWalletClient,custom,http,parseUnits,type Address,type Hex} from 'viem';
import {PillarFactoryAbi} from '../../abi/index';
import {appChain,chainHex} from '../lib/chain';
import {short} from '../lib/format';

const API=process.env.NEXT_PUBLIC_READ_API_URL??'http://127.0.0.1:3001';
declare global{interface Window{ethereum?:{request(args:{method:string;params?:unknown[]}):Promise<unknown>}}}

export function CreateMandate({chainId,factory,tokens,onCreated}:{
  chainId:number;factory:Address|null;tokens:readonly {address:Address;symbol:string;decimals:number}[];onCreated:()=>void;
}){
  const [open,setOpen]=useState(false),[status,setStatus]=useState(''),[account,setAccount]=useState<Address>();
  const [budget,setBudget]=useState('12000'),[duration,setDuration]=useState('3600'),[activationWindow,setActivationWindow]=useState('86400');
  const rpc=process.env.NEXT_PUBLIC_RPC_HTTP_URL??'https://unichain-sepolia-rpc.publicnode.com';
  const chain=appChain(chainId,rpc);
  const connect=async()=>{if(!window.ethereum)throw new Error('Install an injected wallet');const [a]=await window.ethereum.request({method:'eth_requestAccounts'}) as Address[];
    const current=await window.ethereum.request({method:'eth_chainId'});if(current!==chainHex(chainId))await window.ethereum.request({method:'wallet_switchEthereumChain',params:[{chainId:chainHex(chainId)}]});setAccount(a);return a;};

  const submit=async()=>{
    try{
      if(!factory)throw new Error('No factory is configured');
      if(tokens.length!==2)throw new Error('Two pool tokens are required');
      setStatus('Mining hook address…');
      const a=account??await connect();
      const now=Number((await createPublicClient({chain,transport:http(rpc)}).getBlock()).timestamp);
      const [t0,t1]=BigInt(tokens[0].address)<BigInt(tokens[1].address)?[tokens[0],tokens[1]]:[tokens[1],tokens[0]];
      const payment=t0.symbol.toLowerCase().includes('usdc')||t0.decimals===6?t0:t1;
      const body={input:{
        poolManager:process.env.NEXT_PUBLIC_POOL_MANAGER??'0x00B036B58a818B1BC34d502D3fE730Db729e62AC',
        token0:t0.address,token1:t1.address,manager:a,buyer:a,managerRecipient:a,
        platformRecipient:a,paymentToken:payment.address,budget:parseUnits(budget,payment.decimals),
        durationSeconds:BigInt(duration),activationDeadline:BigInt(now+Number(activationWindow)),
        target0NetInput:10n**15n,target1NetInput:10n**15n,maxPriceMoveBps:100,platformFeeBps:500,
        initialSqrtPriceX96:1n<<96n,followerBps:1000
      }};
      const response=await fetch(`${API}/factory/build`,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(body)});
      if(!response.ok)throw new Error((await response.json()).error??'Build failed');
      const built=await response.json();
      setStatus('Confirming in wallet…');
      const wallet=createWalletClient({account:a,chain,transport:custom(window.ethereum!)});
      const publicClient=createPublicClient({chain,transport:http(rpc)});
      const {request}=await publicClient.simulateContract({account:a,address:factory,abi:PillarFactoryAbi as any,
        functionName:'createMandate',args:[built.initCodes,built.salts,built.key,1n<<96n,built.terms,1000]});
      const hash=await wallet.writeContract(request);
      setStatus(`Pending ${hash.slice(0,10)}…`);
      const receipt=await publicClient.waitForTransactionReceipt({hash});
      if(receipt.status!=='success')throw new Error('Transaction failed');
      const created=(receipt.logs.map(log=>{try{return (log as any).args;}catch{return null;}}).find((arg:any)=>arg?.mandateId));
      setStatus(`Mandate created · escrow ${created?short(String(created.escrow)):'-'}`);
      onCreated();
    }catch(e){setStatus(e instanceof Error?e.message:String(e));}
  };

  if(!open)return <button className="ghost" onClick={()=>setOpen(true)}>Create mandate</button>;
  return <section className="panel"><div className="section-head"><div><span className="eyebrow">Factory</span><h2>Create a new mandate</h2></div><button className="ghost" onClick={()=>setOpen(false)}>Close</button></div>
    <p className="muted">One factory transaction deploys a fresh hook, vault, escrow, registry and follower book. The hook address is mined off-chain for the required permissions.</p>
    <div className="control"><label>Budget ({tokens[1]?.symbol??'token'})<input value={budget} onChange={e=>setBudget(e.target.value)} inputMode="decimal"/></label>
      <label>Service duration (seconds)<input value={duration} onChange={e=>setDuration(e.target.value)} inputMode="numeric"/></label>
      <label>Activation window (seconds)<input value={activationWindow} onChange={e=>setActivationWindow(e.target.value)} inputMode="numeric"/></label></div>
    <button onClick={()=>void submit()}>Mine &amp; create</button>
    <p className="tx-status" aria-live="polite">{status||'Connect a wallet, then mine and create.'}</p>
  </section>;
}
