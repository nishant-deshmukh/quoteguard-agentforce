@IsTest
private class QG_ActionLoggerTest {

    @IsTest
    static void logWritesOneRowWithTheActingUser() {

        QG_ActionLogger.log('Test Action', null, 'Success', 'Detail text', null, null);

        Agent_Action_Log__c logRow = [
            SELECT Action__c, Outcome__c, Detail__c, Acting_User__c FROM Agent_Action_Log__c
        ];
        Assert.areEqual('Test Action', logRow.Action__c);
        Assert.areEqual('Success', logRow.Outcome__c);
        Assert.areEqual(UserInfo.getUserId(), logRow.Acting_User__c);
    }

    @IsTest
    static void flowsCanWriteAnAuditRowThroughTheInvocableMethod() {

        QG_ActionLogger.LogRequest request = new QG_ActionLogger.LogRequest();
        request.action = 'Log Approval Decision';
        request.outcome = 'Blocked';
        request.detail = 'Approver rejected the discount.';
        request.approverId = UserInfo.getUserId();

        QG_ActionLogger.logFromFlow(new List<QG_ActionLogger.LogRequest>{ request });

        Agent_Action_Log__c logRow = [
            SELECT Action__c, Outcome__c, Approver__c FROM Agent_Action_Log__c
        ];
        Assert.areEqual('Log Approval Decision', logRow.Action__c);
        Assert.areEqual('Blocked', logRow.Outcome__c);
        Assert.areEqual(UserInfo.getUserId(), logRow.Approver__c);
    }
}
