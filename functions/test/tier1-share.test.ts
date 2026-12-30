import { randomUUID } from 'node:crypto';
import type { Firestore } from 'firebase-admin/firestore';
import { describe, expect, it } from 'vitest';
import { estimateA0 } from '../src/tier1-analysis';
import { createRecoveryHandler, purgeExpired } from '../src/tier1-recovery';
import { createShareHandler, shareDocumentId, shareOwner } from '../src/tier1-share';

type Stored = Record<string, unknown>;

class FakeDb {
  private collections = new Map<string, Map<string, Stored>>();
  private tick = 0;
  batchSizes: number[] = [];

  data(name: string): Map<string, Stored> {
    let store = this.collections.get(name);
    if (!store) {
      store = new Map();
      this.collections.set(name, store);
    }
    return store;
  }

  collection(name: string) {
    const store = this.data(name);
    const refFor = (id: string) => {
      const ref = {
        id,
        collection: name,
        get: async () => {
          const value = store.get(id);
          return {
            exists: value !== undefined,
            data: () => (value === undefined ? undefined : {...value}),
            updateTime: this.tick,
            ref,
          };
        },
        set: async (value: Stored) => {
          this.tick += 1;
          store.set(id, {...value});
        },
        update: async (fields: Stored) => {
          const current = store.get(id);
          if (!current) throw new Error('not found');
          this.tick += 1;
          store.set(id, {...current, ...fields});
        },
        delete: async () => {
          store.delete(id);
        },
      };
      return ref;
    };
    const query = (filters: Array<[string, string, unknown]>, limit: number) => ({
      where(field: string, op: string, value: unknown) {
        return query([...filters, [field, op, value]], limit);
      },
      limit(size: number) {
        return query(filters, size);
      },
      select() {
        return query(filters, limit);
      },
      async get() {
        const docs = [...store.entries()]
          .filter(([, value]) => filters.every(([field, op, target]) => {
            const actual = value[field];
            if (op === '==') return actual === target;
            if (op === '<=') {
              return typeof actual === 'number' && typeof target === 'number' && actual <= target;
            }
            throw new Error(`unsupported operator ${op}`);
          }))
          .slice(0, limit)
          .map(([id, value]) => ({
            ref: refFor(id),
            updateTime: this.tick,
            data: () => ({...value}),
          }));
        return {empty: docs.length === 0, size: docs.length, docs};
      },
    });
    return {
      doc: (id: string) => refFor(id),
      where: (field: string, op: string, value: unknown) => query([[field, op, value]], Infinity),
    };
  }

  batch() {
    const deletes: Array<{collection: string; id: string}> = [];
    return {
      delete(ref: {collection: string; id: string}) {
        deletes.push({collection: ref.collection, id: ref.id});
      },
      commit: async () => {
        this.batchSizes.push(deletes.length);
        for (const item of deletes) this.data(item.collection).delete(item.id);
      },
    };
  }

  async runTransaction<T>(fn: (tx: {
    get: (ref: {get: () => Promise<unknown>}) => Promise<unknown>;
    set: (ref: {collection: string; id: string}, value: Stored) => void;
    create: (ref: {collection: string; id: string}, value: Stored) => void;
    update: (ref: {collection: string; id: string}, fields: Stored) => void;
  }) => Promise<T>): Promise<T> {
    const writes: Array<() => void> = [];
    const tx = {
      get: (ref: {get: () => Promise<unknown>}) => ref.get(),
      set: (ref: {collection: string; id: string}, value: Stored) => {
        writes.push(() => {
          this.tick += 1;
          this.data(ref.collection).set(ref.id, {...value});
        });
      },
      create: (ref: {collection: string; id: string}, value: Stored) => {
        writes.push(() => {
          const store = this.data(ref.collection);
          if (store.has(ref.id)) throw new Error('document exists');
          this.tick += 1;
          store.set(ref.id, {...value});
        });
      },
      update: (ref: {collection: string; id: string}, fields: Stored) => {
        writes.push(() => {
          const store = this.data(ref.collection);
          const current = store.get(ref.id);
          if (!current) throw new Error('not found');
          this.tick += 1;
          store.set(ref.id, {...current, ...fields});
        });
      },
    };
    const result = await fn(tx);
    for (const write of writes) write();
    return result;
  }
}

const photo = Buffer.from([255, 216, 255, 224, 0, 2, 255, 217]);
const photoBase64 = photo.toString('base64');
const mealText = (id: string, extra: Record<string, unknown> = {}) =>
  JSON.stringify({id, name: 'Private bowl', ...extra});

function shareRequest(mealId: string, overrides: Record<string, unknown> = {}) {
  return {
    action: 'share',
    shareConsent: 'share-v1',
    mealId,
    revision: 1,
    meal: mealText(mealId),
    ...overrides,
  };
}

function jpeg(size: number): Buffer {
  const bytes = Buffer.alloc(size, 0);
  bytes.set([255, 216, 255]);
  bytes.set([255, 217], size - 2);
  return bytes;
}

describe('tier1 share handler', () => {
  it('requires share consent and rejects malformed share requests without writing', async () => {
    const db = new FakeDb();
    const handle = createShareHandler(db as unknown as Firestore);
    const uid = 'user-a';
    const mealId = randomUUID();
    await expect(handle(uid, shareRequest(mealId, {shareConsent: undefined})))
      .rejects.toMatchObject({code: 'permission-denied'});
    await expect(handle(uid, shareRequest(mealId, {shareConsent: 'tier1-v1'})))
      .rejects.toMatchObject({code: 'permission-denied'});
    const invalid = [
      shareRequest('not-a-uuid'),
      shareRequest(mealId.toUpperCase()),
      shareRequest(mealId, {revision: 0}),
      shareRequest(mealId, {revision: 1.5}),
      shareRequest(mealId, {revision: '1'}),
      shareRequest(mealId, {meal: 'not json'}),
      shareRequest(mealId, {meal: JSON.stringify([mealId])}),
      shareRequest(mealId, {meal: JSON.stringify(null)}),
      shareRequest(mealId, {meal: JSON.stringify({id: randomUUID()})}),
      shareRequest(mealId, {meal: JSON.stringify({id: mealId, photoPath: 'private'})}),
      shareRequest(mealId, {meal: 42}),
      shareRequest(mealId, {imageBase64: 'bad'}),
      shareRequest(mealId, {imageBase64: Buffer.from('not a jpeg').toString('base64')}),
      shareRequest(mealId, {extra: true}),
      {action: 'unshare'},
      {action: 'unshare', all: false},
      {action: 'unshare', all: true, mealId},
      {action: 'other'},
      null,
    ];
    for (const data of invalid) {
      await expect(handle(uid, data)).rejects.toMatchObject({code: 'invalid-argument'});
    }
    expect(db.data('tier1Shared').size).toBe(0);
  });

  it('returns photo_needed on a first share without a photo and writes nothing', async () => {
    const db = new FakeDb();
    const handle = createShareHandler(db as unknown as Firestore);
    const mealId = randomUUID();
    expect(await handle('user-a', shareRequest(mealId))).toEqual({state: 'photo_needed'});
    expect(db.data('tier1Shared').size).toBe(0);
  });

  it('never includes meal or photo data in errors', async () => {
    const db = new FakeDb();
    const handle = createShareHandler(db as unknown as Firestore);
    const mealId = randomUUID();
    const error = await handle('user-a', shareRequest(mealId, {
      meal: JSON.stringify({id: mealId, name: 'private meal secret', photoPath: 'private/path.jpg'}),
      imageBase64: Buffer.from('private photo').toString('base64'),
    })).catch((caught: unknown) => caught);
    expect(error).toMatchObject({code: 'invalid-argument'});
    expect(String(error)).not.toContain('private meal secret');
    expect(String(error)).not.toContain('private/path.jpg');
    expect(String(error)).not.toContain('private photo');
    expect(db.data('tier1Shared').size).toBe(0);
  });

  it('stores a hashed owner and document id and never stores the uid', async () => {
    const db = new FakeDb();
    const sharedAt = 1_700_000_000_000;
    const handle = createShareHandler(db as unknown as Firestore, () => sharedAt);
    const uid = 'private-uid';
    const mealId = randomUUID();
    expect(await handle(uid, shareRequest(mealId, {imageBase64: photoBase64})))
      .toEqual({state: 'shared'});
    const docs = db.data('tier1Shared');
    expect([...docs.keys()]).toEqual([shareDocumentId(uid, mealId)]);
    const stored = docs.get(shareDocumentId(uid, mealId));
    expect(stored).toEqual({
      owner: shareOwner(uid),
      mealId,
      revision: 1,
      meal: mealText(mealId),
      photo,
      sharedAt,
      expiresAt: sharedAt + 90 * 24 * 60 * 60 * 1000,
    });
    expect(Buffer.isBuffer(stored?.photo)).toBe(true);
    expect(JSON.stringify(stored)).not.toContain(uid);
    expect(JSON.stringify(stored)).not.toContain(photoBase64);
  });

  it('replaces only newer revisions and keeps photo, sharedAt and expiry', async () => {
    const db = new FakeDb();
    let now = 1_700_000_000_000;
    const handle = createShareHandler(db as unknown as Firestore, () => now);
    const uid = 'user-a';
    const mealId = randomUUID();
    const id = shareDocumentId(uid, mealId);
    const otherPhoto = Buffer.from([255, 216, 255, 225, 0, 3, 255, 217]);
    await handle(uid, shareRequest(mealId, {revision: 1, imageBase64: photoBase64}));
    const first = db.data('tier1Shared').get(id);
    now += 5000;
    const newerMeal = mealText(mealId, {kcal: 420});
    expect(await handle(uid, shareRequest(mealId, {
      revision: 2,
      meal: newerMeal,
      imageBase64: otherPhoto.toString('base64'),
    }))).toEqual({state: 'shared'});
    const second = db.data('tier1Shared').get(id);
    expect(second).toEqual({
      ...first,
      revision: 2,
      meal: newerMeal,
    });

    now += 5000;
    const latestMeal = mealText(mealId, {kcal: 450});
    expect(await handle(uid, shareRequest(mealId, {
      revision: 3,
      meal: latestMeal,
    }))).toEqual({state: 'shared'});
    const third = db.data('tier1Shared').get(id);
    expect(third).toEqual({
      ...second,
      revision: 3,
      meal: latestMeal,
    });

    expect(await handle(uid, shareRequest(mealId, {
      revision: 3,
      meal: mealText(mealId, {kcal: 999}),
    }))).toEqual({state: 'shared'});
    expect(db.data('tier1Shared').get(id)).toEqual(third);

    expect(await handle(uid, shareRequest(mealId, {
      revision: 2,
      meal: mealText(mealId, {kcal: 111}),
    }))).toEqual({state: 'shared'});
    expect(db.data('tier1Shared').get(id)).toEqual(third);
  });

  it('isolates meals and deletes by uid', async () => {
    const db = new FakeDb();
    const handle = createShareHandler(db as unknown as Firestore);
    const mealId = randomUUID();
    await handle('user-a', shareRequest(mealId, {imageBase64: photoBase64}));
    const ownerDoc = db.data('tier1Shared').get(shareDocumentId('user-a', mealId));

    expect(await handle('user-b', {action: 'unshare', mealId})).toEqual({state: 'removed'});
    expect(db.data('tier1Shared').get(shareDocumentId('user-a', mealId))).toEqual(ownerDoc);
    expect(await handle('user-b', {action: 'unshare', all: true}))
      .toEqual({state: 'removed'});
    expect(db.data('tier1Shared').get(shareDocumentId('user-a', mealId))).toEqual(ownerDoc);

    await handle('user-b', shareRequest(mealId, {imageBase64: photoBase64}));
    expect(db.data('tier1Shared').size).toBe(2);
    expect(db.data('tier1Shared').get(shareDocumentId('user-b', mealId))?.owner)
      .toBe(shareOwner('user-b'));
    expect(ownerDoc?.owner).toBe(shareOwner('user-a'));
  });

  it('enforces meal byte and JPEG byte limits', async () => {
    const db = new FakeDb();
    const handle = createShareHandler(db as unknown as Firestore);
    const uid = 'user-a';
    const exactMealId = randomUUID();
    const envelope = JSON.stringify({id: exactMealId, pad: ''});
    const exactMeal = JSON.stringify({
      id: exactMealId,
      pad: 'x'.repeat(200000 - Buffer.byteLength(envelope)),
    });
    expect(Buffer.byteLength(exactMeal)).toBe(200000);
    expect(await handle(uid, shareRequest(exactMealId, {meal: exactMeal})))
      .toEqual({state: 'photo_needed'});
    const overMealId = randomUUID();
    const overEnvelope = JSON.stringify({id: overMealId, pad: ''});
    const overMeal = JSON.stringify({
      id: overMealId,
      pad: 'x'.repeat(200001 - Buffer.byteLength(overEnvelope)),
    });
    expect(Buffer.byteLength(overMeal)).toBe(200001);
    await expect(handle(uid, shareRequest(overMealId, {meal: overMeal})))
      .rejects.toMatchObject({code: 'invalid-argument'});

    const exactPhotoId = randomUUID();
    const exactPhoto = jpeg(800000);
    expect(await handle(uid, shareRequest(exactPhotoId, {
      imageBase64: exactPhoto.toString('base64'),
    }))).toEqual({state: 'shared'});
    const storedPhoto = db.data('tier1Shared').get(shareDocumentId(uid, exactPhotoId))?.photo;
    expect(Buffer.isBuffer(storedPhoto)).toBe(true);
    expect((storedPhoto as Buffer).equals(exactPhoto)).toBe(true);

    const overPhotoId = randomUUID();
    await expect(handle(uid, shareRequest(overPhotoId, {
      imageBase64: jpeg(800001).toString('base64'),
    }))).rejects.toMatchObject({code: 'invalid-argument'});
    expect(db.data('tier1Shared').has(shareDocumentId(uid, overPhotoId))).toBe(false);
  });

  it('unshares all of one owner in batches of at most 100', async () => {
    const db = new FakeDb();
    const handle = createShareHandler(db as unknown as Firestore);
    const uid = 'user-a';
    for (let i = 0; i < 105; i++) {
      db.data('tier1Shared').set(shareDocumentId(uid, randomUUID()), {
        owner: shareOwner(uid),
        revision: 1,
      });
    }
    db.data('tier1Shared').set(shareDocumentId('user-b', randomUUID()), {
      owner: shareOwner('user-b'),
      revision: 1,
    });
    db.batchSizes = [];
    expect(await handle(uid, {action: 'unshare', all: true})).toEqual({state: 'removed'});
    expect(db.data('tier1Shared').size).toBe(1);
    expect(db.batchSizes).toEqual([100, 5]);
    expect(await handle(uid, {action: 'unshare', all: true}))
      .toEqual({state: 'removed'});
  });

  it('unshares a single meal and removes nothing when absent', async () => {
    const db = new FakeDb();
    const handle = createShareHandler(db as unknown as Firestore);
    const mealId = randomUUID();
    await handle('user-a', shareRequest(mealId, {imageBase64: photoBase64}));
    expect(await handle('user-a', {action: 'unshare', mealId})).toEqual({state: 'removed'});
    expect(db.data('tier1Shared').size).toBe(0);
    expect(await handle('user-a', {action: 'unshare', mealId})).toEqual({state: 'removed'});
  });

  it('purges expired shared meals and recovery records in bounded batches', async () => {
    const db = new FakeDb();
    for (let i = 0; i < 105; i++) {
      db.data('tier1Shared').set(shareDocumentId('user-a', randomUUID()), {
        owner: shareOwner('user-a'),
        expiresAt: 100,
      });
    }
    const freshId = shareDocumentId('user-a', randomUUID());
    db.data('tier1Shared').set(freshId, {owner: shareOwner('user-a'), expiresAt: 2000});
    for (let i = 0; i < 3; i++) {
      db.data('tier1Recovery').set(`recovery-${i}`, {expiresAt: 100});
    }
    db.batchSizes = [];
    await purgeExpired(db as unknown as Firestore, 1000);
    expect([...db.data('tier1Shared').keys()]).toEqual([freshId]);
    expect(db.data('tier1Recovery').size).toBe(0);
    expect(db.batchSizes).toEqual([3, 100, 5]);
  });

  it('routes share and unshare through the recovery callable without changing submit and status', async () => {
    const db = new FakeDb();
    const estimate = estimateA0(['usda:171413']);
    const now = 1_700_000_000_000;
    const handle = createRecoveryHandler(
      db as unknown as Firestore,
      async () => estimate,
      () => now,
      async () => {},
    );
    const uid = 'user-a';
    const attemptId = randomUUID();
    const mealId = randomUUID();

    await expect(handle({auth: null, data: shareRequest(mealId)}))
      .rejects.toMatchObject({code: 'unauthenticated'});
    await expect(handle({auth: {uid}, data: {
      action: 'other', attemptId,
    }})).rejects.toMatchObject({
      code: 'invalid-argument', message: 'Invalid estimate request.',
    });
    await expect(handle({auth: {uid}, data: {
      action: 'submit', attemptId: '../bad', cloudConsent: 'tier1-v1', imageBase64: photoBase64,
    }})).rejects.toMatchObject({code: 'invalid-argument'});
    await expect(handle({auth: {uid}, data: shareRequest(mealId, {
      shareConsent: 'wrong',
    })})).rejects.toMatchObject({code: 'permission-denied'});

    expect(await handle({auth: {uid}, data: {
      action: 'submit', attemptId, cloudConsent: 'tier1-v1', imageBase64: photoBase64,
    }})).toEqual({state: 'ready', estimate});
    expect(await handle({auth: {uid}, data: {action: 'status', attemptId}}))
      .toEqual({state: 'ready', estimate});
    expect(await handle({auth: {uid}, data: shareRequest(mealId, {
      imageBase64: photoBase64,
    })})).toEqual({state: 'shared'});
    expect(await handle({auth: {uid}, data: {action: 'unshare', mealId}}))
      .toEqual({state: 'removed'});
  });
});
