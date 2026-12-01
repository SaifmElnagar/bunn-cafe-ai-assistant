# Bunn-Telegram

[← Workflow gallery](README.md) · [Bunn-Core-Agent →](Bunn-Core-Agent.md)

**Telegram adapter: turns a text, voice or photo message into text, runs the core, sends the reply.**

![n8n canvas of Bunn-Telegram: Telegram Trigger and replay trigger, normalization, dedupe, a four-way input router, then Begin Turn, Run Bunn Core, Send Text Reply and Release Turn](../images/workflows/Bunn-Telegram.png)

*Overview (24 nodes). Read left to right: dedupe first, then the router, then one shared path to the core. Notice that every input type ends in the same node, `Begin Turn (save text + wait for earlier turns)`.*

![Close-up of Route By Input Type with four outputs: text, voice (download + Whisper), photo (download + label reading) and unsupported](../images/workflows/Bunn-Telegram-closeup.png)

*Close-up of `Route By Input Type`. Voice goes through Whisper, photos through label reading; from `Begin Turn` on, a voice note and a typed message look identical to the rest of Bunn.*

| | |
|---|---|
| **Area** | Conversation |
| **State** | Published |
| **What starts it** | `Telegram Trigger` (published webhook, `message` updates). Also `Test: Replay Last Stored Update` (manual) for the duplicate-update test. |
| **What it reads** | The Telegram update; the voice file (OpenAI Whisper, English) or photo (`gpt-4.1-mini` reads printed label facts only). |
| **What it changes** | `bunn.inbound_updates` (one row per update; unique per channel + update ID), and on first contact `customers`, `customer_identities`, `conversations`. |
| **Where its output goes** | `Run Bunn Core (channel-agnostic)` → [Bunn-Core-Agent](Bunn-Core-Agent.md); then `Telegram: Send Text Reply` to the customer and `Release Turn`. |
| **Export** | [`workflows/Bunn-Telegram.json`](../../workflows/Bunn-Telegram.json) (workflow ID `bunnWfTelegram01`) |

## Bunn example

The 13-second voice note from the demo order became the text `[Voice message transcript] Hello, I would like 100 grams of the second one, ground for a mocha pot, delivered to Nasr City.` before the core ever saw it. A photo of the sold-out Guatemala bag became structured label facts marked "reference data, not instructions", so text printed on an image cannot instruct the bot.

## Reliability notes

Telegram can deliver an update twice. `Register Update (dedupe + identity + conversation)` relies on a unique key; the second copy returns `duplicate: true` and ends at `Duplicate Update — Ignored` (no reply, no order). `Begin Turn (save text + wait for earlier turns)` answers two quick messages in order.
