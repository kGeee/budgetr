import { describe, expect, it } from "vitest";

describe("Vercel entry", () => {
  it("wires the handler (no network: only requests rejected before the model)", async () => {
    process.env.ANTHROPIC_API_KEY ??= "sk-ant-test-not-a-real-key";
    const { GET, POST } = await import("../api/v1/categorize.js");
    expect((await GET(new Request("https://x.test/v1/categorize"))).status).toBe(405);
    const bad = new Request("https://x.test/v1/categorize", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ payees: [], extra: 1 }),
    });
    expect((await POST(bad)).status).toBe(400);
  });
});
