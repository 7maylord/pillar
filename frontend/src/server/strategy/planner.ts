import type {ChainReader} from '../chain/reader.ts';
import {PillarLensAbi} from '../../../abi/index.ts';
import {amounts,floorTick} from '../../../shared/math.ts';
const readiness=['repair','unbound','busy','core-unlocked','not-active','expired','cooldown'];
export async function evaluateRepair(reader:ChainReader,managerMayRepair=false){
  const s=await reader.snapshot();const [status,nonce]=s.readiness as readonly [number,bigint,bigint];
  if(!managerMayRepair&&typeof s.operator==='string'&&/^0x0{40}$/i.test(s.operator))return {status:'operator-disabled'};
  if(status!==0)return {status:readiness[status]??'unavailable'};
  const [qualified]=[Boolean((s.depth as readonly unknown[])[2])];if(qualified)return {status:'healthy'};
  const [,tick]=s.slot0 as readonly [bigint,number,number,number];const center=floorTick(tick);
  const positions=s.positions as readonly {tickLower:number;tickUpper:number;range:{liquidity:bigint}}[];
  const main=positions.find(p=>p.range.liquidity>0n);if(!main)return {status:'no-position'};
  const target={lower:center-120,upper:center+120,liquidity:main.range.liquidity},ticks=[target.lower,target.upper,...positions.filter(p=>p.range.liquidity>0n).flatMap(p=>[p.tickLower,p.tickUpper])];
  const prices=new Map(await Promise.all([...new Set(ticks)].map(async tick=>[tick,await reader.client.readContract({address:reader.manifest.lens,abi:PillarLensAbi,functionName:'sqrtPriceAtTick',args:[tick],blockNumber:s.sourceBlock}) as bigint] as const)));
  const price=(s.slot0 as readonly [bigint,number,number,number])[0];let available0=s.balances.idle0 as bigint,available1=s.balances.idle1 as bigint;
  for(const position of positions){if(position.range.liquidity===0n)continue;const [a0,a1]=amounts(position.range.liquidity,price,prices.get(position.tickLower)!,prices.get(position.tickUpper)!);available0+=a0;available1+=a1;}
  let [required0,required1]=amounts(target.liquidity,price,prices.get(target.lower)!,prices.get(target.upper)!);if(required0>0n)required0+=4n;if(required1>0n)required1+=4n;
  const inventory={available0,available1,required0,required1,deficit0:required0>available0?required0-available0:0n,deficit1:required1>available1?required1-available1:0n,roundingHeadroom:'4 raw units per required token'};
  if(inventory.deficit0>0n||inventory.deficit1>0n)return {status:'insufficient-inventory',inventory};
  const deadline=s.sourceTimestamp+60n;
  return {status:'repair',inventory,plan:{nonce,deadline,expectedTick:tick,maxTickDrift:60,targets:[target],maxAmount0:s.balances.idle0 as bigint,maxAmount1:s.balances.idle1 as bigint,minIdle0:0n,minIdle1:0n}};
}
export async function planRepair(reader:ChainReader){return (await evaluateRepair(reader)).plan;}
