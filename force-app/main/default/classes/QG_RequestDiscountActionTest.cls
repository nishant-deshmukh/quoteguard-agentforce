@IsTest
private class QG_RequestDiscountActionTest {

    @TestSetup
    static void createTestData() {

        QG_TestDataFactory.createUsers();
        QG_TestDataFactory.createPricebookEntry();

        System.runAs(QG_TestDataFactory.getRep()) {

            Quote cleanQuote = QG_TestDataFactory.createQuote('Clean Quote', true);
            QG_TestDataFactory.addLine(cleanQuote.Id, 1000);
            QG_TestDataFactory.addLine(cleanQuote.Id, 2000);

            Quote emptyQuote = QG_TestDataFactory.createQuote('Empty Quote', true);

            Quote noErpIdQuote = QG_TestDataFactory.createQuote('No ERP Quote', false);
            QG_TestDataFactory.addLine(noErpIdQuote.Id, 1000);
        }
    }

    // ---------------------------------------------------------- happy paths

    @IsTest
    static void tenPercentOnCleanCustomerAutoApplies() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 10);

        Assert.areEqual('AUTO_APPLY', result.outcome);
        for (QuoteLineItem line : getLines(quote.Id)) {
            Assert.areEqual(10, line.Discount, 'Every line gets the discount.');
        }
        Assert.areEqual('None', getQuote('Clean Quote').Approval_Status__c);
        assertOneLog(quote.Id, 'Success');
    }

    @IsTest
    static void eighteenPercentGoesToTheRepsManager() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 18);

        Quote reloaded = getQuote('Clean Quote');
        User manager = QG_TestDataFactory.getUser(QG_TestDataFactory.MANAGER_USERNAME);

        Assert.areEqual('NEEDS_APPROVAL', result.outcome);
        Assert.areEqual(manager.Name, result.approverName, 'The rep\'s own manager approves.');
        Assert.isTrue(result.message.contains(result.approverName));
        Assert.areEqual('Pending', reloaded.Approval_Status__c, 'The approval process sets Pending.');
        Assert.areEqual(manager.Id, reloaded.Approver__c);
        Assert.areEqual(1, [SELECT COUNT() FROM ProcessInstance WHERE TargetObjectId = :quote.Id]);

        for (QuoteLineItem line : getLines(quote.Id)) {
            Assert.areEqual(18, line.Discount, 'The discount sits on the lines, locked, until it is decided.');
        }

        Agent_Action_Log__c logRow = assertOneLog(quote.Id, 'Pending Human');
        Assert.areEqual(manager.Id, logRow.Approver__c);
    }

    @IsTest
    static void eachRepsRequestGoesToTheirOwnManager() {

        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        Quote quoteA = getQuote('Clean Quote');
        Quote quoteB;

        System.runAs(QG_TestDataFactory.getRepB()) {
            quoteB = QG_TestDataFactory.createQuote('Rep B Quote', true);
            QG_TestDataFactory.addLine(quoteB.Id, 1000);
        }

        QG_RequestDiscountAction.Result resultA;
        QG_RequestDiscountAction.Result resultB;

        Test.startTest();
        System.runAs(QG_TestDataFactory.getRep()) {
            resultA = call(buildRequest(quoteA.Id, null, 18));
        }
        System.runAs(QG_TestDataFactory.getRepB()) {
            resultB = call(buildRequest(quoteB.Id, null, 18));
        }
        Test.stopTest();

        Assert.areEqual(
            QG_TestDataFactory.getUser(QG_TestDataFactory.MANAGER_USERNAME).Name,
            resultA.approverName
        );
        Assert.areEqual(
            QG_TestDataFactory.getUser(QG_TestDataFactory.MANAGER_B_USERNAME).Name,
            resultB.approverName
        );
        Assert.areNotEqual(resultA.approverName, resultB.approverName);
    }

    @IsTest
    static void twentyFivePercentGoesToTheDirector() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 25);

        Assert.areEqual('NEEDS_APPROVAL', result.outcome, result.message + ' | ' + [
            SELECT Detail__c FROM Agent_Action_Log__c WHERE Outcome__c = 'Failed' LIMIT 1
        ]);

        Quote reloaded = getQuote('Clean Quote');
        Assert.areEqual('Pending', reloaded.Approval_Status__c);
        Assert.areEqual(1, [
            SELECT COUNT() FROM GroupMember
            WHERE Group.DeveloperName = 'QG_Directors' AND UserOrGroupId = :reloaded.Approver__c
        ], 'The approver is a member of the Directors group.');
        Assert.areNotEqual(
            QG_TestDataFactory.getUser(QG_TestDataFactory.MANAGER_USERNAME).Id,
            reloaded.Approver__c,
            'It does not go to the rep\'s manager.'
        );
        Assert.areEqual(2, reloaded.Approval_Level__c, 'Level 2 is the Director step.');
    }

    @IsTest
    static void everyDirectorGetsTheRequestAndTheFirstResponseDecides() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        runAsRep(quote.Id, null, 25);

        Set<Id> directorIds = new Set<Id>();
        for (GroupMember member : [
            SELECT UserOrGroupId FROM GroupMember WHERE Group.DeveloperName = 'QG_Directors'
        ]) {
            directorIds.add(member.UserOrGroupId);
        }

        List<ProcessInstanceWorkitem> workitems = [
            SELECT ActorId FROM ProcessInstanceWorkitem
            WHERE ProcessInstance.TargetObjectId = :quote.Id AND ProcessInstance.Status = 'Pending'
        ];

        Assert.areEqual(directorIds.size(), workitems.size(), 'Each Director gets a work item.');

        for (ProcessInstanceWorkitem workitem : workitems) {
            Assert.isTrue(directorIds.contains(workitem.ActorId), 'Only Directors see a level 2 request.');
        }

        Assert.areEqual(0, [
            SELECT COUNT() FROM ProcessInstanceWorkitem
            WHERE ProcessInstance.TargetObjectId = :quote.Id
              AND ActorId = :QG_TestDataFactory.getUser(QG_TestDataFactory.MANAGER_USERNAME).Id
        ], 'The rep\'s manager does not see a Director request.');

        // One Director approves: the request is finished and the other work items are gone.
        decide(quote.Id, new User(Id = workitems[0].ActorId), 'Approve', 'Fine.');

        Assert.areEqual('Approved', getQuote('Clean Quote').Approval_Status__c);
        Assert.areEqual(0, [
            SELECT COUNT() FROM ProcessInstanceWorkitem
            WHERE ProcessInstance.TargetObjectId = :quote.Id AND ProcessInstance.Status = 'Pending'
        ], 'The first response closes every other work item.');
    }

    @IsTest
    static void managerApprovalAtLevelOneFinishesWithoutTheDirectorStep() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        runAsRep(quote.Id, null, 18);

        Assert.areEqual(1, getQuote('Clean Quote').Approval_Level__c);
        Assert.areEqual(0, [
            SELECT COUNT() FROM ProcessInstanceWorkitem
            WHERE ProcessInstance.TargetObjectId = :quote.Id AND ProcessInstance.Status = 'Pending'
              AND ActorId IN (SELECT UserOrGroupId FROM GroupMember WHERE Group.DeveloperName = 'QG_Directors')
        ], 'Directors do not see a manager level request.');

        decide(quote.Id, QG_TestDataFactory.getUser(QG_TestDataFactory.MANAGER_USERNAME), 'Approve', 'Fine.');

        Assert.areEqual('Approved', getQuote('Clean Quote').Approval_Status__c,
            'The manager decision is final at level 1.');
    }

    @IsTest
    static void smallDiscountWithOverdueInvoicesNeedsApproval() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(2));

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 5);

        Assert.areEqual('NEEDS_APPROVAL', result.outcome);
        Assert.areEqual('Pending', getQuote('Clean Quote').Approval_Status__c);
    }

    @IsTest
    static void quoteDiscountFollowsTheLinesInTheSameTransaction() {

        Quote quote = getQuote('Clean Quote');

        System.runAs(QG_TestDataFactory.getRep()) {
            List<QuoteLineItem> lines = getLines(quote.Id);
            for (QuoteLineItem line : [SELECT Id FROM QuoteLineItem WHERE QuoteId = :quote.Id]) {
                line.Discount = 18;
                update line;
            }
        }

        Assert.areEqual(18, getQuote('Clean Quote').Discount, 'The calculated quote discount is up to date.');
    }

    @IsTest
    static void quoteCanBeFoundByQuoteNumber() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        QG_RequestDiscountAction.Result result = runAsRep(null, quote.QuoteNumber, 10);

        Assert.areEqual('AUTO_APPLY', result.outcome);
    }

    // ------------------------------------------------------ recall and approval

    @IsTest
    static void sevenThenEighteenThenFiveRecallsTheOldRequestAndLeavesOneApproval() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        QG_RequestDiscountAction.Result seven;
        QG_RequestDiscountAction.Result eighteen;
        QG_RequestDiscountAction.Result askAgain;
        QG_RequestDiscountAction.Result five;

        Test.startTest();
        System.runAs(QG_TestDataFactory.getRep()) {
            seven = call(buildRequest(quote.Id, null, 7));
            eighteen = call(buildRequest(quote.Id, null, 18));

            // A new request while the 18% is pending: the agent must ask first.
            askAgain = call(buildRequest(quote.Id, null, 5));

            QG_RequestDiscountAction.Request confirmed = buildRequest(quote.Id, null, 5);
            confirmed.confirmRecall = true;
            five = call(confirmed);
        }
        Test.stopTest();

        Assert.areEqual('AUTO_APPLY', seven.outcome);
        Assert.areEqual('NEEDS_APPROVAL', eighteen.outcome);
        Assert.areEqual('PENDING_EXISTS', askAgain.outcome, 'Without a yes it asks and changes nothing.');
        Assert.areEqual('AUTO_APPLY', five.outcome);
        Assert.isTrue(five.message.contains('recalled'), 'The reply says the old request was recalled.');

        Assert.areEqual('None', getQuote('Clean Quote').Approval_Status__c, 'Recall resets the status.');

        Quote afterRecall = [
            SELECT Approval_Level__c, Approver__c, Director_Approver_2__c FROM Quote WHERE Id = :quote.Id
        ];
        Assert.isNull(afterRecall.Approval_Level__c, 'No approval is open, so no level is left behind.');
        Assert.isNull(afterRecall.Approver__c, 'No approval is open, so no approver is left behind.');
        Assert.isNull(afterRecall.Director_Approver_2__c, 'The Director slots are cleared too.');

        for (QuoteLineItem line : getLines(quote.Id)) {
            Assert.areEqual(5, line.Discount);
        }

        List<ProcessInstance> instances = [SELECT Status FROM ProcessInstance WHERE TargetObjectId = :quote.Id];
        Assert.areEqual(1, instances.size(), 'Only one approval request ever existed.');
        Assert.areEqual('Removed', instances[0].Status, 'It was recalled, not left pending.');

        Agent_Action_Log__c recallLog = [
            SELECT Detail__c, Acting_User__c FROM Agent_Action_Log__c WHERE Action__c = 'Recall Approval'
        ];
        Assert.isTrue(recallLog.Detail__c.contains('18'), 'The log holds the old percent.');
        Assert.isTrue(recallLog.Detail__c.contains('5'), 'The log holds the new percent.');
        Assert.areEqual(QG_TestDataFactory.getRep().Id, recallLog.Acting_User__c);
    }

    @IsTest
    static void aPendingRequestIsNeverRecalledWithoutTheRepsYes() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        QG_RequestDiscountAction.Result pending;
        QG_RequestDiscountAction.Result second;

        Test.startTest();
        System.runAs(QG_TestDataFactory.getRep()) {
            pending = call(buildRequest(quote.Id, null, 18));
            second = call(buildRequest(quote.Id, null, 25));
        }
        Test.stopTest();

        Assert.areEqual('PENDING_EXISTS', second.outcome);
        Assert.areEqual('Pending', getQuote('Clean Quote').Approval_Status__c);
        Assert.areEqual(0, [SELECT COUNT() FROM Agent_Action_Log__c WHERE Action__c = 'Recall Approval']);
    }

    @IsTest
    static void approvedQuoteRefusesANewDiscountAndLeavesTheLinesAlone() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        QG_RequestDiscountAction.Result approvedRequest;
        QG_RequestDiscountAction.Result refused;

        Test.startTest();
        System.runAs(QG_TestDataFactory.getRep()) {
            approvedRequest = call(buildRequest(quote.Id, null, 18));
        }

        decide(quote.Id, QG_TestDataFactory.getUser(QG_TestDataFactory.MANAGER_USERNAME), 'Approve', 'Fine.');

        System.runAs(QG_TestDataFactory.getRep()) {
            refused = call(buildRequest(quote.Id, null, 5));
        }
        Test.stopTest();

        Assert.areEqual('Approved', getQuote('Clean Quote').Approval_Status__c);

        List<Agent_Action_Log__c> decisionRows = decisionLog(quote.Id);
        Assert.areEqual(1, decisionRows.size(), 'The Log Approval Decision flow writes one row.');
        Assert.areEqual('Success', decisionRows[0].Outcome__c);
        Assert.isNotNull(decisionRows[0].Approver__c);
        Assert.areEqual('BLOCKED', refused.outcome);
        Assert.isTrue(refused.message.contains('Deal Desk'));

        for (QuoteLineItem line : getLines(quote.Id)) {
            Assert.areEqual(18, line.Discount, 'The approved discount did not change.');
        }

        Assert.areEqual(1, [
            SELECT COUNT() FROM Agent_Action_Log__c WHERE Quote__c = :quote.Id AND Outcome__c = 'Blocked'
        ], 'One Blocked row for the refusal.');
    }

    @IsTest
    static void approvedQuoteIsLockedAgainstLineChanges() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        Test.startTest();
        System.runAs(QG_TestDataFactory.getRep()) {
            call(buildRequest(quote.Id, null, 18));
        }

        decide(quote.Id, QG_TestDataFactory.getUser(QG_TestDataFactory.MANAGER_USERNAME), 'Approve', 'Fine.');
        Test.stopTest();

        Assert.isTrue(isLockedForRep(quote.Id), 'The quote is locked after approval.');

        Boolean lineEditBlocked = false;

        System.runAs(QG_TestDataFactory.getRep()) {
            List<QuoteLineItem> lines = getLines(quote.Id);
            lines[0].Discount = 1;

            try {
                update lines[0];
            } catch (DmlException lockException) {
                lineEditBlocked = lockException.getMessage().contains('locked');
            }
        }

        Assert.isTrue(lineEditBlocked, 'A rep cannot change a line on a locked quote.');
    }

    @IsTest
    static void rejectedQuoteUnlocksAndTheRepCanSubmitAgain() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        QG_RequestDiscountAction.Result again;

        Map<Id, Decimal> discountBefore = new Map<Id, Decimal>();
        for (QuoteLineItem line : getLines(quote.Id)) {
            discountBefore.put(line.Id, line.Discount);
        }

        Test.startTest();
        System.runAs(QG_TestDataFactory.getRep()) {
            call(buildRequest(quote.Id, null, 18));
        }

        for (QuoteLineItem line : getLines(quote.Id)) {
            Assert.areEqual(18, line.Discount, 'While the request is open the lines show the asked discount.');
        }

        decide(quote.Id, QG_TestDataFactory.getUser(QG_TestDataFactory.MANAGER_USERNAME), 'Reject', 'Too high.');

        Assert.areEqual('Rejected', getQuote('Clean Quote').Approval_Status__c);
        Assert.isFalse(isLockedForRep(quote.Id), 'A rejection unlocks the quote.');

        for (QuoteLineItem line : getLines(quote.Id)) {
            Assert.areEqual(discountBefore.get(line.Id), line.Discount, 'A rejection puts the old discount back.');
        }

        Quote afterReject = [
            SELECT Approval_Level__c, Approver__c, Prior_Line_Discounts__c FROM Quote WHERE Id = :quote.Id
        ];
        Assert.isNull(afterReject.Approval_Level__c, 'No approval is open, so no level is left behind.');
        Assert.isNull(afterReject.Approver__c, 'No approval is open, so no approver is left behind.');
        Assert.isNull(afterReject.Prior_Line_Discounts__c, 'The snapshot is used up.');

        List<Agent_Action_Log__c> decisionRows = decisionLog(quote.Id);
        Assert.areEqual(1, decisionRows.size(), 'The Log Approval Decision flow writes one row.');
        Assert.areEqual('Blocked', decisionRows[0].Outcome__c);
        Assert.isTrue(decisionRows[0].Detail__c.contains('rejected'), decisionRows[0].Detail__c);

        System.runAs(QG_TestDataFactory.getRep()) {
            again = call(buildRequest(quote.Id, null, 16));
        }
        Test.stopTest();

        Assert.areEqual('NEEDS_APPROVAL', again.outcome, 'After a rejection the rep can resubmit.');
        Assert.areEqual('Pending', getQuote('Clean Quote').Approval_Status__c);
    }

    @IsTest
    static void rejectionWithoutACommentIsAllowed() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        Test.startTest();
        System.runAs(QG_TestDataFactory.getRep()) {
            call(buildRequest(quote.Id, null, 18));
        }

        decide(quote.Id, QG_TestDataFactory.getUser(QG_TestDataFactory.MANAGER_USERNAME), 'Reject', null);
        Test.stopTest();

        Assert.areEqual('Rejected', getQuote('Clean Quote').Approval_Status__c, 'The rejection comment is optional.');
        Assert.areEqual(1, decisionLog(quote.Id).size(), 'A rejection without a comment is still logged.');
    }

    // ---------------------------------------------------------- no manager

    @IsTest
    static void repWithoutAManagerFailsAndNothingIsApplied() {

        Quote quote;

        System.runAs(QG_TestDataFactory.getUser(QG_TestDataFactory.NO_MANAGER_REP_USERNAME)) {
            quote = QG_TestDataFactory.createQuote('No Manager Quote', true);
            QG_TestDataFactory.addLine(quote.Id, 1000);
        }

        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        QG_RequestDiscountAction.Result result;

        Test.startTest();
        System.runAs(QG_TestDataFactory.getUser(QG_TestDataFactory.NO_MANAGER_REP_USERNAME)) {
            result = call(buildRequest(quote.Id, null, 18));
        }
        Test.stopTest();

        Assert.areEqual('FAILED', result.outcome);
        Assert.isTrue(result.message.contains('manager'));
        assertLinesUnchanged(quote.Id);
        Assert.areEqual('None', [SELECT Approval_Status__c FROM Quote WHERE Id = :quote.Id].Approval_Status__c);
        Assert.areEqual(1, [
            SELECT COUNT() FROM Agent_Action_Log__c WHERE Quote__c = :quote.Id AND Outcome__c = 'Failed'
        ]);
    }

    // ------------------------------------------------------- credit and ERP

    @IsTest
    static void creditHoldBlocksTheRequest() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, new QG_TestDataFactory.ErpMock(
            200, '{"creditStatus":"ON_HOLD","overdueInvoices":0}'
        ));

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 10);

        Assert.areEqual('BLOCKED', result.outcome);
        assertLinesUnchanged(quote.Id);
        assertOneLog(quote.Id, 'Blocked');
    }

    @IsTest
    static void erpServerErrorHoldsTheRequest() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, new QG_TestDataFactory.ErpMock(500, 'down'));

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 10);

        Assert.areEqual('HELD', result.outcome);
        assertLinesUnchanged(quote.Id);
        assertHeld(quote.Id);
    }

    @IsTest
    static void erpGarbageJsonHoldsTheRequest() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, new QG_TestDataFactory.ErpMock(200, 'not json at all'));

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 10);

        Assert.areEqual('HELD', result.outcome);
        assertLinesUnchanged(quote.Id);
        assertHeld(quote.Id);
    }

    @IsTest
    static void aFailedSaveRollsEverythingBackAndReportsFailure() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, new QG_TestDataFactory.OversizedErrorMock());

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 10);

        Assert.areEqual('FAILED', result.outcome);
        Assert.areEqual('Something went wrong and no changes were made.', result.message);
        assertLinesUnchanged(quote.Id);
        Assert.areEqual('Draft', getQuote('Clean Quote').Status, 'The quote status is untouched.');
        assertOneLog(quote.Id, 'Failed');
    }

    // ------------------------------------------------------- missing data

    @IsTest
    static void missingPercentChangesNothing() {

        Quote quote = getQuote('Clean Quote');

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, null);

        Assert.areEqual('MISSING_DATA', result.outcome);
        assertLinesUnchanged(quote.Id);
        assertOneLog(null, 'Missing Data');
    }

    @IsTest
    static void missingQuoteChangesNothing() {

        QG_RequestDiscountAction.Result result = runAsRep(null, null, 10);

        Assert.areEqual('MISSING_DATA', result.outcome);
        assertOneLog(null, 'Missing Data');
    }

    @IsTest
    static void quoteWithoutLinesChangesNothing() {

        Quote quote = getQuote('Empty Quote');

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 10);

        Assert.areEqual('MISSING_DATA', result.outcome);
        assertOneLog(quote.Id, 'Missing Data');
    }

    @IsTest
    static void accountWithoutErpIdChangesNothing() {

        Quote quote = getQuote('No ERP Quote');

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 10);

        Assert.areEqual('MISSING_DATA', result.outcome);
        assertLinesUnchanged(quote.Id);
        assertOneLog(quote.Id, 'Missing Data');
    }

    // ------------------------------------------------------------- no access

    @IsTest
    static void restrictedUserGetsNoAccessAndNothingChanges() {

        Quote quote = getQuote('Clean Quote');
        QG_RequestDiscountAction.Result result;

        System.runAs(QG_TestDataFactory.getRestrictedUser()) {
            result = QG_RequestDiscountAction.requestDiscount(
                new List<QG_RequestDiscountAction.Request>{ buildRequest(quote.Id, null, 10) }
            )[0];
        }

        Assert.areEqual('NO_ACCESS', result.outcome);
        Assert.areEqual(
            'I can\'t find that quote, or you don\'t have access to it.',
            result.message
        );
        assertLinesUnchanged(quote.Id);

        List<Agent_Action_Log__c> logRows = [SELECT Outcome__c FROM Agent_Action_Log__c];
        Assert.areEqual(1, logRows.size(), 'A denied attempt is still logged.');
        Assert.areEqual('No Access', logRows[0].Outcome__c);
    }

    // ------------------------------------------------------------------ bulk

    @IsTest
    static void bulkRequestsInOneTransactionStayWithinLimits() {

        List<QG_RequestDiscountAction.Request> requests =
            new List<QG_RequestDiscountAction.Request>();

        System.runAs(QG_TestDataFactory.getRep()) {
            for (Integer index = 0; index < 5; index++) {
                Quote bulkQuote = QG_TestDataFactory.createQuote('Bulk Quote ' + index, true);
                QG_TestDataFactory.addLine(bulkQuote.Id, 1000);
                requests.add(buildRequest(bulkQuote.Id, null, 10));
            }
        }

        QG_TestDataFactory.ErpMock erpMock = QG_TestDataFactory.okCustomer(0);
        Test.setMock(HttpCalloutMock.class, erpMock);

        List<QG_RequestDiscountAction.Result> results;

        System.runAs(QG_TestDataFactory.getRep()) {
            Test.startTest();
            results = QG_RequestDiscountAction.requestDiscount(requests);
            Test.stopTest();
        }

        Assert.areEqual(5, results.size());
        for (QG_RequestDiscountAction.Result result : results) {
            Assert.areEqual('AUTO_APPLY', result.outcome);
        }
        Assert.areEqual(5, [SELECT COUNT() FROM Agent_Action_Log__c]);
        Assert.areEqual(1, erpMock.callCount, 'All five quotes belong to the same ERP customer, so the ERP is called once.');
    }

    // --------------------------------------------------------------- helpers

    private static QG_RequestDiscountAction.Result runAsRep(
        Id quoteId, String quoteNumber, Decimal discountPercent
    ) {
        QG_RequestDiscountAction.Result result;

        System.runAs(QG_TestDataFactory.getRep()) {
            Test.startTest();
            result = call(buildRequest(quoteId, quoteNumber, discountPercent));
            Test.stopTest();
        }

        return result;
    }

    private static QG_RequestDiscountAction.Result call(QG_RequestDiscountAction.Request request) {
        return QG_RequestDiscountAction.requestDiscount(
            new List<QG_RequestDiscountAction.Request>{ request }
        )[0];
    }

    /** The approver decides. Run as the person the request went to. */
    private static void decide(Id quoteId, User approver, String action, String comments) {

        System.runAs(approver) {
            ProcessInstanceWorkitem workitem = [
                SELECT Id FROM ProcessInstanceWorkitem
                WHERE ProcessInstance.TargetObjectId = :quoteId
                  AND ProcessInstance.Status = 'Pending'
                  AND ActorId = :approver.Id
                LIMIT 1
            ];

            Approval.ProcessWorkitemRequest decision = new Approval.ProcessWorkitemRequest();
            decision.setWorkitemId(workitem.Id);
            decision.setAction(action);
            decision.setComments(comments);

            Approval.process(decision);
        }
    }

    private static List<Agent_Action_Log__c> decisionLog(Id quoteId) {
        return [
            SELECT Outcome__c, Detail__c, Approver__c
            FROM Agent_Action_Log__c
            WHERE Quote__c = :quoteId AND Action__c = 'Log Approval Decision'
        ];
    }

    /** A rep editing a locked quote gets an error. This is how the lock is proven without the Apex lock API. */
    private static Boolean isLockedForRep(Id quoteId) {

        Boolean locked = false;

        System.runAs(QG_TestDataFactory.getRep()) {
            try {
                update new Quote(Id = quoteId, Description = 'lock check');
            } catch (DmlException lockException) {
                locked = lockException.getMessage().contains('locked');
            }
        }

        return locked;
    }

    private static QG_RequestDiscountAction.Request buildRequest(
        Id quoteId, String quoteNumber, Decimal discountPercent
    ) {
        QG_RequestDiscountAction.Request request = new QG_RequestDiscountAction.Request();
        request.quoteId = quoteId;
        request.quoteNumber = quoteNumber;
        request.discountPercent = discountPercent;
        return request;
    }

    private static Quote getQuote(String quoteName) {
        return [
            SELECT Id, QuoteNumber, Status, Discount, Approval_Status__c, Approver__c, Approval_Level__c
            FROM Quote WHERE Name = :quoteName LIMIT 1
        ];
    }

    private static List<QuoteLineItem> getLines(Id quoteId) {
        return [SELECT Discount FROM QuoteLineItem WHERE QuoteId = :quoteId];
    }

    private static void assertLinesUnchanged(Id quoteId) {
        for (QuoteLineItem line : getLines(quoteId)) {
            Assert.isTrue(line.Discount == null || line.Discount == 0, 'Lines must not change.');
        }
    }

    private static Agent_Action_Log__c assertOneLog(Id quoteId, String expectedOutcome) {

        List<Agent_Action_Log__c> logRows = [
            SELECT Outcome__c, Approver__c, Next_Owner__c, Acting_User__c
            FROM Agent_Action_Log__c
            WHERE Quote__c = :quoteId
        ];

        Assert.areEqual(1, logRows.size(), 'Exactly one log row is expected.');
        Assert.areEqual(expectedOutcome, logRows[0].Outcome__c);
        Assert.areEqual(QG_TestDataFactory.getRep().Id, logRows[0].Acting_User__c);

        return logRows[0];
    }

    private static void assertHeld(Id quoteId) {

        Assert.areEqual('Needs Review', getQuote('Clean Quote').Status);
        Assert.areEqual(
            1,
            [SELECT COUNT() FROM Task WHERE WhatId = :quoteId],
            'A follow-up task must exist on the quote.'
        );
        assertOneLog(quoteId, 'Blocked');
    }
}
