import { describe, expect, it } from "vitest";
import { checkHealth } from "./health.js";

describe("checkHealth contract", () => {
  it("returns normalized ok payload for a valid service name", () => {
    const fixedDate = new Date("2026-01-01T00:00:00.000Z");
    expect(checkHealth("  billing-api  ", fixedDate)).toEqual({
      status: "ok",
      service: "billing-api",
      timestamp: "2026-01-01T00:00:00.000Z",
    });
  });

  it("uses current timestamp when now is omitted", () => {
    const result = checkHealth("auth-api");
    expect(result.status).toBe("ok");
    expect(result.service).toBe("auth-api");
    expect(Number.isNaN(Date.parse(result.timestamp))).toBe(false);
  });

  it("rejects empty or whitespace-only service names", () => {
    expect(() => checkHealth("")).toThrow("Service name must be non-empty");
    expect(() => checkHealth("   ")).toThrow("Service name must be non-empty");
  });
});
