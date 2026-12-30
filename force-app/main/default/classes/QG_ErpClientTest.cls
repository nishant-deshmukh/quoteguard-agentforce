@IsTest
private class QG_ErpClientTest {

    private enum Scenario { OK, OVERDUE, ON_HOLD, SERVER_ERROR, GARBAGE, NOT_AN_OBJECT, NO_STATUS, NO_OVERDUE_COUNT, UNREACHABLE }

    /** One mock, one scenario per test. */
    private class ErpMock implements HttpCalloutMock {
        private Scenario mode;
        ErpMock(Scenario mode) {
            this.mode = mode;
        }

        public HttpResponse respond(HttpRequest req) {
            if (mode == Scenario.UNREACHABLE) {
                throw new CalloutException('Read timed out');
            }
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setStatusCode(200);
            if (mode == Scenario.OK) {
                res.setBody('{"customerId":"ACME","creditStatus":"OK","overdueInvoices":0}');
            } else if (mode == Scenario.OVERDUE) {
                res.setBody('{"customerId":"BOLT","creditStatus":"OK","overdueInvoices":2}');
            } else if (mode == Scenario.ON_HOLD) {
                res.setBody('{"customerId":"HOLD","creditStatus":"ON_HOLD","overdueInvoices":0}');
            } else if (mode == Scenario.SERVER_ERROR) {
                res.setStatusCode(500);
                res.setBody('{"error":"boom"}');
            } else if (mode == Scenario.GARBAGE) {
                res.setBody('<html>not json');
            } else if (mode == Scenario.NOT_AN_OBJECT) {
                res.setBody('[1,2,3]');
            } else if (mode == Scenario.NO_OVERDUE_COUNT) {
                res.setBody('{"customerId":"X","creditStatus":"OK"}');
            } else if (mode == Scenario.NO_STATUS) {
                res.setBody('{"customerId":"X","overdueInvoices":0}');
            }
            return res;
        }
    }

    private static QG_ErpClient.CreditInfo callWith(Scenario chosen) {
        Test.setMock(HttpCalloutMock.class, new ErpMock(chosen));
        Test.startTest();
        QG_ErpClient.CreditInfo info = QG_ErpClient.getCredit('ACME');
        Test.stopTest();
        return info;
    }

    @IsTest
    static void okAnswerIsParsed() {
        QG_ErpClient.CreditInfo info = callWith(Scenario.OK);
        Assert.isTrue(info.ok);
        Assert.areEqual('OK', info.status);
        Assert.areEqual(0, info.overdueInvoices);
        Assert.isNull(info.errorMessage);
    }

    @IsTest
    static void overdueInvoicesAreRead() {
        QG_ErpClient.CreditInfo info = callWith(Scenario.OVERDUE);
        Assert.isTrue(info.ok);
        Assert.areEqual(2, info.overdueInvoices);
    }

    @IsTest
    static void onHoldStatusIsReturnedAsIs() {
        QG_ErpClient.CreditInfo info = callWith(Scenario.ON_HOLD);
        Assert.isTrue(info.ok);
        Assert.areEqual('ON_HOLD', info.status);
    }

    @IsTest
    static void serverErrorGivesNotOkWithStatus() {
        QG_ErpClient.CreditInfo info = callWith(Scenario.SERVER_ERROR);
        Assert.isFalse(info.ok);
        Assert.isTrue(info.errorMessage.contains('500'), info.errorMessage);
        // The real ERP error text must reach the message, not only our own wording.
        Assert.isTrue(info.errorMessage.contains('ERP said: {"error":"boom"}'), info.errorMessage);
    }

    @IsTest
    static void garbageBodyGivesNotOk() {
        QG_ErpClient.CreditInfo info = callWith(Scenario.GARBAGE);
        Assert.isFalse(info.ok);
        Assert.isTrue(info.errorMessage.contains('not valid JSON'), info.errorMessage);
        Assert.isTrue(info.errorMessage.contains('ERP said: <html>not json'), info.errorMessage);
    }

    @IsTest
    static void jsonThatIsNotAnObjectGivesNotOk() {
        QG_ErpClient.CreditInfo info = callWith(Scenario.NOT_AN_OBJECT);
        Assert.isFalse(info.ok);
        Assert.isTrue(info.errorMessage.contains('not a JSON object'), info.errorMessage);
    }

    @IsTest
    static void missingOverdueCountIsLeftNullForThePolicyToHold() {
        QG_ErpClient.CreditInfo info = callWith(Scenario.NO_OVERDUE_COUNT);
        Assert.isTrue(info.ok);
        Assert.isNull(info.overdueInvoices);
    }

    @IsTest
    static void missingCreditStatusGivesNotOk() {
        QG_ErpClient.CreditInfo info = callWith(Scenario.NO_STATUS);
        Assert.isFalse(info.ok);
        Assert.isTrue(info.errorMessage.contains('creditStatus'), info.errorMessage);
    }

    @IsTest
    static void calloutExceptionGivesNotOk() {
        QG_ErpClient.CreditInfo info = callWith(Scenario.UNREACHABLE);
        Assert.isFalse(info.ok);
        Assert.isTrue(info.errorMessage.contains('could not be reached'), info.errorMessage);
    }

    @IsTest
    static void blankIdMakesNoCallout() {
        // No mock is set: a real callout attempt would fail the test.
        QG_ErpClient.CreditInfo info = QG_ErpClient.getCredit('  ');
        Assert.isFalse(info.ok);
        Assert.isTrue(info.errorMessage.contains('No ERP customer ID'), info.errorMessage);
    }
}
