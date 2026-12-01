# Bunn-Core-Agent

[← Workflow gallery](README.md) · [← Bunn-Telegram](Bunn-Telegram.md) · [Bunn-Tool-Catalog →](Bunn-Tool-Catalog.md)

**Channel-agnostic brain: a coordinator agent with memory, three specialist agents and their tools.**

![n8n canvas of Bunn-Core-Agent: Core Input, Load Customer Context, Prepare Coordinator Prompt, Bunn Coordinator and Final Reply, with model, memory, three specialist agents and fifteen tool nodes below](../images/workflows/Bunn-Core-Agent.png)

*Overview (27 nodes). Top row is the normal execution path. Everything below hangs off `Bunn Coordinator` through the Chat Model, Memory and Tool connectors (dashed lines). Notice that only the coordinator has memory.*

![Close-up of Bunn Coordinator connected to Product_and_Knowledge_Agent and Order_Agent, each with its own OpenAI model and tool nodes](../images/workflows/Bunn-Core-Agent-closeup.png)

*Close-up: the coordinator calls a specialist like any other tool, and the specialist calls its own tools. `Order_Agent` owns `check_delivery_zone`, `save_order_draft` and `confirm_order_draft`, all of which run [Bunn-Tool-Orders](Bunn-Tool-Orders.md).*

| | |
|---|---|
| **Area** | Conversation |
| **State** | Published |
| **What starts it** | `Core Input` (Execute Workflow Trigger), called by Bunn-Telegram. |
| **What it reads** | `bunn.core_context` (open draft, open booking proposals, cases under human review for this customer only) and `bunn.bunn_chat_histories` (Postgres chat memory, last 20 interactions per conversation). |
| **What it changes** | Chat memory. Every other change happens inside the tool workflows it calls. |
| **Where its output goes** | `Final Reply` → `{reply_text, confirm_signal}` back to Bunn-Telegram. |
| **Export** | [`workflows/Bunn-Core-Agent.json`](../../workflows/Bunn-Core-Agent.json) (workflow ID `bunnWfCoreAgent1`) |

## Bunn example

For "Pickup at Zamalek please. And I want to brew better at home." the coordinator called `Order_Agent` (draft DR-000001, EGP 340) and `Training_and_Booking_Agent` (Home Brewing Essentials dates) and wrote one reply with both. `Prepare Coordinator Prompt` computes `confirm_signal` with a fixed pattern ("yes", "confirm", "book it" → YES; "wait", "change" → NO; "no email" stays harmless); photos never count.

## Reliability notes

Only four nodes are AI agents: `Bunn Coordinator` (gpt-4.1, temperature 0.2) and `Product_and_Knowledge_Agent`, `Order_Agent`, `Training_and_Booking_Agent` (gpt-5-mini, low reasoning). Tool inputs such as `customer_id`, `turn_id` and `confirm_signal` are bound by expressions; the model fills only business fields via `$fromAI(...)`.
