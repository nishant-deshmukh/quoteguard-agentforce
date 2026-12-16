# QG-11: quote approval moved to the Quote

Handover and demo script for the change that moves approval from `Quote_Exception__c` to the Quote itself.

## What changed

| Area | Before | Now |
|---|---|---|
| Where approval lives | `Quote_Exception__c` record per request | The Quote: `Approval_Status__c` (None, Pending, Approved, Rejected) and `Approval_Level__c` (set by Apex from the tiers) |
| Rep edits | Rep could not touch either field | Both read-only for QG Sales Rep. Only Apex and the approval process write them |
| Discount | Held on the exception until approved | Written to the quote lines before submitting. The Quote `Discount` is calculated from the lines and is never written |
| Approver | Username on each `QG_Discount_Tier__mdt` record | The approval process picks the approver, not Apex: step 1 is the submitter's manager, step 2 is the Director and runs only when `Approval_Level__c` is 2 or more. `Approver_Username__c` is deleted |
| Policy | `QG_DiscountPolicy` named the approver | It returns the tier and the approval level. Apex writes the level to the Quote; it names no approver |
| Audit log | Several writers | `QG_ActionLogger` is the only writer of `Agent_Action_Log__c` (system mode) plus an invocable method for flows |
| Flows | Apply Approved Discount (exception) | `Quote \| Autolaunched \| Get Quote Summary` (adds approval status and approver, fault path logs) and `Quote \| After Update \| Log Approval Decision` (logs only, applies nothing) |
| History | none | Field history on `Quote.Approval_Status__c` and `QuoteLineItem.Discount` |
| New action | none | `QG_RequestUnlockAction`: asks Deal Desk (task and email). It cannot unlock anything |

## Request Discount, step by step

1. Read the quote as the rep (USER_MODE). No access: stop.
2. `Approval_Status__c` is **Approved**: refuse, log Blocked, point to Deal Desk. Nothing changes.
3. `Approval_Status__c` is **Pending**: ask the rep. Only with `confirmRecall = true` is the old request recalled, and the recall is logged (old percent, new percent, user, time).
4. Credit check through the ERP. A bad answer holds the quote: Needs Review plus a Task on the quote. Nothing is auto-approved.
5. Policy decides. Under 15% and a clean customer: line discounts are written directly. Otherwise the lines are written and the quote is submitted with the rep's reason as the approval comment.
6. No manager on the rep: log Failed and apply nothing.
7. Any exception: rollback to the savepoint, "Something went wrong and no changes were made.", Failed log row.

## Approval process `QG_Quote_Approval`

Step 1, **Manager**, goes to the manager of the user who submitted (the rep). Step 2, **Director**, goes to a fixed user (today Priya Agent) and runs only when `Approval_Level__c` is 2 or more; when its criteria are not met the manager's approval is final. Submit sets Pending and locks. Final approval sets Approved and stays locked. Final rejection sets Rejected and unlocks. Recall sets None and unlocks. Approval History is on the Quote layout. Apex writes only the level; it holds no approver, role or group. The reply names the first approver (the manager) and says the request moves on through the approval chain when the level is above 1. **Repo note:** the Director user in step 2 is a placeholder (`__DIRECTOR_USERNAME__`) because this repo is public. The org has the real user. Replace the placeholder with the Director's username when deploying to another org. Adding a level 3 later means a new tier record plus a new process version with one more step (criteria level 3 or more); Salesforce does not allow adding steps to an active process, so each version replaces the last. The earlier `QG_Quote_Sign_Off` is deactivated and could not be deleted in this org (Salesforce reported unfinished approvals but none were found), and `Quote.Approver__c` stays because that old process still references it. Neither is used.

## Known limits (read before the call)

- **No queue or group as approver.** The standard Quote approval step cannot take a Public Group, Role or Queue (tested in this org). Step 2 is therefore one fixed user. Several Directors at once would need a Flow-based approval, which can take a group. That is a later step. The level write is in system mode (reps are read-only), documented in code.
- **No discount in the entry criteria.** Overdue customers need approval even at 15% or less, so Apex decides who is submitted.
- **A high discount saved by hand and never submitted is not caught.** There is no validation rule on purpose.
- **Rejection comment is optional.** A page layout or validation rule cannot see approval step comments, and a trigger was ruled out.
- **Deal Desk "can unlock".** A permission set cannot unlock a record. Unlock stays an admin action; the agent only asks.
- **Custom terms** are not re-checked after a later discount change.
- **`Quote_Exception__c`** and its approval process are kept untouched in the org and repo and are unused. To restore the old behaviour, check out tag `savepoint-before-quote-approval`.
- **Old flow.** `QG_Quote_Exception_Apply_Approved` could not be deleted from the org (Salesforce refuses). It is set Obsolete there and removed from the repo.
- **Agent script.** `QuoteGuard_1.agent` is updated and validates, but is not published: `sf agent publish` looked for a bundle named `QuoteGuard`. Publish it from Agentforce Builder.

## Demo script

1. As Rep A, "give quote Q 7%": applied straight to the lines, log Success.
2. "Make it 18%": goes to the rep's manager, quote shows Pending and is locked.
3. "Make it 5%": the agent asks to recall. Say yes: old request recalled, 5% applied, one approval left, recall row in the log.
4. Ask for 18% again, then as the manager approve with a comment: Approved, locked, log row "Log Approval Decision / Success".
5. As the rep ask for a new discount on the approved quote: refused. Say yes to "ask Deal Desk to unlock": task and email, log Pending Human.
6. Reject path: submit, manager rejects: quote unlocks, Rejected, log Blocked with the comment.
7. 25%: goes to the rep's manager first, then moves on to the Director (Priya Agent). Rep B's request goes to Rep B's own manager.
8. Rep with no manager: Failed, nothing applied.

## Tests

`sf apex run test -o kestrel` on `QG_RequestDiscountActionTest` (26), `QG_DiscountPolicyTest`, `QG_ErpClientTest`, `QG_RequestCustomTermsActionTest`, `QG_RequestUnlockActionTest`, `QG_ActionLoggerTest`: 61 of 61 pass.
