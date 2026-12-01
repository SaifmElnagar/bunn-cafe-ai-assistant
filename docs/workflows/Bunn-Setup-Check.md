# Bunn-Setup-Check

[← Workflow gallery](README.md) · [← Bunn-Test-Harness](Bunn-Test-Harness.md)

**Read-only check that every credential works: PostgreSQL, OpenAI, knowledge search, Airtable.**

![n8n canvas of Bunn-Setup-Check: Run Check, Postgres: Bunn database, two OpenAI embedding requests, Knowledge search (active versions), an Airtable lookup, Summary](../images/workflows/Bunn-Setup-Check.png)

*A straight chain of read-only checks. Useful after any credential change.*

| | |
|---|---|
| **Area** | Email and operations |
| **State** | Manual (not published) · live-only, no export |
| **What starts it** | `Run Check` (manual). Never published. |
| **What it reads** | Counts products and training slots and the pgvector version; makes two small embedding requests; runs one active-version knowledge search; looks up one Airtable price row. |
| **What it changes** | Nothing. Every node continues on error. |
| **Where its output goes** | `Summary`: one line per check, "OK …" or "FAILED: …". |
| **Export** | None (live-only helper, see below) |

## Bunn example

Used while connecting credentials during the original installation; it ran four times, before the first customer test.

## Reliability notes

**Why there are 14 live workflows but 13 exports:** this helper was generated during setup with the installation's own credential references and Airtable base filled in. It is a setup aid, not part of the product, so it is intentionally not exported. The screenshot shows the live canvas; rebuild it in your instance if you want the same check (credential names in node titles are yours to choose).
