import { randomUUID } from 'node:crypto';
import { initializeApp } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';
import { expect, it, vi } from 'vitest';
import { estimateA0 } from '../src/tier1-analysis';
import { createRecoveryHandler, purgeExpired } from '../src/tier1-recovery';

const host = process.env.FIRESTORE_EMULATOR_HOST;
if (!host) throw new Error('Firestore emulator required');
const db = getFirestore(initializeApp({projectId: process.env.GCLOUD_PROJECT || 'demo-ravlo'}, 'recovery'));
db.settings({host, ssl:false});
const auth = {uid:randomUUID()};
const imageBase64 = Buffer.from([255,216,255,224,0,2,255,217]).toString('base64');
const request = () => {
  const attemptId = randomUUID();
  return {
    submit:{auth,data:{attemptId,action:'submit',cloudConsent:'tier1-v1',imageBase64}},
    status:{auth,data:{attemptId,action:'status'}},
  };
};
const estimateWith = (mealName: unknown, kcal: unknown) => {
  const estimate = estimateA0(['usda:171413']);
  return {
    ...estimate,
    mealName,
    totals: {...estimate.totals, kcal},
  } as unknown as ReturnType<typeof estimateA0>;
};

it('requires sign-in, a random attempt ID, consent and a JPEG before claiming work', async () => {
  const infer = vi.fn();
  const handle = createRecoveryHandler(db, infer);
  const {submit,status} = request();
  await expect(handle({...status,auth:null})).rejects.toMatchObject({code:'unauthenticated'});
  await expect(handle({auth,data:{...submit.data,attemptId:'../bad'}})).rejects.toMatchObject({code:'invalid-argument'});
  await expect(handle({auth,data:{...submit.data,cloudConsent:null}})).rejects.toMatchObject({code:'permission-denied'});
  await expect(handle({auth,data:{...submit.data,imageBase64:'bad'}})).rejects.toMatchObject({code:'invalid-argument'});
  expect(await handle(status)).toEqual({state:'missing'});
  expect(infer).not.toHaveBeenCalled();
});

it('recovers a lost response for its owner only and never runs duplicate inference', async () => {
  const estimate = estimateA0(['usda:171413']);
  let release!: () => void;
  const wait = new Promise<void>(resolve => {release = resolve;});
  const infer = vi.fn(async () => {await wait; return estimate;});
  let now = Date.now();
  const handle = createRecoveryHandler(db, infer, () => now);
  const {submit,status} = request();
  const calls = [handle(submit),handle(submit)];
  expect(await Promise.race(calls)).toEqual({state:'processing'});
  expect(await handle(status)).toEqual({state:'processing'});
  release();
  await Promise.all(calls);
  expect(await handle({...status,auth:{uid:randomUUID()}})).toEqual({state:'missing'});
  expect(await handle(status)).toEqual({state:'ready',estimate});
  expect(await handle(submit)).toEqual({state:'ready',estimate});
  expect(infer).toHaveBeenCalledTimes(1);
  const docs = await db.collection('tier1Recovery').get();
  expect(docs.empty).toBe(false);
  expect(JSON.stringify(docs.docs.map(d=>d.data()))).not.toContain(imageBase64);
  now += 86400000;
  expect(await handle(status)).toEqual({state:'expired'});
  await purgeExpired(db,now);
  expect(await handle(status)).toEqual({state:'missing'});
});

it('redacts provider failures and never retries an accepted attempt', async () => {
  const infer = vi.fn(async () => {throw new Error('sensitive');});
  const handle = createRecoveryHandler(db,infer);
  const {submit,status} = request();
  expect(await handle(submit)).toMatchObject({state:'failed'});
  expect(JSON.stringify(await handle(status))).not.toContain('sensitive');
  expect(await handle(submit)).toMatchObject({state:'failed'});
  expect(infer).toHaveBeenCalledTimes(1);
});

it('expires an abandoned claim without a second inference', async () => {
  let now = Date.now();
  const {submit,status} = request();
  let release!: () => void;
  const wait = new Promise<void>(resolve => {release = resolve;});
  const infer = vi.fn(async () => {await wait; return estimateA0(['usda:171413']);});
  const handle = createRecoveryHandler(db,infer,()=>now);
  const running = handle(submit);
  try {
    await vi.waitFor(() => expect(infer).toHaveBeenCalledTimes(1), {timeout: 10000});
    now += 120000;
    expect(await handle(status)).toEqual({state:'failed'});
    expect(await handle(submit)).toEqual({state:'failed'});
    expect(infer).toHaveBeenCalledTimes(1);
  } finally {
    release();
    await running;
  }
});

it('alerts only once after commit and never stores the device token', async () => {
  const {submit,status} = request();
  const alertToken = 'device:' + randomUUID();
  const sent = vi.fn(async () => {
    const result = await handle(status);
    observed = result.state;
  });
  let observed;
  const handle = createRecoveryHandler(db, async () => estimateA0(['usda:171413']), Date.now, sent);
  const message = {...submit,data:{...submit.data,alertToken}};
  await expect(handle({...message,auth:null})).rejects.toMatchObject({code:'unauthenticated'});
  await Promise.all([handle(message),handle(message)]);
  await handle(message);
  await handle({...status,data:{...status.data,alertToken}});
  expect(observed).toBe('ready');
  expect(sent).toHaveBeenCalledTimes(1);
  expect(sent).toHaveBeenCalledWith({
    token:alertToken, android:{priority:'high',ttl:300000},
    data:{
      kind:'tier1_ready',attemptId:submit.data.attemptId,
      name:'Serving-prior baseline',kcal:'88',
    },
  });
  const docs = await db.collection('tier1Recovery').get();
  expect(JSON.stringify(docs.docs.map(doc=>doc.data()))).not.toContain(alertToken);
});

it('ignores invalid tokens, alerts failed estimates once, and delivery errors never fail a meal', async () => {
  const send = vi.fn(async () => {throw new Error('private');});
  const handle = createRecoveryHandler(db, async () => estimateA0(['usda:171413']), Date.now, send);
  const submitWith = (alertToken:unknown) => ({auth,data:{...request().submit.data,alertToken}});
  for (const invalid of [undefined,123,'short','/topics/'+randomUUID(),'t'.repeat(4097)]) {
    expect(await handle(submitWith(invalid))).toMatchObject({state:'ready'});
  }
  const fail = createRecoveryHandler(db, async () => {throw new Error();}, Date.now, send);
  const failed = submitWith('device:' + randomUUID());
  expect(await fail(failed)).toMatchObject({state:'failed'});
  await fail(failed);
  expect(send).toHaveBeenCalledTimes(1);
  expect(send).toHaveBeenCalledWith({
    token:failed.data.alertToken,
    android:{priority:'high',ttl:300000},
    data:{kind:'tier1_failed',attemptId:failed.data.attemptId},
  });
  const docs = await db.collection('tier1Recovery').get();
  expect(JSON.stringify(docs.docs.map(doc=>doc.data()))).not.toContain(failed.data.alertToken);
  send.mockClear();
  expect(await handle(submitWith(randomUUID()))).toMatchObject({state:'ready'});
  expect(send).toHaveBeenCalledTimes(1);
});

it('ready alerts include a sanitized name and rounded whole kcal', async () => {
  const cases = [
    {mealName:'  Chicken   rice\nbowl  ', kcal:620.4, name:'Chicken rice bowl', digits:'620'},
    {mealName:'a'.repeat(200), kcal:12.6, name:'a'.repeat(80), digits:'13'},
    {mealName:'a'.repeat(79)+'🍚b', kcal:0, name:'a'.repeat(79), digits:'0'},
    {mealName:'a'.repeat(78)+'🍚b', kcal:10000, name:'a'.repeat(78)+'🍚', digits:'10000'},
  ];
  for (const item of cases) {
    const send = vi.fn(async () => {});
    const handle = createRecoveryHandler(
      db, async () => estimateWith(item.mealName, item.kcal), Date.now, send);
    const {submit} = request();
    const message = {...submit, data:{...submit.data, alertToken:'device:' + randomUUID()}};
    expect(await handle(message)).toMatchObject({state:'ready'});
    expect(send).toHaveBeenCalledTimes(1);
    expect(send).toHaveBeenCalledWith({
      token:message.data.alertToken,
      android:{priority:'high',ttl:300000},
      data:{
        kind:'tier1_ready', attemptId:message.data.attemptId,
        name:item.name, kcal:item.digits,
      },
    });
  }
});

it('ready alerts omit missing or invalid name and kcal fields', async () => {
  const cases: Array<{mealName:unknown; kcal:unknown; extra:Record<string,string>}> = [
    {mealName:'   ', kcal:Number.NaN, extra:{}},
    {mealName:'Chicken rice bowl', kcal:-3, extra:{name:'Chicken rice bowl'}},
    {mealName:null, kcal:Number.POSITIVE_INFINITY, extra:{}},
    {mealName:'Chicken rice bowl', kcal:undefined, extra:{name:'Chicken rice bowl'}},
  ];
  for (const item of cases) {
    const send = vi.fn(async () => {});
    const handle = createRecoveryHandler(
      db, async () => estimateWith(item.mealName, item.kcal), Date.now, send);
    const {submit} = request();
    const message = {...submit, data:{...submit.data, alertToken:'device:' + randomUUID()}};
    expect(await handle(message)).toMatchObject({state:'ready'});
    expect(send).toHaveBeenCalledWith({
      token:message.data.alertToken,
      android:{priority:'high',ttl:300000},
      data:{kind:'tier1_ready', attemptId:message.data.attemptId, ...item.extra},
    });
  }
});

it('alert formatting never throws or changes the stored or returned estimate', async () => {
  const estimate = estimateWith('  Chicken   rice\nbowl  ', 620.4);
  const send = vi.fn(async () => {});
  const handle = createRecoveryHandler(db, async () => estimate, Date.now, send);
  const {submit,status} = request();
  const message = {...submit, data:{...submit.data, alertToken:'device:' + randomUUID()}};
  expect(await handle(message)).toEqual({state:'ready', estimate});
  expect(await handle(status)).toEqual({state:'ready', estimate});
  expect(send).toHaveBeenCalledWith({
    token:message.data.alertToken,
    android:{priority:'high',ttl:300000},
    data:{
      kind:'tier1_ready', attemptId:message.data.attemptId,
      name:'Chicken rice bowl', kcal:'620',
    },
  });
  const malformed = {
    ...estimateA0(['usda:171413']), mealName:42, totals:null,
  } as unknown as ReturnType<typeof estimateA0>;
  const malformedSend = vi.fn(async () => {});
  const malformedHandle = createRecoveryHandler(
    db, async () => malformed, Date.now, malformedSend);
  const {submit:malformedSubmit} = request();
  const malformedMessage = {
    ...malformedSubmit,
    data:{...malformedSubmit.data, alertToken:'device:' + randomUUID()},
  };
  expect(await malformedHandle(malformedMessage)).toEqual({state:'ready', estimate:malformed});
  expect(malformedSend).toHaveBeenCalledWith({
    token:malformedMessage.data.alertToken,
    android:{priority:'high',ttl:300000},
    data:{kind:'tier1_ready', attemptId:malformedMessage.data.attemptId},
  });
});
