@IsTest
private class QG_DiscountPolicyTest {
    private static final String MANAGER = 'manager@example.test';
    private static final String DIRECTOR = 'director@example.test';

    private static QG_Discount_Tier__mdt tier(String name, Decimal max, Boolean approval, Integer order, String approver) {
        return new QG_Discount_Tier__mdt(
            DeveloperName = name,
            Max_Discount__c = max,
            Requires_Approval__c = approval,
            Sort_Order__c = order,
            Approver_Username__c = approver
        );
    }

    private static List<QG_Discount_Tier__mdt> tiers() {
        return new List<QG_Discount_Tier__mdt>{
            tier('Auto', 15, false, 1, null),
            tier('Manager', 20, true, 2, MANAGER),
            tier('Director', 100, true, 3, DIRECTOR)
        };
    }

    private static QG_CreditInfo credit(String status, Integer overdue) {
        QG_CreditInfo info = new QG_CreditInfo();
        info.ok = true;
        info.status = status;
        info.overdueInvoices = overdue;
        return info;
    }

    private static QG_DiscountPolicy.Decision decide(Decimal pct) {
        return QG_DiscountPolicy.decide(pct, credit('OK', 0), tiers());
    }

    @IsTest
    static void zeroAndFifteenAreAutoApplied() {
        for (Decimal pct : new List<Decimal>{ 0, 15 }) {
            QG_DiscountPolicy.Decision d = decide(pct);
            Assert.areEqual(QG_DiscountPolicy.Outcome.AUTO_APPLY, d.outcome, pct + '% should auto apply');
            Assert.areEqual('Auto', d.tierName, pct + '% should use the auto tier');
            Assert.areEqual(null, d.approverUsername, pct + '% needs no approver');
        }
    }

    @IsTest
    static void justAboveFifteenAndTwentyGoToManager() {
        for (Decimal pct : new List<Decimal>{ 15.01, 20 }) {
            QG_DiscountPolicy.Decision d = decide(pct);
            Assert.areEqual(QG_DiscountPolicy.Outcome.NEEDS_APPROVAL, d.outcome, pct + '% should need approval');
            Assert.areEqual('Manager', d.tierName, pct + '% should use the manager tier');
            Assert.areEqual(MANAGER, d.approverUsername, pct + '% should go to the manager');
        }
    }

    @IsTest
    static void justAboveTwentyAndHundredGoToDirector() {
        for (Decimal pct : new List<Decimal>{ 20.01, 100 }) {
            QG_DiscountPolicy.Decision d = decide(pct);
            Assert.areEqual(QG_DiscountPolicy.Outcome.NEEDS_APPROVAL, d.outcome, pct + '% should need approval');
            Assert.areEqual(DIRECTOR, d.approverUsername, pct + '% should go to the director');
        }
    }

    @IsTest
    static void outsideZeroToHundredIsBlocked() {
        for (Decimal pct : new List<Decimal>{ -1, -0.01, 100.01, 101 }) {
            Assert.areEqual(QG_DiscountPolicy.Outcome.BLOCKED, decide(pct).outcome, pct + '% is invalid');
        }
    }

    @IsTest
    static void nullPercentIsMissingDataEvenWithoutCredit() {
        QG_DiscountPolicy.Decision d = QG_DiscountPolicy.decide(null, null, tiers());
        Assert.areEqual(QG_DiscountPolicy.Outcome.MISSING_DATA, d.outcome, 'The percent is checked before credit');
    }

    @IsTest
    static void invalidPercentIsBlockedBeforeCreditIsChecked() {
        QG_DiscountPolicy.Decision d = QG_DiscountPolicy.decide(101, null, tiers());
        Assert.areEqual(QG_DiscountPolicy.Outcome.BLOCKED, d.outcome, 'Range is checked before credit');
    }

    @IsTest
    static void missingOrFailedCreditIsHeld() {
        QG_CreditInfo failed = credit('OK', 0);
        failed.ok = false;
        QG_CreditInfo unknownOk = credit('OK', 0);
        unknownOk.ok = null;
        List<QG_CreditInfo> cases = new List<QG_CreditInfo>{
            null, failed, unknownOk, credit(null, 0), credit('OK', null)
        };
        for (QG_CreditInfo info : cases) {
            QG_DiscountPolicy.Decision d = QG_DiscountPolicy.decide(5, info, tiers());
            Assert.areEqual(QG_DiscountPolicy.Outcome.HELD, d.outcome, 'Should be held for credit: ' + info);
        }
    }

    @IsTest
    static void customerOnHoldIsBlocked() {
        QG_DiscountPolicy.Decision d = QG_DiscountPolicy.decide(5, credit('ON_HOLD', 0), tiers());
        Assert.areEqual(QG_DiscountPolicy.Outcome.BLOCKED, d.outcome, 'ON_HOLD blocks even a small discount');
    }

    @IsTest
    static void overdueInvoicesEscalateASmallDiscountToManager() {
        QG_DiscountPolicy.Decision d = QG_DiscountPolicy.decide(5, credit('OK', 2), tiers());
        Assert.areEqual(QG_DiscountPolicy.Outcome.NEEDS_APPROVAL, d.outcome, '5% with overdue needs approval');
        Assert.areEqual('Manager', d.tierName, 'Escalates to the first approval tier');
        Assert.areEqual(MANAGER, d.approverUsername, 'Escalates to the manager');
    }

    @IsTest
    static void overdueInvoicesDoNotLowerADirectorDiscount() {
        QG_DiscountPolicy.Decision d = QG_DiscountPolicy.decide(30, credit('OK', 2), tiers());
        Assert.areEqual(DIRECTOR, d.approverUsername, '30% still goes to the director');
    }

    @IsTest
    static void smallDiscountWithNothingOverdueIsAutoApplied() {
        QG_DiscountPolicy.Decision d = decide(5);
        Assert.areEqual(QG_DiscountPolicy.Outcome.AUTO_APPLY, d.outcome, '5% with zero overdue is automatic');
    }

    @IsTest
    static void tiersInTheWrongOrderStillPickTheRightOne() {
        List<QG_Discount_Tier__mdt> reversed = new List<QG_Discount_Tier__mdt>{
            tiers()[2], tiers()[1], tiers()[0]
        };
        QG_DiscountPolicy.Decision low = QG_DiscountPolicy.decide(10, credit('OK', 0), reversed);
        QG_DiscountPolicy.Decision mid = QG_DiscountPolicy.decide(18, credit('OK', 0), reversed);
        Assert.areEqual('Auto', low.tierName, '10% belongs to the auto tier');
        Assert.areEqual('Manager', mid.tierName, '18% belongs to the manager tier');
        Assert.areEqual('Director', reversed[0].DeveloperName, 'The input list must not be re-sorted');
    }

    @IsTest
    static void tiersSharingASortOrderStillNeedApproval() {
        List<QG_Discount_Tier__mdt> duplicated = tiers();
        duplicated.add(tier('Manager_Copy', 20, true, 2, MANAGER));
        QG_DiscountPolicy.Decision d = QG_DiscountPolicy.decide(18, credit('OK', 0), duplicated);
        Assert.areEqual(QG_DiscountPolicy.Outcome.NEEDS_APPROVAL, d.outcome, 'A duplicate order must not auto apply');
        Assert.areEqual(MANAGER, d.approverUsername, '18% still goes to the manager');
    }

    @IsTest
    static void noTierSetUpNeverApproves() {
        for (List<QG_Discount_Tier__mdt> none : new List<List<QG_Discount_Tier__mdt>>{
            null, new List<QG_Discount_Tier__mdt>()
        }) {
            QG_DiscountPolicy.Decision d = QG_DiscountPolicy.decide(5, credit('OK', 0), none);
            Assert.areEqual(QG_DiscountPolicy.Outcome.MISSING_DATA, d.outcome, 'No tiers, no approval');
        }
    }

    @IsTest
    static void overdueWithNoApprovalTierNeverApproves() {
        List<QG_Discount_Tier__mdt> autoOnly = new List<QG_Discount_Tier__mdt>{ tiers()[0] };
        QG_DiscountPolicy.Decision d = QG_DiscountPolicy.decide(5, credit('OK', 1), autoOnly);
        Assert.areEqual(QG_DiscountPolicy.Outcome.MISSING_DATA, d.outcome, 'Overdue must not fall back to auto');
    }
}
