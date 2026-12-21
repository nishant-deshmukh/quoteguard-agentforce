# AI assist log

Notes on where AI-drafted code was changed after review. Started in QG-03; QG-11 will tidy it up.

## QG-03: policy engine

**Drafted by Claude Code:** `QG_CreditInfo`, `QG_DiscountPolicy`, `QG_DiscountPolicyTest` (15 tests, 100% coverage on the policy class).

**Changes after review**

| Change | Why |
|---|---|
| Renamed variables and reformatted `QG_DiscountPolicy` for readability. | The first draft packed too much on each line. |
| Removed the in-Apex sort (`sortBySortOrder`, `SortOrderComparator`, the `clone()`). The tiers must now arrive ordered by `Sort_Order__c`; the caller queries them with `ORDER BY Sort_Order__c`. | The database already sorts, once. Sorting again in `decide()` was extra code to keep and an extra cost on every call. |
| Removed two tests: "tiers passed in the wrong order" and "tiers sharing a sort order". | They only tested the removed sort. **This deliberately departs from the QG-03 brief**, which listed the wrong-order case. Ordering is now the caller's contract, stated in the comment on `decide()`. |
| Kept the null check on `tiers`. | Null or empty tiers must give `MISSING_DATA`. A failure never approves (rule 4). |

**Checked by hand**

- Rule order in `decide()` matches the table in section 3: null percent, range, credit missing or not ok, `ON_HOLD`, tier lookup, approval, overdue escalation, auto apply.
- Boundaries: 15 is auto-applied, 15.01 goes to the manager, 20 to the manager, 20.01 to the director, 100 to the director, 101 and -1 are blocked.
- Ran the policy in Execute Anonymous against the real tiers with an `ORDER BY` query. The outcomes matched.

**Result:** 13 tests pass, `QG_DiscountPolicy` at 100% coverage.

## QG-06R: consolidate classes, summary moves to Flow

| Change | Why |
|---|---|
| Merged `QG_CreditInfo` into `QG_ErpClient.CreditInfo` and `QG_QuoteService` into `QG_RequestDiscountAction.getQuoteContext`; replaced `QG_GetQuoteSummaryAction` with the flow `QG_Quote_Get_Summary`. Claude Code drafted the flow XML; it was deployed as a draft, debugged in Flow Builder, then activated. | Five Apex classes instead of nine, with no change in behaviour. The read-only summary needs no code. Known difference: the old action wrote an `Agent_Action_Log__c` row, the flow does not. |

## QG-07: flow applies the approved discount

| Change | Why |
|---|---|
| Built `Quote Exception \| After Update \| Apply Approved Discount` in Flow Builder with Claude Code driving the UI: one record-triggered flow with a Decision (Approved, Rejected, Approved Without Discount). Approved updates the quote lines, marks the exception applied and logs Success; Rejected logs Blocked; every write has a fault path to a Failed log. Claude Code also ran the edge-case tests and found that an approved exception with a blank discount logged Success and cleared line discounts, so V2 adds the Approved Without Discount path (Missing Data log, no line change). | One flow per object per trigger type, so a Decision instead of a second flow. A failure never approves (design rule 4). Added the log fields to the Agent Action Log page layout so the audit trail is visible in the UI. |

## QG-11: approval moves from the exception record to the Quote

| Change | Why |
|---|---|
| Added `Quote.Approval_Status__c` and `Approver__c`, an approval process on Quote with recall, field history, and the new `QG_RequestUnlockAction`. `QG_RequestDiscountAction` now checks the approval status first, asks before recalling, writes line discounts and submits with the rep's reason. `QG_Quote_Exception_Apply_Approved` became `Quote \| After Update \| Log Approval Decision` and applies nothing. Claude Code ran the tests (59 of 59) and found that a quote cannot be an approver queue, so Apex fills `Approver__c`. | The approval trail sits on the record the rep already works on. Details and limits in `docs/quote-approval-handover.md`. |
