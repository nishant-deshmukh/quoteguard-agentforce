# quoteguard-agentforce

## Design rules
1. **The agent talks, Apex decides.** Thresholds and approval routing live in Apex plus Custom Metadata, never in the prompt. The LLM cannot be talked into a bigger discount.
2. **The agent acts as the user.** An employee agent runs as the logged-in rep, and every query and DML uses USER_MODE. If the rep cannot see a quote, neither can the agent.
3. **Every action leaves a trail.** Each action writes an `Agent_Action_Log__c` row: what changed, who approved, who owns the next step.
4. **A failure never approves.** ERP down, bad JSON, missing data: the quote is held or the request refused. Nothing is auto-approved.
5. **Fewer, fatter actions.** Salesforce meters agent actions, so one Request Discount action does the whole job instead of five chatty ones. That is cheaper per successful task and easier to test.
6. **Apex only where it earns its place.** Apex stays for the ERP callout, the discount decision and the custom-terms write. Read-only work, like the quote summary, is a Flow (`Quote | Autolaunched | Get Quote Summary`). Helper types live inside the class that owns them (`QG_ErpClient.CreditInfo`, `QG_RequestDiscountAction.getQuoteContext`).

## Naming conventions
- **Apex:** prefix `QG_`. Test classes end in `Test`. No hardcoded IDs, usernames or thresholds.
- **Flows:** label `Object | Type | Purpose` (same as Kestrel). Constants prefixed `CONST_`, Text formulas prefixed `forT_`. Test in debug before activating.
- **Branches:** like `feature/qg-03-policy-engine`. Never commit to `main`.
- **Commits:** like `QG-03: add discount policy engine with boundary tests`. Small, one idea each.
- **Secrets:** never commit auth URLs, tokens or `.sf` folders.

## Working rules
- Run the test class after every change and show me the result.
- Never use hardcoded IDs.
- All SOQL and DML uses USER_MODE unless I say otherwise.
