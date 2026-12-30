import { beforeEach, describe, expect, it, vi } from "vitest";
import * as logger from "firebase-functions/logger";
import {
  createTier1CorrectionHandler,
  createCorrectionLimiter,
} from "../src/tier1-correction";

vi.mock("firebase-functions/logger", () => ({ info: vi.fn(), error: vi.fn() }));

const uid = { uid: "private-user" };
const input = {
  consent: "tier1-correction-v1",
  instruction: "make rice 200 grams",
  components: [{ index: 0, name: "private rice", grams: 100 }],
};

beforeEach(() => vi.clearAllMocks());

describe("correction callable", () => {
  it("requires authentication and correction-specific consent before inference", async () => {
    const infer = vi.fn(async () => ({ changes: [] }));
    const handle = createTier1CorrectionHandler(infer);
    await expect(handle({ auth: null, data: input })).rejects.toMatchObject({
      code: "unauthenticated",
    });
    await expect(
      handle({ auth: uid, data: { ...input, consent: "tier1-v1" } }),
    ).rejects.toMatchObject({ code: "permission-denied" });
    expect(infer).not.toHaveBeenCalled();
  });

  it.each([
    { ...input, instruction: " ".repeat(4) },
    { ...input, instruction: "x".repeat(501) },
    { ...input, components: [] },
    { ...input, components: Array.from({length: 21}, (_, index) => ({index, name: 'food', grams: 10})) },
    { ...input, components: [{ index: 1, name: "food", grams: 20 }] },
    { ...input, components: [{ index: 0, name: "", grams: 20 }] },
    { ...input, components: [{ index: 0, name: "food", grams: -1 }] },
    { ...input, components: [{ index: 0, name: "food", grams: Infinity }] },
    { ...input, components: [{ index: 0, name: "food", grams: 100001 }] },
    { ...input, extra: true },
  ])("rejects invalid request before inference", async (data) => {
    const infer = vi.fn(async () => ({ changes: [] }));
    await expect(
      createTier1CorrectionHandler(infer)({ auth: uid, data }),
    ).rejects.toMatchObject({ code: "invalid-argument" });
    expect(infer).not.toHaveBeenCalled();
  });

  it("returns only validated known unique operations, including zero", async () => {
    const handle = createTier1CorrectionHandler(async () => ({
      changes: [{ index: 0, grams: 0 }],
    }));
    expect(await handle({ auth: uid, data: input })).toEqual({
      changes: [{ index: 0, grams: 0 }],
    });
    expect(
      await createTier1CorrectionHandler(async () => ({ changes: [] }))({
        auth: uid,
        data: input,
      }),
    ).toEqual({ changes: [] });
  });

  it.each([
    { changes: [{ index: 1, grams: 12 }] },
    {
      changes: [
        { index: 0, grams: 12 },
        { index: 0, grams: 30 },
      ],
    },
    { changes: [{ index: 0, grams: -1 }] },
    { changes: [{ index: 0, grams: NaN }] },
    { changes: [{ index: 0, grams: 12, kcal: 42 }] },
    { changes: [], totals: { kcal: 42 } },
    { changes: Array.from({length: 21}, () => ({index: 0, grams: 10})) },
  ])("rejects malformed or untrusted model output", async (output) => {
    await expect(
      createTier1CorrectionHandler(async () => output)({
        auth: uid,
        data: input,
      }),
    ).rejects.toMatchObject({ code: "unavailable" });
  });

  it("returns the assumed weight only when the app asks for it", async () => {
    const infer = vi.fn(async () => ({
      changes: [{ index: 0, grams: 70 }],
      note: " 10 slices at about 7 g each ",
    }));
    const handle = createTier1CorrectionHandler(infer);
    expect(await handle({ auth: uid, data: input })).toEqual({
      changes: [{ index: 0, grams: 70 }],
    });
    expect(
      await handle({ auth: uid, data: { ...input, explain: true } }),
    ).toEqual({
      changes: [{ index: 0, grams: 70 }],
      note: "10 slices at about 7 g each",
    });
    await expect(
      handle({ auth: uid, data: { ...input, explain: "yes" } }),
    ).rejects.toMatchObject({ code: "invalid-argument" });
  });

  it("redacts request and provider data from diagnostic log and error", async () => {
    const err = await createTier1CorrectionHandler(async () => {
      throw new Error("private-provider");
    })({ auth: uid, data: input }).catch((e: unknown) => e);
    expect(err).toMatchObject({
      code: "unavailable",
      details: { reference: expect.any(String) },
    });
    expect(
      JSON.stringify([
        err,
        vi.mocked(logger.error).mock.calls,
        vi.mocked(logger.info).mock.calls,
      ]),
    ).not.toMatch(/private-|make rice/);
  });

  it("limits per user and expires buckets without unbounded growth", async () => {
    let now = 0;
    const limiter = createCorrectionLimiter({
      now: () => now,
      maxRequests: 2,
      windowMs: 1000,
      maxUsers: 1,
    });
    expect(limiter("one")).toBe(true);
    expect(limiter("one")).toBe(true);
    expect(limiter("one")).toBe(false);
    expect(limiter("two")).toBe(false);
    now = 1000;
    expect(limiter("two")).toBe(true);
  });
});

it("distinguishes safe HTTP status and invalid output in redacted diagnostics", async () => {
  const provider = createTier1CorrectionHandler(async () => {
    throw Object.assign(new Error("private-body"), { status: 429 });
  });
  const first = await provider({ auth: uid, data: input }).catch(
    (e: unknown) => e,
  );
  expect(first).toMatchObject({ details: { failureCategory: "http_429" } });
  expect(JSON.stringify(vi.mocked(logger.error).mock.calls)).not.toContain(
    "private-body",
  );
  const invalid = createTier1CorrectionHandler(async () => ({
    changes: [{ index: 3, grams: 10 }],
  }));
  const second = await invalid({ auth: uid, data: input }).catch(
    (e: unknown) => e,
  );
  expect(second).toMatchObject({
    details: { failureCategory: "invalid_output" },
  });
});

it("blocks inference once the per-user quota is exhausted", async () => {
  const infer = vi.fn(async () => ({ changes: [] }));
  const limit = createCorrectionLimiter({ maxRequests: 1 });
  const handler = createTier1CorrectionHandler(infer, limit);
  await handler({ auth: uid, data: input });
  await expect(handler({ auth: uid, data: input })).rejects.toMatchObject({
    code: "resource-exhausted",
  });
  expect(infer).toHaveBeenCalledTimes(1);
});
