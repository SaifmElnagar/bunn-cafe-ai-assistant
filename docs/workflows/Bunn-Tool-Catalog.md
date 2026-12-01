# Bunn-Tool-Catalog

[← Workflow gallery](README.md) · [← Bunn-Core-Agent](Bunn-Core-Agent.md) · [Bunn-Pricing-Lookup →](Bunn-Pricing-Lookup.md)

**Product search with live stock from PostgreSQL and live prices from Airtable.**

![n8n canvas of Bunn-Tool-Catalog: Catalog Tool Input, Validate Search Input, Search Catalog & Stock (PostgreSQL), Get Live Prices (Airtable), Attach Live Prices](../images/workflows/Bunn-Tool-Catalog.png)

*A straight line: stock first (PostgreSQL), prices second (Airtable via `Get Live Prices (Airtable)`, which calls workflow `bunnWfPricing001`). Nothing here can change data.*

| | |
|---|---|
| **Area** | Sales and support |
| **State** | Published |
| **What starts it** | `Catalog Tool Input`, called by the `search_catalog` tool of `Product_and_Knowledge_Agent`. |
| **What it reads** | `bunn.catalog_search` (products + stock per branch) and [Bunn-Pricing-Lookup](Bunn-Pricing-Lookup.md). |
| **What it changes** | Nothing (read-only). |
| **Where its output goes** | `Attach Live Prices` → product list with availability and `live_prices` back to the agent. |
| **Export** | [`workflows/Bunn-Tool-Catalog.json`](../../workflows/Bunn-Tool-Catalog.json) (workflow ID `bunnWfCatalog001`) |

## Bunn example

For the photo of Guatemala Huehuetenango (sold out at both branches), the agent searched with `similar_to_json` built from the label facts and got two in-stock alternatives: Colombia Huila (EGP 340 / 250 g) and Brazil Cerrado (EGP 300 / 250 g).

## Reliability notes

A product with no active Airtable price is returned as "price not listed in Airtable — do not sell", so the bot cannot quote a missing price.
