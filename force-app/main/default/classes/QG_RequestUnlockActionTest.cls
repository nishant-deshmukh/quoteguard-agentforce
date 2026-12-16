@IsTest
private class QG_RequestUnlockActionTest {

    @TestSetup
    static void createTestData() {

        QG_TestDataFactory.createUsers();
        QG_TestDataFactory.createPricebookEntry();

        System.runAs(QG_TestDataFactory.getRep()) {
            Quote approvedQuote = QG_TestDataFactory.createQuote('Approved Quote', true);
            QG_TestDataFactory.addLine(approvedQuote.Id, 1000);

            Quote draftQuote = QG_TestDataFactory.createQuote('Draft Quote', true);
            QG_TestDataFactory.addLine(draftQuote.Id, 1000);
        }

        // Approve the first quote through the real process, as the rep's manager.
        Quote approvedQuote = [SELECT Id FROM Quote WHERE Name = 'Approved Quote' LIMIT 1];

        // The real action sets Approver__c before it submits. The test does the same.
        // runAs keeps this Quote update apart from the user setup (mixed DML).
        System.runAs(new User(Id = UserInfo.getUserId())) {
            update new Quote(
                Id = approvedQuote.Id,
                Approver__c = QG_TestDataFactory.getUser(QG_TestDataFactory.MANAGER_USERNAME).Id
            );
        }

        System.runAs(QG_TestDataFactory.getRep()) {
            QuoteLineItem line = [SELECT Id FROM QuoteLineItem WHERE QuoteId = :approvedQuote.Id LIMIT 1];
            line.Discount = 18;
            update line;

            Approval.ProcessSubmitRequest submitRequest = new Approval.ProcessSubmitRequest();
            submitRequest.setObjectId(approvedQuote.Id);
            submitRequest.setSubmitterId(UserInfo.getUserId());
            submitRequest.setProcessDefinitionNameOrId('QG_Quote_Sign_Off');
            Approval.process(submitRequest);
        }

        System.runAs(QG_TestDataFactory.getUser(QG_TestDataFactory.MANAGER_USERNAME)) {
            ProcessInstanceWorkitem workitem = [
                SELECT Id FROM ProcessInstanceWorkitem WHERE ProcessInstance.TargetObjectId = :approvedQuote.Id LIMIT 1
            ];
            Approval.ProcessWorkitemRequest decision = new Approval.ProcessWorkitemRequest();
            decision.setWorkitemId(workitem.Id);
            decision.setAction('Approve');
            Approval.process(decision);
        }
    }

    @IsTest
    static void approvedQuoteCreatesATaskAndAnEmailForDealDesk() {

        Quote quote = [SELECT Id FROM Quote WHERE Name = 'Approved Quote' LIMIT 1];
        QG_RequestUnlockAction.Result result;

        System.runAs(QG_TestDataFactory.getRep()) {
            Test.startTest();
            result = unlock(quote.Id, 'The customer asked for a smaller discount.');
            Integer emailsSent = Limits.getEmailInvocations();
            Test.stopTest();

            Assert.areEqual(1, emailsSent, 'One email goes to Deal Desk.');
        }

        Assert.areEqual('REQUESTED', result.outcome);
        Assert.isTrue(result.message.contains('Deal Desk'));

        List<Task> tasks = [SELECT OwnerId, Description FROM Task WHERE WhatId = :quote.Id];
        Assert.areEqual(1, tasks.size());
        Assert.areEqual(1, [
            SELECT COUNT() FROM PermissionSetAssignment
            WHERE AssigneeId = :tasks[0].OwnerId AND PermissionSet.Name = 'QG_Deal_Desk'
        ], 'The task goes to someone who holds the Deal Desk permission set.');
        Assert.isTrue(tasks[0].Description.contains('smaller discount'), 'The task holds the reason.');
        Assert.isTrue(tasks[0].Description.contains('18'), 'The task holds the current discount.');

        Agent_Action_Log__c logRow = [
            SELECT Outcome__c, Next_Owner__c FROM Agent_Action_Log__c
            WHERE Quote__c = :quote.Id AND Outcome__c = 'Pending Human'
        ];
        Assert.areEqual('Pending Human', logRow.Outcome__c);
        Assert.areEqual(tasks[0].OwnerId, logRow.Next_Owner__c);
    }

    @IsTest
    static void theRepCannotUnlockTheQuoteThroughTheAction() {

        Quote quote = [SELECT Id FROM Quote WHERE Name = 'Approved Quote' LIMIT 1];

        System.runAs(QG_TestDataFactory.getRep()) {
            Test.startTest();
            unlock(quote.Id, 'Please.');
            Test.stopTest();
        }

        Boolean stillLocked = false;

        System.runAs(QG_TestDataFactory.getRep()) {
            try {
                update new Quote(Id = quote.Id, Description = 'lock check');
            } catch (DmlException lockException) {
                stillLocked = lockException.getMessage().contains('locked');
            }
        }

        Assert.isTrue(stillLocked, 'Asking does not unlock anything.');
        Assert.areEqual('Approved', [SELECT Approval_Status__c FROM Quote WHERE Id = :quote.Id].Approval_Status__c);
    }

    @IsTest
    static void quoteThatIsNotApprovedHasNothingToUnlock() {

        Quote quote = [SELECT Id FROM Quote WHERE Name = 'Draft Quote' LIMIT 1];
        QG_RequestUnlockAction.Result result;

        System.runAs(QG_TestDataFactory.getRep()) {
            Test.startTest();
            result = unlock(quote.Id, 'Please.');
            Test.stopTest();
        }

        Assert.areEqual('NOT_APPROVED', result.outcome);
        Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :quote.Id]);
    }

    @IsTest
    static void missingReasonChangesNothing() {

        Quote quote = [SELECT Id FROM Quote WHERE Name = 'Approved Quote' LIMIT 1];
        QG_RequestUnlockAction.Result result;

        System.runAs(QG_TestDataFactory.getRep()) {
            Test.startTest();
            result = unlock(quote.Id, null);
            Test.stopTest();
        }

        Assert.areEqual('MISSING_DATA', result.outcome);
        Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :quote.Id]);
    }

    @IsTest
    static void restrictedUserGetsNoAccess() {

        Quote quote = [SELECT Id FROM Quote WHERE Name = 'Approved Quote' LIMIT 1];
        QG_RequestUnlockAction.Result result;

        System.runAs(QG_TestDataFactory.getRestrictedUser()) {
            Test.startTest();
            result = unlock(quote.Id, 'Please.');
            Test.stopTest();
        }

        Assert.areEqual('NO_ACCESS', result.outcome);
        Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :quote.Id]);
    }

    private static QG_RequestUnlockAction.Result unlock(Id quoteId, String reason) {

        QG_RequestUnlockAction.Request request = new QG_RequestUnlockAction.Request();
        request.quoteId = quoteId;
        request.reason = reason;

        return QG_RequestUnlockAction.requestUnlock(
            new List<QG_RequestUnlockAction.Request>{ request }
        )[0];
    }
}
