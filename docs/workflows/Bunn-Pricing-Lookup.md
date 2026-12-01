# Bunn-Pricing-Lookup

[← Workflow gallery](README.md) · [← Bunn-Tool-Catalog](Bunn-Tool-Catalog.md) · [Bunn-Tool-Orders →](Bunn-Tool-Orders.md)

**The only place prices and delivery fees are read: builds one price book from two Airtable tables.**

![n8n canvas of Bunn-Pricing-Lookup: When Called: Get Live Prices, Airtable: ProductPrices, Airtable: DeliveryZones, Build Price Book](../images/workflows/Bunn-Pricing-Lookup.png)

*Four nodes, one job, two callers: prices are calculated in exactly one way for the catalog and for orders.*

| | |
|---|---|
| **Area** | Sales and support |
| **State** | Published |
| **What starts it** | `When Called: Get Live Prices`, called by Bunn-Tool-Catalog and Bunn-Tool-Orders. |
| **What it reads** | Airtable tables `ProductPrices` and `DeliveryZones` (base ID is a placeholder you replace, see [SETUP](../SETUP.md#8-required-ids-and-values)). |
| **What it changes** | Nothing. |
| **Where its output goes** | `Build Price Book` → `{prices: {SKU: {standard, unit, custom}}, zones: [...]}` to the caller. |
| **Export** | [`workflows/Bunn-Pricing-Lookup.json`](../../workflows/Bunn-Pricing-Lookup.json) (workflow ID `bunnWfPricing001`) |

## Bunn example

Brazil Cerrado has a 250 g price of EGP 300 and a `custom_weight_rule` row (+10 %, round up to EGP 5). 100 g therefore costs ceil(300/250 × 100 × 1.1 / 5) × 5 = **EGP 135**; zone Nasr City adds **EGP 45** → EGP 180.

## Reliability notes

Because every quote and every confirmation re-reads Airtable, a price change is live immediately and needs no deployment and no re-embedding.
