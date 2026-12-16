# QG-11: quote approval moved to the Quote

Handover and demo script for the change that moves approval from `Quote_Exception__c` to the Quote itself.

## What changed

| Area | Before | Now |
|---|---|---|
| Where approval lives | `Quote_Exception__c` record per request | The Quote: `Approval_Status__c` (None, Pending, Approved, Rejected) and `Approver__c` |
| Rep edits | Rep could not touch either field | Both read-only for QG Sales Rep. Only Apex and the approval process write them |
| Discount | Held on the exception until approved | Written to the quote lines before submitting. The Quote `Discount` is calculated from the lines and is never written |
| Approver | Username on each `QG_Discount_Tier__mdt` record | Level 1 is the rep's manager (`Approver__c`). Level 2 is every active member of public group `QG_Directors` (up to 5), in `Approver__c` and `Director_Approver_2` to `5__c`. First response decides. `Approver_Username__c` is deleted |
| Policy | `QG_DiscountPolicy` named the approver | It returns the tier and an approval level only |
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

Two steps, chosen by `Approval_Level__c` (set by Apex): **Manager Sign-off** (level 1, the user in `Approver__c`) and **Director Sign-off** (level 2, five related-user fields, first response wins). A level 1 request skips the Director step and a level 2 request skips the manager step, so Directors never see manager-level requests and the manager never sees Director-level ones. Submit sets Pending and locks. Final approval sets Approved and stays locked. Final rejection sets Rejected and unlocks. Recall sets None and unlocks. Approval History is on the Quote layout. Unused Director slots repeat the first Director, because a related-user approver cannot be empty.

## Known limits (read before the call)

- **No queue or group as approver.** A queue for Quote cannot be used as approver. Tested in this org: standard Quote is Controlled by Parent, so it is not in the queue object list; with Quote set to Private a queue that supports Quote could be created, but the approval step still refused it ("doesn't exist as a queue") while a control queue worked for `Quote_Exception__c`. The step also has no Public Group option, and queues for Approval Work Item or Approval Submission are refused too. The sharing change was reverted. Directors are therefore five related-user fields filled by Apex from `QG_Directors`, which gives queue-like behaviour (everyone listed gets a work item, first response closes the rest). Only the first 5 members of the group are used. The routing fields are written in system mode (reps are read-only), documented in code.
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
7. 25%: goes to the Director (Priya Agent). Rep B's request goes to Rep B's own manager.
8. Rep with no manager: Failed, nothing applied.

## Tests

`sf apex run test -o kestrel` on `QG_RequestDiscountActionTest` (26), `QG_DiscountPolicyTest`, `QG_ErpClientTest`, `QG_RequestCustomTermsActionTest`, `QG_RequestUnlockActionTest`, `QG_ActionLoggerTest`: 61 of 61 pass.
