@IsTest
private class QG_RequestCustomTermsActionTest {

    @TestSetup
    static void createTestData() {

        QG_TestDataFactory.createUsers();
        QG_TestDataFactory.createPricebookEntry();

        Decimal minimumTotal = minimumQuoteTotal();

        System.runAs(QG_TestDataFactory.getRep()) {

            Quote atThreshold = QG_TestDataFactory.createQuote('At Threshold', true);
            QG_TestDataFactory.addLine(atThreshold.Id, minimumTotal);

            Quote aboveThreshold = QG_TestDataFactory.createQuote('Above Threshold', true);
            QG_TestDataFactory.addLine(aboveThreshold.Id, minimumTotal + 1);

            Quote belowThreshold = QG_TestDataFactory.createQuote('Below Threshold', true);
            QG_TestDataFactory.addLine(belowThreshold.Id, minimumTotal - 1);
        }
    }

    @IsTest
    static void totalAtThresholdSetsTheFlag() {

        Quote quote = getQuote('At Threshold');

        QG_RequestCustomTermsAction.Result result = runAsRep(quote.Id, null);

        Assert.areEqual('GRANTED', result.outcome);
        Assert.isTrue(getQuote('At Threshold').Custom_Terms__c);
        assertOneLog(quote.Id, 'Success');
    }

    @IsTest
    static void totalAboveThresholdSetsTheFlag() {

        Quote quote = getQuote('Above Threshold');

        QG_RequestCustomTermsAction.Result result = runAsRep(null, quote.QuoteNumber);

        Assert.areEqual('GRANTED', result.outcome);
        Assert.isTrue(getQuote('Above Threshold').Custom_Terms__c);
    }

    @IsTest
    static void totalBelowThresholdIsRefused() {

        Quote quote = getQuote('Below Threshold');

        QG_RequestCustomTermsAction.Result result = runAsRep(quote.Id, null);

        Assert.areEqual('REFUSED', result.outcome);
        Assert.isTrue(result.message.contains('Deal Desk'));
        Assert.isFalse(getQuote('Below Threshold').Custom_Terms__c);
        assertOneLog(quote.Id, 'Blocked');
    }

    @IsTest
    static void missingQuoteIsReported() {

        QG_RequestCustomTermsAction.Result result = runAsRep(null, null);

        Assert.areEqual('MISSING_DATA', result.outcome);
        assertOneLog(null, 'Missing Data');
    }

    @IsTest
    static void restrictedUserGetsNoAccess() {

        Quote quote = getQuote('At Threshold');
        QG_RequestCustomTermsAction.Result result;

        System.runAs(QG_TestDataFactory.getRestrictedUser()) {
            result = QG_RequestCustomTermsAction.requestCustomTerms(
                new List<QG_RequestCustomTermsAction.Request>{ buildRequest(quote.Id, null) }
            )[0];
        }

        Assert.areEqual('NO_ACCESS', result.outcome);
        Assert.isFalse(getQuote('At Threshold').Custom_Terms__c);
        Assert.areEqual(1, [SELECT COUNT() FROM Agent_Action_Log__c WHERE Outcome__c = 'No Access']);
    }

    // --------------------------------------------------------------- helpers

    private static QG_RequestCustomTermsAction.Result runAsRep(Id quoteId, String quoteNumber) {

        QG_RequestCustomTermsAction.Result result;

        System.runAs(QG_TestDataFactory.getRep()) {
            result = QG_RequestCustomTermsAction.requestCustomTerms(
                new List<QG_RequestCustomTermsAction.Request>{ buildRequest(quoteId, quoteNumber) }
            )[0];
        }

        return result;
    }

    private static QG_RequestCustomTermsAction.Request buildRequest(Id quoteId, String quoteNumber) {
        QG_RequestCustomTermsAction.Request request = new QG_RequestCustomTermsAction.Request();
        request.quoteId = quoteId;
        request.quoteNumber = quoteNumber;
        return request;
    }

    private static Decimal minimumQuoteTotal() {
        return QG_Setting__mdt.getInstance('Default').Custom_Terms_Min_Value__c;
    }

    private static Quote getQuote(String quoteName) {
        return [
            SELECT Id, QuoteNumber, Custom_Terms__c FROM Quote WHERE Name = :quoteName LIMIT 1
        ];
    }

    private static void assertOneLog(Id quoteId, String expectedOutcome) {

        List<Agent_Action_Log__c> logRows = [
            SELECT Outcome__c FROM Agent_Action_Log__c WHERE Quote__c = :quoteId
        ];

        Assert.areEqual(1, logRows.size());
        Assert.areEqual(expectedOutcome, logRows[0].Outcome__c);
    }
}
