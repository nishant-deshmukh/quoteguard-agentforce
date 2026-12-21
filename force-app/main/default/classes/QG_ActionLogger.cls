/**
 * The ONLY writer of Agent_Action_Log__c: what happened, who acted, who
 * approves, who owns the next step. Apex calls log(). Flows call logFromFlow()
 * instead of using Create Records, so every audit row comes from this class.
 *
 * DELIBERATE EXCEPTION TO DESIGN RULE 2 (the agent acts as the user):
 * this insert runs in SYSTEM_MODE. The log must record denied and failed
 * attempts too, and a user who was refused access (or whose action was rolled
 * back) may have no permission to create log rows. The write is a single
 * insert of an audit row, never user data, and nothing in it is read back to
 * the user. Everything else in the actions stays in USER_MODE.
 */
public with sharing class QG_ActionLogger {

    public class LogRequest {
        @InvocableVariable(label='Action' description='The action name, for example Log Approval Decision.' required=true)
        public String action;

        @InvocableVariable(label='Quote ID' required=false)
        public Id quoteId;

        @InvocableVariable(label='Outcome' description='Success, Blocked, Failed, Pending Human, No Access or Missing Data.' required=true)
        public String outcome;

        @InvocableVariable(label='Detail' required=false)
        public String detail;

        @InvocableVariable(label='Approver ID' required=false)
        public Id approverId;

        @InvocableVariable(label='Next Owner ID' required=false)
        public Id nextOwnerId;
    }

    public static void log(
        String action,
        Id quoteId,
        String outcome,
        String detail,
        Id approverId,
        Id nextOwnerId
    ) {

        Agent_Action_Log__c logRow = new Agent_Action_Log__c(
            Action__c = action,
            Quote__c = quoteId,
            Outcome__c = outcome,
            Detail__c = detail,
            Acting_User__c = UserInfo.getUserId(),
            Approver__c = approverId,
            Next_Owner__c = nextOwnerId
        );

        Database.insert(logRow, AccessLevel.SYSTEM_MODE);
    }

    @InvocableMethod(
        label='Write Agent Action Log'
        description='Writes one audit row to Agent_Action_Log__c. Flows call this instead of Create Records.'
    )
    public static void logFromFlow(List<LogRequest> requests) {

        for (LogRequest request : requests) {
            log(
                request.action,
                request.quoteId,
                request.outcome,
                request.detail,
                request.approverId,
                request.nextOwnerId
            );
        }
    }
}
