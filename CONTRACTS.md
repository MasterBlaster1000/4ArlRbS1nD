# Interface & Data Contracts

Canonical API schemas, migrations, and module signatures live here. Keep entries concise so prompts stay within the 12K-token budget.

## Health Contract
- `checkHealth(service: string, now?: Date) -> { status: "ok", service: string, timestamp: string }`
- Trims surrounding whitespace; rejects empty or whitespace-only service names.
