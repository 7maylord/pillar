'use client';

import {useEffect,useState} from 'react';
import type {Address} from 'viem';import {toast} from 'sonner';
import type {Asset} from '../../shared/types';
import {short} from '../lib/format';
import {CreateMandate} from './create-mandate';
import {TestWallet} from './test-wallet';

type Factory = {
  chainId:number; network:string; address:Address|null;
  setup:{token0:Asset;token1:Asset;paymentToken:Asset;platform:Address;referenceEscrow:Address;mock:boolean};
  mandates:{id:number;escrow:Address;manager:Address}[];
};
const api='/api';

export function Landing(){
  const [factory,setFactory]=useState<Factory>();
  const [error,setError]=useState('');
  useEffect(()=>{
    const controller=new AbortController();
    let timer:ReturnType<typeof setTimeout>;
    async function load(){
      try{
        const response=await fetch(api+'/factory',{cache:'no-store',signal:controller.signal});
        if(!response.ok)throw Error('Factory unavailable');
        const data:Factory=await response.json();
        if(!data.setup)throw Error('Missing setup');
        setFactory(data);setError('');
      }catch{
        if(!controller.signal.aborted){setFactory(undefined);setError('The setup API is unavailable. Reconnecting…');toast.error('The setup API is unavailable. Reconnecting…',{id:'setup-api'});}
      }finally{
        if(!controller.signal.aborted)timer=setTimeout(load,10000);
      }
    }
    void load();
    return ()=>{controller.abort();clearTimeout(timer);};
  },[]);
  const setup=factory?.setup;
  return <main className="shell onboarding">
    <nav className="site-nav" aria-label="Main navigation">
      <a className="wordmark" href="/">Pillar</a>
      <div><a href="#mandates">Browse mandates</a><span className="network-label">{factory?.network??'Test network'}</span></div>
    </nav>
    <header className="intro">
      <div><p className="kicker">Uniswap v4 liquidity service</p><h1>Pay for depth<br/>by the second.</h1>
        <p>A buyer hires a manager to keep a pool liquid. Pillar measures how long the pool meets the agreed depth and refunds the buyer for time below target.</p>
        <a className="primary-link" href="#prepare">Set up your wallet</a>
      </div>
      <figure className="example-slip">
        <figcaption>Example settlement</figcaption><strong>3 minutes of service</strong>
        <div className="time-strip" role="img" aria-label="Two minutes meeting the target and one minute below it"><i/><i/><i/></div>
        <dl><dt><i className="key earned"/>2 min on target</dt><dd>8,000 earned</dd>
          <dt><i className="key refunded"/>1 min below</dt><dd>4,000 refunded</dd></dl>
        <small>From a 12,000 mock USDC budget</small>
      </figure>
    </header>
    <section className="journey" aria-label="Start a mandate">
      <article className="journey-step" id="prepare">
        <div className="step-number" aria-hidden="true">01</div><div className="step-body">
          <h2>Mint test tokens</h2>
          <p>Connect the wallet you’ll use for the demo. Mock USDC funds the budget. The manager needs both pool tokens to provide liquidity. Keep testnet ETH in each signing wallet for gas.</p>
          {factory&&setup?<TestWallet chainId={factory.chainId} mock={setup.mock} token0={setup.token0} token1={setup.token1}/>:<p role="status">{error||'Loading the test network…'}</p>}
        </div>
      </article>
      <article className="journey-step" id="create">
        <div className="step-number" aria-hidden="true">02</div><div className="step-body"><h2>Create a mandate</h2>
          <p>Use the manager wallet to set the budget, depth targets and duration. You can play the buyer too, or enter a separate buyer address. Your new mandate opens once the transaction confirms.</p>
          {factory&&setup&&<CreateMandate chainId={factory.chainId} factory={factory.address} tokens={[setup.token0,setup.token1]} payment={setup.paymentToken} platform={setup.platform} onCreated={escrow=>window.location.assign('?mandate='+escrow)}/>}
          {factory&&!factory.address&&<p className="error">This network has no configured issuance factory.</p>}
        </div>
      </article>
      <article className="journey-step"><div className="step-number" aria-hidden="true">03</div><div className="step-body">
        <h2>Run the service</h2><p>The mandate page guides you through funding the budget, placing liquidity and activating the clock. Followers can deposit before activation. During service, a mock swap can take depth below target so the manager can repair it.</p>
      </div></article>
      <article className="journey-step"><div className="step-number" aria-hidden="true">04</div><div className="step-body">
        <h2>Settle and claim</h2><p>After the service window closes, finalize the mandate and claim the buyer’s refund. The manager, platform and eligible followers can collect their share of the earned fees.</p>
      </div></article>
    </section>
    <section className="browse" id="mandates"><h2>Browse mandates</h2>
      {factory?.mandates.length ? <ul>{factory.mandates.slice().reverse().map(m=><li key={m.escrow}><a href={'?mandate='+m.escrow}>Open mandate #{m.id}</a><span>Manager {short(m.manager)}</span></li>)}</ul>
        :<p>{factory?'This factory has no indexed mandates yet.':error||'Loading mandates…'}</p>}
      {setup&&<a href={'?mandate='+setup.referenceEscrow}>View the reference mandate</a>}
    </section>
    <details className="backend-info"><summary>What does the backend do?</summary><p>It checks the factory’s code, finds a hook address with the right Uniswap permissions and prepares the creation transaction. It also indexes on-chain events for the timeline and calculates repair plans. Your wallet signs each action in this walkthrough. The contracts hold funds, measure depth and settle payments.</p></details>
    <footer>Pillar · Liquidity service on Uniswap v4</footer>
  </main>;
}
