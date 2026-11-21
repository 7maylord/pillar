export const Q96=1n<<96n;
export function sqrt(value:bigint):bigint {
  if(value<0n)throw new Error('Negative square root'); if(value<2n)return value;
  let x=1n<<BigInt(Math.ceil(value.toString(2).length/2));
  for(;;){const y=(x+value/x)/2n;if(y>=x)return x;x=y;}
}
export function floorTick(tick:number,spacing=60){return Math.floor(tick/spacing)*spacing;}
export function amounts(liquidity:bigint,price:bigint,lower:bigint,upper:bigint):[bigint,bigint]{
  const p=price<lower?lower:price>upper?upper:price;
  return [liquidity*Q96*(upper-p)/upper/p,liquidity*(p-lower)/Q96];
}
export function liquidityFor(amount0:bigint,amount1:bigint,price:bigint,lower:bigint,upper:bigint):bigint {
  if(price<=lower)return amount0*lower*upper/Q96/(upper-lower);
  if(price>=upper)return amount1*Q96/(upper-lower);
  const a=amount0*price*upper/Q96/(upper-price),b=amount1*Q96/(price-lower);
  return a<b?a:b;
}
export function ratio(numerator:bigint,denominator:bigint,digits=6):string {
  if(denominator===0n)return '—';
  const scaled=numerator*10n**BigInt(digits)/denominator;
  const s=scaled.toString().padStart(digits+1,'0');
  return digits?s.slice(0,-digits)+'.'+s.slice(-digits):s;
}
export function priceDisplay(sqrtPrice:bigint,decimals0:number,decimals1:number,inverse=false,digits=6):string {
  const n=sqrtPrice*sqrtPrice*10n**BigInt(decimals0),d=(1n<<192n)*10n**BigInt(decimals1);
  return inverse?ratio(d,n,digits):ratio(n,d,digits);
}
export function priceBounds(sqrtPrice:bigint,d0:number,d1:number,bps:number,inverse=false,digits=6):[string,string]{
  const n=sqrtPrice*sqrtPrice*10n**BigInt(d0),d=(1n<<192n)*10n**BigInt(d1);
  return inverse?[ratio(d*10000n,n*BigInt(10000+bps),digits),ratio(d*10000n,n*BigInt(10000-bps),digits)]
    :[ratio(n*BigInt(10000-bps),d*10000n,digits),ratio(n*BigInt(10000+bps),d*10000n,digits)];
}
