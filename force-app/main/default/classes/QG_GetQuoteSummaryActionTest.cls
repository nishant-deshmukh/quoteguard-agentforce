@IsTest
private class QG_GetQuoteSummaryActionTest {

    @TestSetup
    static void createTestData() {

        QG_TestDataFactory.createUsers();
        QG_TestDataFactory.createPricebookEntry();

        System.runAs(QG_TestDataFactory.getRep()) {
            Quote summaryQuote = QG_TestDataFactory.createQuote('Summary Quote', true);
            QG_TestDataFactory.addLine(summaryQuote.Id, 1000);
        }
    }

    @IsTest
    static void summaryContainsTheKeyFacts() {

        Quote quote = [SELECT Id, QuoteNumber FROM Quote LIMIT 1];

        QG_GetQuoteSummaryAction.Result result = runAs(
            QG_TestDataFactory.getRep(), quote.Id, null
        );

        Assert.isTrue(result.summary.contains(quote.QuoteNumber));
        Assert.isTrue(result.summary.contains('Lines: 1'));
        Assert.areEqual(1, [SELECT COUNT() FROM Agent_Action_Log__c WHERE Outcome__c = 'Success']);
    }

    @IsTest
    static void restrictedUserSeesNothing() {

        Quote quote = [SELECT Id FROM Quote LIMIT 1];

        QG_GetQuoteSummaryAction.Result result = runAs(
            QG_TestDataFactory.getRestrictedUser(), quote.Id, null
        );

        Assert.isTrue(result.summary.contains('don\'t have access'));
        Assert.areEqual(1, [SELECT COUNT() FROM Agent_Action_Log__c WHERE Outcome__c = 'No Access']);
    }

    @IsTest
    static void missingQuoteIsReported() {

        QG_GetQuoteSummaryAction.Result result = runAs(
            QG_TestDataFactory.getRep(), null, null
        );

        Assert.isTrue(result.summary.contains('I need the quote'));
        Assert.areEqual(1, [SELECT COUNT() FROM Agent_Action_Log__c WHERE Outcome__c = 'Missing Data']);
    }

    private static QG_GetQuoteSummaryAction.Result runAs(
        User runningUser, Id quoteId, String quoteNumber
    ) {

        QG_GetQuoteSummaryAction.Request request = new QG_GetQuoteSummaryAction.Request();
        request.quoteId = quoteId;
        request.quoteNumber = quoteNumber;

        QG_GetQuoteSummaryAction.Result result;

        System.runAs(runningUser) {
            result = QG_GetQuoteSummaryAction.getQuoteSummary(
                new List<QG_GetQuoteSummaryAction.Request>{ request }
            )[0];
        }

        return result;
    }
}
