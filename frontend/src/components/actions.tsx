'use client';
import {useEffect,useState} from 'react';import {createPublicClient,createWalletClient,custom,erc20Abi,http,parseUnits,type Address} from 'viem';
import {PillarVaultAbi,ServiceEscrowAbi,FollowerBookAbi,PillarLensAbi,PoolSwapTestAbi} from '../../abi/index';
import {appChain,ensureChain} from '../lib/chain';
import {floorTick,liquidityFor} from '../../shared/math';
import {actionError} from '../../shared/errors';import {toast} from 'sonner';
import {lifecycleTiming} from '../../shared/lifecycle';
declare global{interface Window{ethereum?:{request(args:{method:string;params?:unknown[]}):Promise<unknown>}}}
type Props={snapshot:any;refresh:()=>void};
export function Actions({snapshot:s,refresh}:Props){const [account,setAccount]=useState<Address>();const [status,setStatus]=useState('');
  const [stake,setStake]=useState('100'),[swapAmount,setSwapAmount]=useState('2000');
  const [busy,setBusy]=useState(false);
  useEffect(()=>{
    const provider=window.ethereum as any;
    const changed=(accounts:Address[])=>setAccount(accounts[0]);
    provider?.on?.('accountsChanged',changed);
    return ()=>{provider?.removeListener?.('accountsChanged',changed);};
  },[]);
  const [amount0,setAmount0]=useState('1000'),[amount1,setAmount1]=useState('1000'),[nextOperator,setNextOperator]=useState('');
  const rpc=process.env.NEXT_PUBLIC_RPC_HTTP_URL??'http://127.0.0.1:8545',chain=appChain(Number(s.chainId),rpc);
  const connect=async()=>{if(!window.ethereum)throw new Error('Install an injected wallet');const [a]=await window.ethereum.request({method:'eth_requestAccounts'}) as Address[];await ensureChain(window.ethereum,chain);setAccount(a);return a;};
  const send=async(address:Address,abi:any,functionName:string,args:any[]=[])=>{setBusy(true);try{setStatus('Waiting for wallet…');const a=await connect();const wallet=createWalletClient({account:a,chain,transport:custom(window.ethereum!)});const client=createPublicClient({chain,transport:http(rpc)});const {request}=await client.simulateContract({account:a,address,abi,functionName,args});const hash=await wallet.writeContract(request);let confirmed=hash;setStatus('Pending confirmation…');const receipt=await client.waitForTransactionReceipt({hash,onReplaced:r=>{confirmed=r.transaction.hash;setStatus(`Transaction ${r.reason}: ${confirmed.slice(0,10)}…`);}});if(receipt.status!=='success'||receipt.to?.toLowerCase()!==address.toLowerCase())throw new Error('Transaction failed');setStatus(`Confirmed ${confirmed}`);refresh();}catch(e){const m=actionError(e);setStatus(m);toast.error(m);}finally{setBusy(false);}};
  const same=(a:string|undefined)=>Boolean(a&&account&&a.toLowerCase()===account.toLowerCase());
  const isManager=same(s.terms.manager),isBuyer=same(s.terms.buyer),canRepair=isManager||same(s.operator);
  const role=[isManager&&'manager',isBuyer&&'buyer'].filter(Boolean).join(' and ')||'viewer';
  const client=createPublicClient({chain,transport:http(rpc)});
  const tickPrice=(tick:number)=>client.readContract({address:s.addresses.lens,abi:PillarLensAbi,functionName:'sqrtPriceAtTick',args:[tick]});
  const run=async(action:()=>Promise<void>)=>{setBusy(true);try{await action();}catch(e){const m=actionError(e);setStatus(m);toast.error(m);}finally{setBusy(false);}};
  const seed=async()=>{
    const center=floorTick(Number(s.slot0[1]),s.poolKey.tickSpacing),low=center-120,high=center+120;
    const [lower,upper]=await Promise.all([tickPrice(low),tickPrice(high)]);
    const liquidity=liquidityFor(BigInt(s.balances.idle0)/2n,BigInt(s.balances.idle1)/2n,BigInt(s.slot0[0]),lower,upper);
    if(liquidity<=0n)throw new Error('Deposit both assets before placing liquidity.');
    await send(s.addresses.vault,PillarVaultAbi,'addLiquidity',[low,high,liquidity]);
  };
  const repair=async()=>{
    const api='/api';
    const res=await fetch(api+'/mandates/'+s.addresses.escrow+'/management',{cache:'no-store'});
    if(!res.ok)throw new Error('Repair plan unavailable');
    const decision=await res.json();
    if(!decision.plan)throw new Error('Repair unavailable: '+decision.status);
    await send(s.addresses.vault,PillarVaultAbi,'rebalance',[decision.plan]);
  };
  const mockSwap=async()=>{
    const position=s.positions.find((p:any)=>BigInt(p.range.liquidity)>0n);
    const limit=await tickPrice(position.tickLower-s.poolKey.tickSpacing);
    await send(s.addresses.swapRouter,PoolSwapTestAbi,'swap',[s.poolKey,{zeroForOne:true,amountSpecified:-parseUnits(swapAmount,s.assets.token0.decimals),sqrtPriceLimitX96:limit},{takeClaims:false,settleUsingBurn:false},'0x']);
  };
  const timing=lifecycleTiming(s.state,s.terms.activationDeadline,s.clock[0].endTime,s.sourceTimestamp);
  const amounts=()=>[parseUnits(amount0||'0',s.assets.token0.decimals),parseUnits(amount1||'0',s.assets.token1.decimals)];
  const withAmounts=(action:(values:bigint[])=>void)=>{try{action(amounts());}catch{setStatus('Enter valid non-negative token amounts');toast.error('Enter valid non-negative token amounts');}};
  const setup=s.state<2,active=s.state===2,ended=s.state>=3;
  // A factory mandate is created in two transactions; funding before the second would strand its follower book.
  const incomplete=Boolean(s.followerActions&&!s.addresses.followerBook);
  const hasPosition=s.positions.some((p:any)=>BigInt(p.range.liquidity)>0n);
  const book=s.addresses.followerBook&&s.followerActions;
  const managerAmounts=<div className="amount-pair">{[s.assets.token0,s.assets.token1].map((asset,i)=>
    <label key={asset.address}>{asset.symbol} amount<input inputMode="decimal" value={i===0?amount0:amount1} onChange={e=>(i===0?setAmount0:setAmount1)(e.target.value)}/></label>)}</div>;
  const approveAndDeposit=<div className="action-grid">
    {[s.assets.token0,s.assets.token1].map((asset,i)=><button key={asset.address} onClick={()=>withAmounts(a=>void send(asset.address,erc20Abi,'approve',[s.addresses.vault,a[i]]))}>Approve {asset.symbol}</button>)}
    <button onClick={()=>withAmounts(a=>void send(s.addresses.vault,PillarVaultAbi,'deposit',a))}>Deposit</button>
  </div>;
  return <section className="panel actions" aria-labelledby="actions-title">
    <div className="section-head"><div><span className="eyebrow">Wallet actions</span><h2 id="actions-title">{setup?'Prepare the mandate':ended?'Collect payouts':timing.canFinalize?'Settle the mandate':'Manage active service'}</h2></div>
      <button className="ghost" disabled={busy} onClick={()=>connect().catch(e=>{setStatus(e.message);toast.error(e.message);})}>{account?`${account.slice(0,6)}…${account.slice(-4)}`:'Connect wallet'}</button></div>
    <p className="muted">{account?'Connected as '+role+'.':'Connect a wallet to see the actions available to its role.'}</p>
    <div className="tx-status" role="status">{status}</div>
    <fieldset className="flow-controls" disabled={busy}>
    {setup&&<>
      <div className="flow-stage"><h3>Fund the budget</h3><p>{s.funded?'The buyer has funded the escrow.':incomplete?'Setup is incomplete: the manager must finish attaching the curator registry and follower book before the buyer funds.':'The buyer approves the payment token, then funds the service budget.'}</p>
        {!s.funded&&<div className="action-grid"><button disabled={!isBuyer||!timing.fundingOpen||incomplete} onClick={()=>send(s.assets.payment.address,erc20Abi,'approve',[s.addresses.escrow,BigInt(s.terms.budget)])}>1. Approve budget</button>
        <button disabled={!isBuyer||!timing.fundingOpen||incomplete} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'fund')}>2. Fund mandate</button></div>}
      </div>
      {book&&<div className="flow-stage"><h3>Enroll followers <small>Optional</small></h3><p>Each follower connects their own wallet, approves a deposit and joins before activation.</p>
        <label>Follower amount ({s.assets.payment.symbol})<input value={stake} onChange={e=>setStake(e.target.value)}/></label>
        <div className="action-grid"><button disabled={!account} onClick={()=>void run(()=>send(s.assets.payment.address,erc20Abi,'approve',[s.addresses.followerBook,parseUnits(stake,s.assets.payment.decimals)]))}>Approve follower deposit</button>
        <button disabled={!account} onClick={()=>void run(()=>{const n=parseUnits(stake,s.assets.payment.decimals);return send(s.addresses.followerBook,FollowerBookAbi,'deposit',s.assets.payment.address.toLowerCase()===s.assets.token0.address.toLowerCase()?[n,0n]:[0n,n]);})}>Deposit follower principal</button></div></div>}
      <div className="flow-stage"><h3>Place the manager’s liquidity</h3><p>For the default demo, deposit 1,000 of each token. Place half in the initial range and keep half available for a repair.</p>
        {isManager&&<>{managerAmounts}{approveAndDeposit}<button disabled={!s.poolKey||hasPosition} onClick={()=>void run(seed)}>Place initial range with half of idle inventory</button></>}
      </div>
      <div className="flow-stage"><h3>Start the clock</h3><p>Activate once the escrow is funded, followers have joined and the pool meets its depth targets.</p>
        <button disabled={!isManager||!timing.activationOpen||!s.depth[2]} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'activate')}>Activate</button></div>
    </>}
    {active&&<div className="flow-stage"><h3>Test a shortfall and repair it</h3>
      {s.mock&&s.poolKey&&<><p>Approve a capped swap to move the price beyond the active range. Time spent below target contributes to the buyer’s refund.</p>
        <label>Maximum {s.assets.token0.symbol} input<input value={swapAmount} onChange={e=>setSwapAmount(e.target.value)}/></label>
        <div className="action-grid"><button disabled={!account||timing.canFinalize} onClick={()=>void run(()=>send(s.assets.token0.address,erc20Abi,'approve',[s.addresses.swapRouter,parseUnits(swapAmount,s.assets.token0.decimals)]))}>Approve mock swap</button>
        <button disabled={!account||timing.canFinalize||!s.depth[2]||!hasPosition} onClick={()=>void run(mockSwap)}>Swap to one spacing below the range</button>
        {timing.canFinalize&&<p className="muted">The service window has ended; a swap now cannot create qualifying shortfall time. Create a new mandate to repeat this step.</p>}</div></>}
      <p>When depth falls below target, the manager or operator can sign a fresh repair plan. The service clock resumes earning when both targets are met.</p>
      <button disabled={!canRepair||timing.canFinalize||!s.repairDecision?.plan} onClick={()=>void run(repair)}>Repair liquidity</button>
    </div>}
    {active&&<div className="flow-stage"><h3>Finalize service</h3><p>The service window ends at {new Date(Number(s.clock[0].endTime)*1000).toLocaleTimeString()}. Anyone can finalize after that block time.</p>
      <button disabled={!timing.canFinalize} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'finalize')}>Finalize</button></div>}
    {ended&&<div className="flow-stage"><h3>Claim settlement</h3><p>Each claim pays the recipient recorded in the mandate.</p><div className="action-grid">
      <button disabled={BigInt(s.claims.buyer)===0n} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'claimFor',[s.terms.buyer])}>Claim buyer refund</button>
      <button disabled={BigInt(s.claims.manager)===0n} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'claimFor',[s.terms.managerRecipient])}>Claim manager recipient</button>
      <button disabled={BigInt(s.claims.platform)===0n} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'claimFor',[s.terms.platformRecipient])}>Claim platform recipient</button></div></div>}
    {book&&(ended||setup)&&<div className="flow-stage"><h3>{ended?'Redeem follower principal and yield':'Withdraw a follower deposit'}</h3>
      {ended&&<label>Follower amount ({s.assets.payment.symbol})<input value={stake} onChange={e=>setStake(e.target.value)}/></label>}
      {setup&&<p>Before activation, a follower can withdraw the amount entered above.</p>}
      <div className="action-grid"><button disabled={!account} onClick={()=>void run(()=>send(s.addresses.followerBook,FollowerBookAbi,'redeem',[parseUnits(stake,s.assets.payment.decimals)]))}>Redeem follower principal</button>
      {ended&&<button disabled={!account} onClick={()=>send(s.addresses.followerBook,FollowerBookAbi,'claimYield')}>Claim follower yield</button>}</div></div>}
    {(setup||active||isManager)&&<details className="advanced"><summary>Other mandate controls</summary>
      <div className="action-grid">
        {setup&&<><button disabled={!isBuyer} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'cancelBeforeActivation')}>Cancel before activation</button>
        <button disabled={!timing.canExpire} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'expireUnactivated')}>Expire unactivated</button></>}
        {active&&<button disabled={!isManager||!timing.canTerminate} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'terminateEarly')}>Terminate early</button>}
      </div>
      {isManager&&<><h3>Vault management</h3>{!setup&&<>{managerAmounts}{approveAndDeposit}</>}
        <div className="action-grid"><button onClick={()=>withAmounts(a=>void send(s.addresses.vault,PillarVaultAbi,'withdraw',a))}>Withdraw</button>
        <button onClick={()=>send(s.addresses.vault,PillarVaultAbi,'unwind')}>Unwind positions</button>
        <button onClick={()=>send(s.addresses.vault,PillarVaultAbi,'collectFees')}>Collect fees to vault</button></div>
        <label>Replacement operator<input placeholder="0x…; zero address disables" value={nextOperator} onChange={e=>setNextOperator(e.target.value)}/></label>
        <button disabled={!/^0x[0-9a-fA-F]{40}$/.test(nextOperator)} onClick={()=>send(s.addresses.vault,PillarVaultAbi,'setOperator',[nextOperator])}>Set operator</button></>}
    </details>}
    </fieldset></section>;
}
