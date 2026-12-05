import { beforeEach, expect, it, vi } from "vitest";
const mock = vi.hoisted(() => ({ construct: vi.fn(), generate: vi.fn() }));
vi.mock("@google/genai", () => ({
  GoogleGenAI: class {
    models = { generateContent: mock.generate };
    constructor(options: unknown) {
      mock.construct(options);
    }
  },
  ThinkingLevel: { LOW: "LOW" },
}));
import { inferCorrection } from "../src/tier1-correction";

const request = {
  consent: "tier1-correction-v1" as const,
  instruction: "rice 200g",
  components: [{ index: 0, name: "rice", grams: 100 }],
};
beforeEach(() => {
  mock.construct.mockReset();
  mock.generate.mockReset();
});
it("sends only compact correction data to pinned Vertex model", async () => {
  mock.generate.mockResolvedValue({
    modelVersion: "gemini-3.8-flash",
    text: '{"changes":[{"index":0,"grams":200}]}',
  });
  expect(await inferCorrection(request)).toEqual({
    changes: [{ index: 0, grams: 200 }],
  });
  expect(mock.construct).toHaveBeenCalledWith(
    expect.objectContaining({
      vertexai: true,
      location: "us",
      apiVersion: "v1",
      httpOptions: expect.objectContaining({
        timeout: 30000,
        retryOptions: { attempts: 1 },
      }),
    }),
  );
  const call = mock.generate.mock.calls[0]![0];
  expect(call.model).toBe("gemini-3.8-flash");
  expect(call.config).toMatchObject({
    responseMimeType: "application/json",
    maxOutputTokens: 1024,
    thinkingConfig: { thinkingLevel: "LOW" },
  });
  const text = call.contents[0].parts[0].text as string;
  expect(text).toContain('"instruction":"rice 200g"');
  expect(text).not.toContain("tier1-correction-v1");
});
it("rejects an unexpected model and empty output", async () => {
  mock.generate.mockResolvedValue({
    modelVersion: "other",
    text: '{"changes":[]}',
  });
  await expect(inferCorrection(request)).rejects.toThrow();
  mock.generate.mockResolvedValue({
    modelVersion: "gemini-3.8-flash",
    text: "",
  });
  await expect(inferCorrection(request)).rejects.toThrow();
});
