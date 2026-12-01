import assert from 'node:assert/strict';
import {readFile,writeFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {chromium,expect} from '@playwright/test';
import {createPublicClient,createWalletClient,http,erc20Abi,parseUnits,parseEventLogs} from 'viem';
import {mnemonicToAccount} from 'viem/accounts';
import {foundry} from 'viem/chains';

const {RPC_HTTP_URL:rpc,FRONTEND_ORIGIN:web,PILLAR_JUDGE_DIR:dir}=process.env;
for(const endpoint of [rpc,web])assert.equal(new URL(endpoint).hostname,'127.0.0.1');
const client=createPublicClient({chain:foundry,transport:http(rpc),pollingInterval:100});
assert.equal(await client.getChainId(),31337);
assert.match(await client.request({method:'web3_clientVersion'}),/anvil/i);
const m=JSON.parse(await readFile(resolve(dir,'mandate.json'),'utf8'));
const artifact=async n=>JSON.parse(await readFile(new URL('../../contracts/out/'+n+'.sol/'+n+'.json',import.meta.url),'utf8')).abi;
const tokenAbi=await artifact('LocalToken'),factoryAbi=await artifact('PillarFactory'),escrowAbi=await artifact('ServiceEscrow'),bookAbi=await artifact('FollowerBook');
const users=[0,1,2,3].map(addressIndex=>mnemonicToAccount('test test test test test test test test test test test junk',{addressIndex}));
const wallet=i=>createWalletClient({account:users[i],chain:foundry,transport:http(rpc)});
const balance=address=>client.readContract({address:m.paymentToken.address,abi:erc20Abi,functionName:'balanceOf',args:[address]});
for(const i of [1,2,3]){
  const hash=await wallet(0).writeContract({address:m.paymentToken.address,abi:tokenAbi,functionName:'mint',args:[users[i].address,parseUnits('15000',m.paymentToken.decimals)]});
  assert.equal((await client.waitForTransactionReceipt({hash})).status,'success');
}
const browser=await chromium.launch(process.env.CHROME_PATH?{executablePath:process.env.CHROME_PATH}:{});
const records=[],errors=[];
let escrow,book;
async function pageFor(i,route){
  const page=await browser.newPage();page.on('pageerror',e=>errors.push(e.message));
  const allowed=users[i].address;
  await page.exposeFunction('localWalletRequest',async({method,params=[]})=>{
    if(method==='eth_requestAccounts'||method==='eth_accounts')return [allowed];
    if(method==='eth_chainId')return '0x7a69';
    if(method==='wallet_switchEthereumChain'){assert.equal(params[0].chainId,'0x7a69');return null;}
    if(method==='eth_sendTransaction'){
      const tx=params[0];assert.equal(tx.from.toLowerCase(),allowed.toLowerCase());
      const gas=tx.gas===undefined?undefined:BigInt(tx.gas);
      if(tx.to.toLowerCase()===m.factory.toLowerCase())assert.ok(gas&&gas<=16777216n,'Creation must supply the simulated gas limit');
      return wallet(i).sendTransaction({to:tx.to,data:tx.data,gas,value:BigInt(tx.value??0)});
    }
    throw new Error('Unsupported local wallet request '+method);
  });
  await page.addInitScript(()=>{window.ethereum={request:args=>window.localWalletRequest(args)};});
  await page.goto(web+route);
  return page;
}
async function details(hash,label,i){
  const r=await client.waitForTransactionReceipt({hash});assert.equal(r.status,'success');
  assert.equal(r.from.toLowerCase(),users[i].address.toLowerCase());
  const block=await client.getBlock({blockNumber:r.blockNumber});assert.equal(block.hash,r.blockHash);
  records.push({label,hash,blockNumber:r.blockNumber,blockHash:r.blockHash,timestamp:block.timestamp,from:r.from,to:r.to,gasUsed:r.gasUsed,logs:r.logs});
  console.log(label,hash);return r;
}
async function action(page,name,i){
  const status=page.locator('#actions-title').locator('xpath=ancestor::section').locator('.tx-status');
  const previous=await status.textContent();
  await page.getByRole('button',{name,exact:true}).click({timeout:45000});
  await expect.poll(async()=>{
    const value=await status.textContent();
    if(value!==previous&&!/^(Confirmed |Waiting|Pending confirmation|Transaction )/.test(value)&&value)throw new Error(name+': '+value);
    return value!==previous&&/^Confirmed 0x[0-9a-f]{64}$/.test(value);
  },{timeout:45000}).toBe(true);
  return details((await status.textContent()).split(' ')[1],name,i);
}
const advance=async seconds=>{await client.request({method:'evm_increaseTime',params:[seconds]});await client.request({method:'evm_mine',params:[]});};
const read=fn=>client.readContract({address:escrow,abi:escrowAbi,functionName:fn});
try{
  const manager=await pageFor(0,'/');
  for(const asset of [m.token0,m.token1]){
    const prior=await client.readContract({address:asset.address,abi:erc20Abi,functionName:'balanceOf',args:[users[0].address]});
    await manager.getByRole('button',{name:'Mint 20,000 '+asset.symbol,exact:true}).click();
    const status=manager.locator('.wallet-feedback');
    await expect(status).toContainText('Minted 20,000 mock '+asset.symbol,{timeout:30000});
    await details(await status.locator('code').innerText(),'Mint '+asset.symbol,0);
    assert.equal(await client.readContract({address:asset.address,abi:erc20Abi,functionName:'balanceOf',args:[users[0].address]}),prior+parseUnits('20000',asset.decimals));
  }
  await manager.getByRole('button',{name:'Create mandate',exact:true}).click();
  await manager.getByLabel('Service duration (seconds)').fill('3600');
  await manager.getByLabel('Buyer wallet').fill(users[1].address);
  await manager.getByRole('button',{name:'Mine & create'}).click();
  await manager.waitForURL('**/?mandate=0x*',{timeout:65000});
  escrow=new URL(manager.url()).searchParams.get('mandate');
  await expect(manager.getByRole('button',{name:'Connect wallet'})).toBeVisible({timeout:45000});
  const issuance=await client.getContractEvents({address:m.factory,abi:factoryAbi,eventName:'MandateCreated',fromBlock:0n});
  const created=issuance.find(e=>e.args.escrow.toLowerCase()===escrow.toLowerCase());assert.ok(created);
  // Creation is staged: the follower book is attached in a second transaction.
  const support=(await client.getContractEvents({address:m.factory,abi:factoryAbi,eventName:'SupportAttached',fromBlock:0n})).find(e=>e.args.mandateId===created.args.mandateId);assert.ok(support);
  book=support.args.followerBook;await details(created.transactionHash,'Create mandate',0);
  const route='/?mandate='+escrow;
  const buyer=await pageFor(1,route),alice=await pageFor(2,route),bob=await pageFor(3,route);
  for(const p of [manager,buyer,alice,bob])await p.getByRole('button',{name:'Connect wallet'}).click();
  for(const [p,i,amount] of [[alice,2,'100'],[bob,3,'300']]){
    await p.getByLabel('Follower amount').fill(amount);await action(p,'Approve follower deposit',i);await action(p,'Deposit follower principal',i);
  }
  await action(buyer,'1. Approve budget',1);await action(buyer,'2. Fund mandate',1);
  for(const asset of [m.token0,m.token1]){
    await manager.getByLabel(asset.symbol+' amount',{exact:true}).fill('1000');await action(manager,'Approve '+asset.symbol,0);
  }
  await action(manager,'Deposit',0);await action(manager,'Place initial range with half of idle inventory',0);
  await action(manager,'Activate',0);await advance(120);
  await action(manager,'Approve mock swap',0);await action(manager,'Swap to one spacing below the range',0);
  await advance(120);await action(manager,'Repair liquidity',0);
  await expect(manager.getByText('Meeting commitment',{exact:true})).toBeVisible({timeout:30000});
  await advance(3601);await action(manager,'Finalize',0);
  const [settled,provisional]=await read('previewSettlement');assert.equal(provisional,false);assert.ok(settled.buyerRefund>0n);
  const lost=records.find(x=>x.label==='Repair liquidity').timestamp-records.find(x=>x.label==='Swap to one spacing below the range').timestamp;
  assert.equal(settled.qualifiedSeconds,3600n-lost);assert.equal(settled.grossEarned,12000_000000n*settled.qualifiedSeconds/3600n);
  assert.equal(settled.buyerRefund+settled.grossEarned,12000_000000n);
  const before=await balance(users[1].address);const refund=await action(buyer,'Claim buyer refund',1);
  const claims=parseEventLogs({abi:escrowAbi,eventName:'Claimed',logs:refund.logs});
  assert.equal(claims[0].address.toLowerCase(),escrow.toLowerCase());assert.equal(claims[0].args.amount,settled.buyerRefund);
  assert.equal(await balance(users[1].address)-before,settled.buyerRefund);
  const pool=await read('finalFollowerPayment');
  const managerBefore=await balance(users[0].address),platformBefore=await balance(m.platform);
  await action(manager,'Claim manager recipient',0);await action(manager,'Claim platform recipient',0);
  const managerPaid=await balance(users[0].address)-managerBefore,platformPaid=await balance(m.platform)-platformBefore;
  assert.equal(managerPaid,settled.managerPayment-pool);assert.equal(platformPaid,settled.platformFee);
  const followerPayments=[];
  for(const [p,i,n] of [[alice,2,100n],[bob,3,300n]]){
    const prior=await balance(users[i].address);await action(p,'Redeem follower principal',i);await action(p,'Claim follower yield',i);
    const received=await balance(users[i].address)-prior;
    assert.equal(received,n*1000000n+pool*n/400n);
    followerPayments.push({holder:users[i].address,principal:n*1000000n,totalReceived:received});

  }
  assert.equal(await read('totalClaimed'),12000_000000n);
  assert.equal(await client.readContract({address:book,abi:bookAbi,functionName:'totalShares'}),0n);
  assert.deepEqual(errors,[]);
  await writeFile(resolve(dir,'receipts.json'),JSON.stringify({chainId:31337,factory:m.factory,escrow,followerBook:book,paymentToken:m.paymentToken,buyer:users[1].address,manager:users[0].address,platform:m.platform,managerPaid,platformPaid,followerPool:pool,followerPayments,settlement:settled,shortfallSeconds:lost,transactions:records},(_,v)=>typeof v==='bigint'?v.toString():v,2));
}finally{await browser.close();}
