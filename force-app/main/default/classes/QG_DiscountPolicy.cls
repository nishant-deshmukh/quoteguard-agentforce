/**
 * The discount policy. Pure function: no SOQL, DML or callouts.
 * The caller passes the tiers in, so every threshold stays in Custom Metadata.
 */
public with sharing class QG_DiscountPolicy {
    public enum Outcome { AUTO_APPLY, NEEDS_APPROVAL, BLOCKED, HELD, MISSING_DATA }

    public class Decision {
        public Outcome outcome;
        public String reason;
        public String tierName;
        public String approverUsername;
    }

    private static final String STATUS_ON_HOLD = 'ON_HOLD';

    /** The order of these checks is the policy. Do not reorder them. */
    public static Decision decide(Decimal requestedPct, QG_CreditInfo credit, List<QG_Discount_Tier__mdt> tiers) {
        if (requestedPct == null) {
            return result(Outcome.MISSING_DATA, 'No discount percent was given.');
        }
        if (requestedPct < 0 || requestedPct > 100) {
            return result(Outcome.BLOCKED, 'Invalid discount: it must be between 0 and 100.');
        }
        // An incomplete answer counts as no answer: a failure never approves.
        if (credit == null || credit.ok != true || String.isBlank(credit.status) || credit.overdueInvoices == null) {
            return result(Outcome.HELD, 'Credit information is not available from the ERP.');
        }
        if (credit.status == STATUS_ON_HOLD) {
            return result(Outcome.BLOCKED, 'The customer is on credit hold.');
        }

        List<QG_Discount_Tier__mdt> ordered = sortBySortOrder(tiers);
        QG_Discount_Tier__mdt tier = firstTierCovering(requestedPct, ordered);
        if (tier == null) {
            return result(Outcome.MISSING_DATA, 'No discount tier covers this percent.');
        }
        if (tier.Requires_Approval__c) {
            return result(Outcome.NEEDS_APPROVAL, 'This discount needs approval.', tier);
        }
        if (credit.overdueInvoices > 0) {
            QG_Discount_Tier__mdt approvalTier = firstTierRequiringApproval(ordered);
            if (approvalTier == null) {
                return result(Outcome.MISSING_DATA, 'No approval tier is set up for a customer with overdue invoices.');
            }
            return result(Outcome.NEEDS_APPROVAL, 'The customer has overdue invoices, so approval is required.', approvalTier);
        }
        return result(Outcome.AUTO_APPLY, 'Within the automatic discount limit.', tier);
    }

    /** Returns a sorted copy; the caller's list is left as it was. */
    private static List<QG_Discount_Tier__mdt> sortBySortOrder(List<QG_Discount_Tier__mdt> tiers) {
        List<QG_Discount_Tier__mdt> copy = tiers == null ? new List<QG_Discount_Tier__mdt>() : tiers.clone();
        copy.sort(new SortOrderComparator());
        return copy;
    }

    private static QG_Discount_Tier__mdt firstTierCovering(Decimal pct, List<QG_Discount_Tier__mdt> ordered) {
        for (QG_Discount_Tier__mdt tier : ordered) {
            if (pct <= tier.Max_Discount__c) {
                return tier;
            }
        }
        return null;
    }

    private static QG_Discount_Tier__mdt firstTierRequiringApproval(List<QG_Discount_Tier__mdt> ordered) {
        for (QG_Discount_Tier__mdt tier : ordered) {
            if (tier.Requires_Approval__c) {
                return tier;
            }
        }
        return null;
    }

    private static Decision result(Outcome outcome, String reason) {
        Decision decision = new Decision();
        decision.outcome = outcome;
        decision.reason = reason;
        return decision;
    }

    private static Decision result(Outcome outcome, String reason, QG_Discount_Tier__mdt tier) {
        Decision decision = result(outcome, reason);
        decision.tierName = tier.DeveloperName;
        decision.approverUsername = tier.Approver_Username__c;
        return decision;
    }

    private class SortOrderComparator implements Comparator<QG_Discount_Tier__mdt> {
        public Integer compare(QG_Discount_Tier__mdt first, QG_Discount_Tier__mdt second) {
            if (first.Sort_Order__c == second.Sort_Order__c) {
                return 0;
            }
            return first.Sort_Order__c < second.Sort_Order__c ? -1 : 1;
        }
    }
}
