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

        Quote_Exception__c exceptionRecord = getOnlyException(quote.Id);
        Assert.areEqual('Auto Applied', exceptionRecord.Outcome__c);
        Assert.isTrue(exceptionRecord.Applied__c);
        assertOneLog(quote.Id, 'Success');
    }

    @IsTest
    static void eighteenPercentGoesToTheManager() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 18);

        Assert.areEqual('NEEDS_APPROVAL', result.outcome);
        Assert.isNotNull(result.approverName, 'The message names the approver.');
        Assert.isTrue(result.message.contains(result.approverName));
        assertLinesUnchanged(quote.Id);

        Quote_Exception__c exceptionRecord = getOnlyException(quote.Id);
        Assert.areEqual('Pending Approval', exceptionRecord.Outcome__c);
        Assert.areEqual(tierApproverUsername('Tier_2_Manager'), exceptionRecord.Approver__r.Username);
        assertApprovalSubmitted(exceptionRecord.Id);

        Agent_Action_Log__c logRow = assertOneLog(quote.Id, 'Pending Human');
        Assert.areEqual(exceptionRecord.Approver__c, logRow.Approver__c);
        Assert.areEqual(exceptionRecord.Approver__c, logRow.Next_Owner__c);
    }

    @IsTest
    static void askingTwiceForTheSameDiscountCreatesOnlyOneApproval() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        // The first ask already happened, in its own transaction.
        System.runAs(QG_TestDataFactory.getRep()) {
            insert new Quote_Exception__c(
                Quote__c = quote.Id,
                Requested_Discount__c = 18,
                Outcome__c = 'Pending Approval'
            );
        }

        QG_RequestDiscountAction.Result secondResult = runAsRep(quote.Id, null, 18);

        Assert.areEqual('NEEDS_APPROVAL', secondResult.outcome);
        Assert.isTrue(secondResult.message.contains('already waiting'));
        Assert.areEqual(
            1,
            [SELECT COUNT() FROM Quote_Exception__c WHERE Quote__c = :quote.Id],
            'The second ask must not create another exception.'
        );
        assertLinesUnchanged(quote.Id);
    }

    @IsTest
    static void twentyFivePercentGoesToTheDirector() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 25);

        Assert.areEqual('NEEDS_APPROVAL', result.outcome);
        assertLinesUnchanged(quote.Id);

        Quote_Exception__c exceptionRecord = getOnlyException(quote.Id);
        Assert.areEqual(tierApproverUsername('Tier_3_Director'), exceptionRecord.Approver__r.Username);
        assertApprovalSubmitted(exceptionRecord.Id);
    }

    @IsTest
    static void smallDiscountWithOverdueInvoicesNeedsApproval() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(2));

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 5);

        Assert.areEqual('NEEDS_APPROVAL', result.outcome);
        assertLinesUnchanged(quote.Id);
        Assert.areEqual('Pending Approval', getOnlyException(quote.Id).Outcome__c);
    }

    @IsTest
    static void quoteCanBeFoundByQuoteNumber() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, QG_TestDataFactory.okCustomer(0));

        QG_RequestDiscountAction.Result result = runAsRep(null, quote.QuoteNumber, 10);

        Assert.areEqual('AUTO_APPLY', result.outcome);
    }

    // ------------------------------------------------- blocked and held paths

    @IsTest
    static void creditHoldBlocksTheRequest() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(
            HttpCalloutMock.class,
            new QG_TestDataFactory.ErpMock(200, '{"creditStatus":"ON_HOLD","overdueInvoices":0}')
        );

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 10);

        Assert.areEqual('BLOCKED', result.outcome);
        assertLinesUnchanged(quote.Id);
        Assert.areEqual('Blocked', getOnlyException(quote.Id).Outcome__c);
        assertOneLog(quote.Id, 'Blocked');
    }

    @IsTest
    static void erpServerErrorHoldsTheRequest() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, new QG_TestDataFactory.ErpMock(500, 'error'));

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
        Assert.areEqual('Held', getOnlyException(quote.Id).Outcome__c);
    }

    @IsTest
    static void aFailedSaveRollsEverythingBackAndReportsFailure() {

        Quote quote = getQuote('Clean Quote');
        Test.setMock(HttpCalloutMock.class, new QG_TestDataFactory.OversizedErrorMock());

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 10);

        Assert.areEqual('FAILED', result.outcome);
        Assert.areEqual('Something went wrong and no changes were made.', result.message);
        assertLinesUnchanged(quote.Id);
        Assert.areEqual(0, [SELECT COUNT() FROM Quote_Exception__c]);
        Assert.areEqual('Draft', getQuote('Clean Quote').Status, 'The quote status is untouched.');
        assertOneLog(quote.Id, 'Failed');
    }

    // ------------------------------------------------------- missing data

    @IsTest
    static void missingPercentChangesNothing() {

        Quote quote = getQuote('Clean Quote');

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, null);

        Assert.areEqual('MISSING_DATA', result.outcome);
        assertNothingChanged(quote.Id);
        assertOneLog(null, 'Missing Data');
    }

    @IsTest
    static void missingQuoteChangesNothing() {

        QG_RequestDiscountAction.Result result = runAsRep(null, null, 10);

        Assert.areEqual('MISSING_DATA', result.outcome);
        Assert.areEqual(0, [SELECT COUNT() FROM Quote_Exception__c]);
        assertOneLog(null, 'Missing Data');
    }

    @IsTest
    static void quoteWithoutLinesChangesNothing() {

        Quote quote = getQuote('Empty Quote');

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 10);

        Assert.areEqual('MISSING_DATA', result.outcome);
        Assert.areEqual(0, [SELECT COUNT() FROM Quote_Exception__c]);
        assertOneLog(quote.Id, 'Missing Data');
    }

    @IsTest
    static void accountWithoutErpIdChangesNothing() {

        Quote quote = getQuote('No ERP Quote');

        QG_RequestDiscountAction.Result result = runAsRep(quote.Id, null, 10);

        Assert.areEqual('MISSING_DATA', result.outcome);
        assertLinesUnchanged(quote.Id);
        Assert.areEqual(0, [SELECT COUNT() FROM Quote_Exception__c]);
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
        Assert.areEqual(0, [SELECT COUNT() FROM Quote_Exception__c]);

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
        Assert.areEqual(5, [SELECT COUNT() FROM Quote_Exception__c]);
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
            result = QG_RequestDiscountAction.requestDiscount(
                new List<QG_RequestDiscountAction.Request>{
                    buildRequest(quoteId, quoteNumber, discountPercent)
                }
            )[0];
            Test.stopTest();
        }

        return result;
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
        return [SELECT Id, QuoteNumber, Status FROM Quote WHERE Name = :quoteName LIMIT 1];
    }

    private static List<QuoteLineItem> getLines(Id quoteId) {
        return [SELECT Discount FROM QuoteLineItem WHERE QuoteId = :quoteId];
    }

    private static void assertLinesUnchanged(Id quoteId) {
        for (QuoteLineItem line : getLines(quoteId)) {
            Assert.isTrue(line.Discount == null || line.Discount == 0, 'Lines must not change.');
        }
    }

    private static void assertNothingChanged(Id quoteId) {
        assertLinesUnchanged(quoteId);
        Assert.areEqual(0, [SELECT COUNT() FROM Quote_Exception__c]);
    }

    private static Quote_Exception__c getOnlyException(Id quoteId) {

        List<Quote_Exception__c> exceptions = [
            SELECT Id, Outcome__c, Applied__c, Approver__c, Approver__r.Username,
                   Requested_Discount__c
            FROM Quote_Exception__c
            WHERE Quote__c = :quoteId
        ];

        Assert.areEqual(1, exceptions.size(), 'Exactly one exception record is expected.');
        return exceptions[0];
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

    private static void assertApprovalSubmitted(Id exceptionId) {
        Assert.areEqual(
            1,
            [SELECT COUNT() FROM ProcessInstance WHERE TargetObjectId = :exceptionId],
            'An approval process instance must exist.'
        );
    }

    private static void assertHeld(Id quoteId) {

        Assert.areEqual('Held', getOnlyException(quoteId).Outcome__c);
        Assert.areEqual('Needs Review', getQuote('Clean Quote').Status);

        Quote_Exception__c heldException = getOnlyException(quoteId);
        Assert.areEqual(
            1,
            [SELECT COUNT() FROM Task WHERE WhatId = :heldException.Id],
            'A follow-up task must exist.'
        );
        assertOneLog(quoteId, 'Blocked');
    }

    private static String tierApproverUsername(String tierDeveloperName) {
        return QG_Discount_Tier__mdt.getInstance(tierDeveloperName).Approver_Username__c;
    }
}
