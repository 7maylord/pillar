import test from 'node:test';import assert from 'node:assert/strict';
import {floorTick,priceBounds,priceDisplay,sqrt,Q96} from './math.ts';
test('integer math never uses floating point token amounts',()=>{assert.equal(sqrt(2n),1n);assert.equal(sqrt(10n**36n),10n**18n);assert.equal(priceDisplay(Q96,18,6),'1000000000000.000000');assert.equal(priceDisplay(Q96,18,6,true),'0.000000');});
test('small decimal-adjusted prices retain useful precision',()=>{assert.equal(priceDisplay(Q96,6,18,false,15),'0.000000000001000');assert.deepEqual(priceBounds(Q96,6,18,100,false,15),['0.000000000000990','0.000000000001010']);});
test('signed ticks align toward negative infinity',()=>{assert.equal(floorTick(-1),-60);assert.equal(floorTick(-60),-60);assert.equal(floorTick(-61),-120);assert.equal(floorTick(59),0);});
test('orientation reverses and orders bounded prices',()=>{const normal=priceBounds(Q96,18,18,100),inverse=priceBounds(Q96,18,18,100,true);assert.deepEqual(normal,['0.990000','1.010000']);assert.equal(inverse[0],'0.990099');assert.equal(inverse[1],'1.010101');});
