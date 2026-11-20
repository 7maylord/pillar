export function lifecycleTiming(state:number,activationDeadline:string|number|bigint,endTime:string|number|bigint,now:string|number|bigint){
  const current=BigInt(now),deadline=BigInt(activationDeadline),end=BigInt(endTime);
  return {
    fundingOpen:state===0&&current<deadline,
    activationOpen:state===1&&current<=deadline,
    canExpire:(state===0||state===1)&&current>deadline,
    canTerminate:state===2&&current<end,
    canFinalize:state===2&&end>0n&&current>=end
  };
}
