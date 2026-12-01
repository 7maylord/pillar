import {timingSafeEqual} from 'node:crypto';
import {getApi} from '../../../../server/context.ts';
import {handle,HttpError} from '../../../../server/api.ts';

export const maxDuration=60;

// An external scheduler (cron-job.org) calls this with `Authorization: Bearer $CRON_SECRET`. The keeper spends gas, so an
// enabled keeper refuses every caller that cannot present the secret.
function authorized(request:Request){
  if(process.env.KEEPER_ENABLED!=='true')return true;
  const secret=process.env.CRON_SECRET;
  if(!secret)return false;
  const given=Buffer.from(request.headers.get('authorization')??''),expected=Buffer.from(`Bearer ${secret}`);
  return given.length===expected.length&&timingSafeEqual(given,expected);
}

export const GET=(request:Request)=>handle(async()=>{
  if(!authorized(request))throw new HttpError(401,'Unauthorized');
  return {status:await (await getApi()).keeperCycle()};
},'no-store');
