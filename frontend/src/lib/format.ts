export const short=(v:string)=>`${v.slice(0,6)}…${v.slice(-4)}`;
export function units(value:string|bigint,decimals:number,digits=4){const n=BigInt(value),base=10n**BigInt(decimals),whole=n/base,fraction=(n%base).toString().padStart(decimals,'0').slice(0,digits).replace(/0+$/,'');return `${whole.toLocaleString()}${fraction?'.'+fraction:''}`;}
export const duration=(seconds:string|bigint)=>{const n=Number(seconds);return `${Math.floor(n/3600)}h ${Math.floor(n%3600/60)}m ${n%60}s`;};
export const stateName=['Unfunded','Funded','Active','Cancelled','Settled','Terminated'];
