import {getApi} from '../../../../server/context.ts';
import {handle} from '../../../../server/api.ts';

export const GET=(_request:Request,{params}:{params:Promise<{escrow:string}>})=>
  handle(async()=>(await getApi()).mandate((await params).escrow,'snapshot'));
