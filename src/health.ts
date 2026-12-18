export interface HealthStatus {
  readonly status: "ok";
  readonly service: string;
  readonly timestamp: string;
}

export function checkHealth(service: string, now: Date = new Date()): HealthStatus {
  const normalized = service.trim();
  if (normalized.length === 0) {
    throw new Error("Service name must be non-empty");
  }

  return {
    status: "ok",
    service: normalized,
    timestamp: now.toISOString(),
  };
}
