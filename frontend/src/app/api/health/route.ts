import {getApi} from '../../../server/context.ts';
import {handle} from '../../../server/api.ts';

export const GET=()=>handle(async()=>(await getApi()).health(),'no-store');
