import {getApi} from '../../../../server/context.ts';
import {handle,HttpError} from '../../../../server/api.ts';

// Mining a hook address with the required permission bits takes a few seconds of CPU.
export const maxDuration=60;

export const POST=(request:Request)=>handle(async()=>{
  const body=await request.json().catch(()=>{throw new HttpError(400,'Body must be JSON');});
  return (await getApi()).build(body);
},'no-store');
