/**
 * Writes one Agent_Action_Log__c row per action: what happened, who acted,
 * who approves, who owns the next step.
 *
 * DELIBERATE EXCEPTION TO DESIGN RULE 2 (the agent acts as the user):
 * this insert runs in SYSTEM_MODE. The log must record denied and failed
 * attempts too, and a user who was refused access (or whose action was rolled
 * back) may have no permission to create log rows. The write is a single
 * insert of an audit row, never user data, and nothing in it is read back to
 * the user. Everything else in the actions stays in USER_MODE.
 */
public with sharing class QG_ActionLogger {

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
}
