/**
 * The agent's Request Unlock action. An approved quote is locked. A rep cannot
 * unlock it and neither can this class: it only asks Deal Desk. It creates a
 * task for a Deal Desk user and emails them the reason and the current
 * discount, then logs the request as Pending Human.
 */
public with sharing class QG_RequestUnlockAction {

    private static final String ACTION_NAME = 'Request Unlock';
    private static final String DEAL_DESK_PERMISSION_SET = 'QG_Deal_Desk';
    private static final String APPROVAL_APPROVED = 'Approved';

    private static final String FAILED_MESSAGE =
        'Something went wrong and no changes were made.';

    public class Request {
        @InvocableVariable(
            label='Quote ID'
            description='The Salesforce record ID of the quote. Optional if the quote number is given.'
            required=false
        )
        public Id quoteId;

        @InvocableVariable(
            label='Quote Number'
            description='The quote number, for example 00000010. Optional if the quote ID is given.'
            required=false
        )
        public String quoteNumber;

        @InvocableVariable(
            label='Reason'
            description='Why the rep needs the approved quote unlocked, in the rep\'s own words.'
            required=true
        )
        public String reason;
    }

    public class Result {
        @InvocableVariable(
            label='Outcome'
            description='One of REQUESTED, NOT_APPROVED, NO_ACCESS, MISSING_DATA or FAILED.'
        )
        public String outcome;

        @InvocableVariable(
            label='Message'
            description='A plain sentence for the rep. Relay it as it is.'
        )
        public String message;
    }

    @InvocableMethod(
        label='Request Unlock'
        description='Asks Deal Desk to unlock an approved quote. It cannot unlock anything itself. Always relay the message it returns.'
    )
    public static List<Result> requestUnlock(List<Request> requests) {

        List<Result> results = new List<Result>();

        for (Request request : requests) {
            results.add(handle(request));
        }

        return results;
    }

    private static Result handle(Request request) {

        Result result = new Result();

        if ((request.quoteId == null && String.isBlank(request.quoteNumber)) || String.isBlank(request.reason)) {
            return finish(
                result, 'MISSING_DATA', 'Missing Data', null, null,
                'I need the quote and the reason for the unlock before I can ask Deal Desk.',
                'Missing the quote or the reason.'
            );
        }

        QG_RequestDiscountAction.QuoteContext quoteContext =
            QG_RequestDiscountAction.getQuoteContext(request.quoteId, request.quoteNumber);

        if (!quoteContext.hasAccess) {
            return finish(
                result, 'NO_ACCESS', 'No Access', null, null,
                'I can\'t find that quote, or you don\'t have access to it.',
                'The quote was not found or is not visible to the user.'
            );
        }

        Quote quote = quoteContext.quote;

        if (quote.Approval_Status__c != APPROVAL_APPROVED) {
            return finish(
                result, 'NOT_APPROVED', 'Blocked', quote.Id, null,
                'Quote ' + quote.QuoteNumber + ' is not approved, so it is not locked. There is nothing to unlock.',
                'Unlock refused: the approval status is ' + quote.Approval_Status__c + '.'
            );
        }

        User dealDeskUser = findDealDeskUser();

        if (dealDeskUser == null) {
            return finish(
                result, 'FAILED', 'Failed', quote.Id, null,
                'I could not find anyone in Deal Desk to ask. Nothing was changed.',
                'No active user has the ' + DEAL_DESK_PERMISSION_SET + ' permission set.'
            );
        }

        Savepoint savepointBeforeChanges = Database.setSavepoint();

        try {
            String summary = 'Quote ' + quote.QuoteNumber + ' is approved at ' + quote.Discount
                + '%. ' + UserInfo.getName() + ' asks to unlock it. Reason: ' + request.reason;

            Database.insert(
                new Task(
                    WhatId = quote.Id,
                    OwnerId = dealDeskUser.Id,
                    Subject = 'Unlock request for quote ' + quote.QuoteNumber,
                    Description = summary,
                    ActivityDate = Date.today().addDays(1)
                ),
                AccessLevel.USER_MODE
            );

            Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
            email.setTargetObjectId(dealDeskUser.Id);
            email.setSaveAsActivity(false);
            email.setSubject('Unlock request for quote ' + quote.QuoteNumber);
            email.setPlainTextBody(summary);
            Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ email });

        } catch (Exception unlockException) {

            Database.rollback(savepointBeforeChanges);

            return finish(
                result, 'FAILED', 'Failed', quote.Id, null,
                FAILED_MESSAGE,
                unlockException.getTypeName() + ': ' + unlockException.getMessage()
            );
        }

        return finish(
            result, 'REQUESTED', 'Pending Human', quote.Id, dealDeskUser.Id,
            'I asked Deal Desk (' + dealDeskUser.Name + ') to unlock quote ' + quote.QuoteNumber
                + '. They have a task and an email with your reason. I can\'t unlock it myself.',
            'Unlock requested from ' + dealDeskUser.Name + '. Reason: ' + request.reason
        );
    }

    /** The first active user who holds the Deal Desk permission set. */
    private static User findDealDeskUser() {

        // Permission set assignments are system data: read only to find who to ask.
        List<PermissionSetAssignment> assignments = [
            SELECT AssigneeId
            FROM PermissionSetAssignment
            WHERE PermissionSet.Name = :DEAL_DESK_PERMISSION_SET
              AND Assignee.IsActive = true
            LIMIT 1
        ];

        if (assignments.isEmpty()) {
            return null;
        }

        List<User> users = [
            SELECT Id, Name
            FROM User
            WHERE Id = :assignments[0].AssigneeId
            WITH USER_MODE
        ];

        return users.isEmpty() ? null : users[0];
    }

    private static Result finish(
        Result result,
        String outcomeCode,
        String logOutcome,
        Id quoteId,
        Id nextOwnerId,
        String message,
        String logDetail
    ) {
        result.outcome = outcomeCode;
        result.message = message;

        QG_ActionLogger.log(ACTION_NAME, quoteId, logOutcome, logDetail, null, nextOwnerId);

        return result;
    }
}
