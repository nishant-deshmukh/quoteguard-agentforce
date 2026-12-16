/**
 * The agent's Request Discount action. The agent talks, Apex decides: every
 * threshold comes from Custom Metadata through QG_DiscountPolicy, never from
 * the prompt.
 *
 * The work runs in two phases so a list of requests in one transaction is safe:
 *   Phase 1 (buildPlan):   validate, read the quote, call the ERP, decide. No DML.
 *   Phase 2 (applyPlan):   act on each decision and log it, one savepoint per request.
 * All callouts must happen before the first DML, or Salesforce throws
 * "uncommitted work pending". Splitting the phases is what guarantees that.
 */
public with sharing class QG_RequestDiscountAction {

    // Action name written to the audit log.
    private static final String ACTION_NAME = 'Request Discount';
    private static final String APPROVAL_PROCESS_NAME = 'QG_Quote_Approval';
    private static final String DIRECTOR_GROUP_NAME = 'QG_Directors';

    // Quote.Approval_Status__c values.
    private static final String APPROVAL_PENDING = 'Pending';
    private static final String APPROVAL_APPROVED = 'Approved';

    // Outcome codes returned to the agent.
    private static final String RESULT_AUTO_APPLY = 'AUTO_APPLY';
    private static final String RESULT_NEEDS_APPROVAL = 'NEEDS_APPROVAL';
    private static final String RESULT_BLOCKED = 'BLOCKED';
    private static final String RESULT_HELD = 'HELD';
    private static final String RESULT_MISSING_DATA = 'MISSING_DATA';
    private static final String RESULT_NO_ACCESS = 'NO_ACCESS';
    private static final String RESULT_PENDING_EXISTS = 'PENDING_EXISTS';
    private static final String RESULT_FAILED = 'FAILED';

    // Agent_Action_Log__c.Outcome__c picklist values.
    private static final String LOG_SUCCESS = 'Success';
    private static final String LOG_PENDING_HUMAN = 'Pending Human';
    private static final String LOG_BLOCKED = 'Blocked';
    private static final String LOG_FAILED = 'Failed';
    private static final String LOG_NO_ACCESS = 'No Access';
    private static final String LOG_MISSING_DATA = 'Missing Data';
    private static final String RECALL_ACTION_NAME = 'Recall Approval';

    private static final String QUOTE_STATUS_NEEDS_REVIEW = 'Needs Review';

    private static final String NO_ACCESS_MESSAGE =
        'I can\'t find that quote, or you don\'t have access to it.';
    private static final String FAILED_MESSAGE =
        'Something went wrong and no changes were made.';

    // One ERP answer per customer for the whole transaction. A callout after DML is not allowed,
    // so a second request in the same transaction must reuse the first answer.
    private static Map<String, QG_ErpClient.CreditInfo> creditByErpCustomerId =
        new Map<String, QG_ErpClient.CreditInfo>();

    public class Request {
        @InvocableVariable(
            label='Quote ID'
            description='The Salesforce record ID of the quote. Optional if the quote number is given.'
            required=false
        )
        public Id quoteId;

        @InvocableVariable(
            label='Quote Number'
            description='The quote number, for example 00000012. Optional if the quote ID is given.'
            required=false
        )
        public String quoteNumber;

        @InvocableVariable(
            label='Discount Percent'
            description='The discount the rep asks for, as a plain number between 0 and 100. For 15 percent send 15.'
            required=true
        )
        public Decimal discountPercent;

        @InvocableVariable(
            label='Reason'
            description='Why the rep needs this discount, in the rep\'s own words. It is sent to the approver. Optional.'
            required=false
        )
        public String reason;

        @InvocableVariable(
            label='Confirm Recall'
            description='Send true only after the rep said yes to recalling their pending approval request. Never send true on the first ask.'
            required=false
        )
        public Boolean confirmRecall;
    }

    public class Result {
        @InvocableVariable(
            label='Outcome'
            description='One of AUTO_APPLY, NEEDS_APPROVAL, PENDING_EXISTS, BLOCKED, HELD, MISSING_DATA, NO_ACCESS or FAILED. PENDING_EXISTS means ask the rep whether to recall the pending request.'
        )
        public String outcome;

        @InvocableVariable(
            label='Message'
            description='A plain sentence for the rep. Relay it as it is. Do not change numbers or names in it.'
        )
        public String message;

        @InvocableVariable(
            label='Approver Name'
            description='The name of the person who must approve. Only filled when the outcome is NEEDS_APPROVAL.'
        )
        public String approverName;
    }

    /** What the actions need to know about a quote. hasAccess = false covers both "not found" and "not allowed". */
    public class QuoteContext {
        public Boolean hasAccess = false;
        public Quote quote;
        public List<QuoteLineItem> lines = new List<QuoteLineItem>();
        public String accountName;
        public String erpCustomerId;
    }

    /** Who a request goes to: the id for the lookup, the name for the reply. */
    private class Approver {
        Id id;
        String name;

        // Level 2 only: every Director who can decide. The first one is also id/name.
        List<Id> allIds = new List<Id>();

        Approver(Id id, String name) {
            this.id = id;
            this.name = name;
            this.allIds.add(id);
        }
    }

    /** Everything learned about one request before any DML happens. */
    private class RequestPlan {
        Request request;
        Result result = new Result();
        QuoteContext quoteContext;
        QG_DiscountPolicy.Decision policyDecision;
        QG_ErpClient.CreditInfo creditInfo;
        Approver approverUser;
        Approver managerUser;

        // Set when the rep said yes to recalling a pending request on this quote.
        Id recallWorkitemId;
        Decimal previousPercent;
        String recallDetail;

        // True when phase 1 already knows the final answer; phase 2 then only logs it.
        Boolean isFinished = false;
        String logOutcome;
        String logDetail;
    }

    @InvocableMethod(
        label='Request Discount'
        description='Requests a discount on a quote. Checks the quote approval state and the customer credit, then applies the discount, sends it to the rep\'s manager or the Director for approval, blocks it or holds it. Always relay the message it returns.'
    )
    public static List<Result> requestDiscount(List<Request> requests) {

        List<QG_Discount_Tier__mdt> sortedTiers = loadSortedTiers();

        List<RequestPlan> requestPlans = new List<RequestPlan>();

        for (Request request : requests) {
            requestPlans.add(
                buildPlan(request, sortedTiers)
            );
        }

        List<Result> results = new List<Result>();

        for (RequestPlan requestPlan : requestPlans) {

            if (!requestPlan.isFinished) {
                applyPlan(requestPlan);
            }

            writeActionLog(requestPlan);
            results.add(requestPlan.result);
        }

        return results;
    }

    // ------------------------------------------------------------------
    // Phase 1: read, call the ERP, decide. No DML in this phase.
    // ------------------------------------------------------------------

    private static RequestPlan buildPlan(
        Request request,
        List<QG_Discount_Tier__mdt> sortedTiers
    ) {

        RequestPlan requestPlan = new RequestPlan();
        requestPlan.request = request;

        // Step 1: validate the input.
        List<String> missingInputs = new List<String>();

        if (request.quoteId == null && String.isBlank(request.quoteNumber)) {
            missingInputs.add('the quote (an ID or a quote number)');
        }

        if (request.discountPercent == null) {
            missingInputs.add('the discount percent');
        }

        if (!missingInputs.isEmpty()) {
            return finishWithoutChanges(
                requestPlan,
                RESULT_MISSING_DATA,
                LOG_MISSING_DATA,
                'I need ' + String.join(missingInputs, ' and ') + ' before I can do that.',
                'Missing: ' + String.join(missingInputs, ', ')
            );
        }

        // Step 2: read the quote as the running user.
        requestPlan.quoteContext = getQuoteContext(
            request.quoteId,
            request.quoteNumber
        );

        if (!requestPlan.quoteContext.hasAccess) {
            return finishWithoutChanges(
                requestPlan,
                RESULT_NO_ACCESS,
                LOG_NO_ACCESS,
                NO_ACCESS_MESSAGE,
                'The quote was not found or is not visible to the user.'
            );
        }

        // Step 3: the approval state comes before anything else.
        Quote quote = requestPlan.quoteContext.quote;

        if (quote.Approval_Status__c == APPROVAL_APPROVED) {
            return finishWithoutChanges(
                requestPlan,
                RESULT_BLOCKED,
                LOG_BLOCKED,
                'Quote ' + quote.QuoteNumber + ' is already approved at ' + quote.Discount
                    + '%, and an approved discount is locked. Ask Deal Desk to unlock it if it has to change. '
                    + 'I can raise an unlock request for you.',
                'Refused: the quote is already approved at ' + quote.Discount + '%. Asked for '
                    + request.discountPercent + '%.'
            );
        }

        if (quote.Approval_Status__c == APPROVAL_PENDING) {

            List<ProcessInstanceWorkitem> pendingWorkitems = findPendingWorkitems(quote.Id);

            if (pendingWorkitems.isEmpty()) {
                return finishWithoutChanges(
                    requestPlan,
                    RESULT_FAILED,
                    LOG_FAILED,
                    FAILED_MESSAGE,
                    'The quote says Pending but no open approval request was found.'
                );
            }

            if (request.confirmRecall != true) {
                return finishWithoutChanges(
                    requestPlan,
                    RESULT_PENDING_EXISTS,
                    LOG_PENDING_HUMAN,
                    'Quote ' + quote.QuoteNumber + ' already has a ' + quote.Discount
                        + '% discount waiting for approval. Do you want me to recall it and send the new '
                        + request.discountPercent + '% request instead? Nothing has changed yet.',
                    'A ' + quote.Discount + '% request is pending. Asked for ' + request.discountPercent
                        + '%. Waiting for the rep to confirm the recall.'
                );
            }

            requestPlan.recallWorkitemId = pendingWorkitems[0].Id;
            requestPlan.previousPercent = quote.Discount;
        }

        // Step 4: the data the decision needs.
        if (requestPlan.quoteContext.lines.isEmpty()) {
            return finishWithoutChanges(
                requestPlan,
                RESULT_MISSING_DATA,
                LOG_MISSING_DATA,
                'Quote ' + quote.QuoteNumber
                    + ' has no line items, so there is nothing to discount.',
                'The quote has no lines.'
            );
        }

        if (String.isBlank(requestPlan.quoteContext.erpCustomerId)) {
            return finishWithoutChanges(
                requestPlan,
                RESULT_MISSING_DATA,
                LOG_MISSING_DATA,
                'The account on this quote has no ERP customer ID, so I can\'t check its credit.',
                'The account has no ERP customer ID.'
            );
        }

        // Step 5: the callout comes first. One call per customer.
        String erpCustomerId = requestPlan.quoteContext.erpCustomerId;

        if (!creditByErpCustomerId.containsKey(erpCustomerId)) {
            creditByErpCustomerId.put(erpCustomerId, QG_ErpClient.getCredit(erpCustomerId));
        }

        requestPlan.creditInfo = creditByErpCustomerId.get(erpCustomerId);

        // Step 6: the policy decides, using the tiers from Custom Metadata.
        requestPlan.policyDecision = QG_DiscountPolicy.decide(
            request.discountPercent,
            requestPlan.creditInfo,
            sortedTiers
        );

        QG_DiscountPolicy.Outcome policyOutcome = requestPlan.policyDecision.outcome;

        if (policyOutcome == QG_DiscountPolicy.Outcome.MISSING_DATA) {
            return finishWithoutChanges(
                requestPlan,
                RESULT_MISSING_DATA,
                LOG_MISSING_DATA,
                'I can\'t decide this one. ' + requestPlan.policyDecision.reason,
                requestPlan.policyDecision.reason
            );
        }

        if (policyOutcome == QG_DiscountPolicy.Outcome.NEEDS_APPROVAL) {

            // Level 1 is the rep's manager. Any higher level is the Director.
            if (requestPlan.policyDecision.approvalLevel <= 1) {

                requestPlan.approverUser = findManager();

                if (requestPlan.approverUser == null) {
                    return finishWithoutChanges(
                        requestPlan,
                        RESULT_FAILED,
                        LOG_FAILED,
                        'I can\'t send this for approval because you have no active manager set in Salesforce. '
                            + 'Nothing was changed. Ask your admin to set your manager.',
                        'The rep has no active manager, so the request has nobody to go to.'
                    );
                }

            } else {

                requestPlan.approverUser = findDirector();

                if (requestPlan.approverUser == null) {
                    return finishWithoutChanges(
                        requestPlan,
                        RESULT_FAILED,
                        LOG_FAILED,
                        'This discount needs the Director, but nobody is set up as Director. Nothing was changed.',
                        'The ' + DIRECTOR_GROUP_NAME + ' group has no active member.'
                    );
                }
            }
        }

        if (policyOutcome == QG_DiscountPolicy.Outcome.HELD) {
            requestPlan.managerUser = findManager();
        }

        return requestPlan;
    }

    // ------------------------------------------------------------------
    // Phase 2: act on the decision. Everything here is one unit of work.
    // ------------------------------------------------------------------

    private static void applyPlan(RequestPlan requestPlan) {

        Decimal requestedDiscountPercent = requestPlan.request.discountPercent;
        Quote quote = requestPlan.quoteContext.quote;
        QG_DiscountPolicy.Decision policyDecision = requestPlan.policyDecision;

        Savepoint savepointBeforeChanges = Database.setSavepoint();

        try {
            if (requestPlan.recallWorkitemId != null) {
                recallPendingRequest(requestPlan, quote, requestedDiscountPercent);
            }

            if (policyDecision.outcome == QG_DiscountPolicy.Outcome.AUTO_APPLY) {
                applyAutoDiscount(requestPlan, quote, requestedDiscountPercent);

            } else if (policyDecision.outcome == QG_DiscountPolicy.Outcome.NEEDS_APPROVAL) {
                submitForApproval(requestPlan, quote, requestedDiscountPercent);

            } else if (policyDecision.outcome == QG_DiscountPolicy.Outcome.BLOCKED) {
                recordBlockedRequest(requestPlan, requestedDiscountPercent);

            } else {
                holdForReview(requestPlan, quote);
            }

        } catch (Exception actionException) {

            Database.rollback(savepointBeforeChanges);

            requestPlan.result.approverName = null;
            requestPlan.recallDetail = null;

            recordResult(
                requestPlan,
                RESULT_FAILED,
                LOG_FAILED,
                FAILED_MESSAGE,
                actionException.getTypeName() + ': ' + actionException.getMessage()
            );
        }
    }

    /** The rep said yes: pull the old request back. The process unlocks the quote and resets the status. */
    private static void recallPendingRequest(
        RequestPlan requestPlan,
        Quote quote,
        Decimal requestedDiscountPercent
    ) {

        Approval.ProcessWorkitemRequest recallRequest = new Approval.ProcessWorkitemRequest();
        recallRequest.setWorkitemId(requestPlan.recallWorkitemId);
        recallRequest.setAction('Removed');
        recallRequest.setComments('Recalled through the agent. The rep asked for '
            + requestedDiscountPercent + '% instead.');

        Approval.ProcessResult recallResult = Approval.process(recallRequest);

        if (!recallResult.isSuccess()) {
            throw new QG_ActionException('The pending approval request could not be recalled.');
        }

        // The old request wrote its discount onto the lines. Put the lines back first, so a
        // new request that ends in a block or a hold leaves the quote as it was before.
        QG_RestoreLineDiscounts.restore(new List<Id>{ quote.Id });

        // The lines held in memory still show the old request. Read them again, so the
        // snapshot of a new request records the restored discounts and not the recalled ones.
        Map<Id, QuoteLineItem> restoredLines = new Map<Id, QuoteLineItem>([
            SELECT Id, Discount FROM QuoteLineItem WHERE QuoteId = :quote.Id WITH USER_MODE
        ]);

        for (QuoteLineItem quoteLine : requestPlan.quoteContext.lines) {
            if (restoredLines.containsKey(quoteLine.Id)) {
                quoteLine.Discount = restoredLines.get(quoteLine.Id).Discount;
            }
        }

        requestPlan.recallDetail = 'Recalled the pending ' + requestPlan.previousPercent
            + '% request on quote ' + quote.QuoteNumber + '. New request: '
            + requestedDiscountPercent + '%. By ' + UserInfo.getName() + ' at '
            + System.now().formatGmt('yyyy-MM-dd HH:mm:ss') + ' UTC.';
    }

    private static void applyAutoDiscount(
        RequestPlan requestPlan,
        Quote quote,
        Decimal requestedDiscountPercent
    ) {

        setLineDiscounts(requestPlan, requestedDiscountPercent);

        // An earlier request (recalled or rejected) may have left a level and approvers behind.
        // This quote needs no approval now, so the routing fields are cleared.
        if (quote.Approval_Level__c != null) {
            // DELIBERATE SYSTEM MODE: reps have read-only access to the routing fields.
            Database.update(
                new Quote(
                    Id = quote.Id,
                    Approval_Level__c = null,
                    Approver__c = null,
                    Director_Approver_2__c = null,
                    Director_Approver_3__c = null,
                    Director_Approver_4__c = null,
                    Director_Approver_5__c = null
                ),
                AccessLevel.SYSTEM_MODE
            );
        }

        recordResult(
            requestPlan,
            RESULT_AUTO_APPLY,
            LOG_SUCCESS,
            'Done. ' + recallNote(requestPlan) + 'I applied a ' + requestedDiscountPercent
                + '% discount to all ' + requestPlan.quoteContext.lines.size()
                + ' lines on quote ' + quote.QuoteNumber + '.',
            'Auto applied ' + requestedDiscountPercent + '%. '
                + requestPlan.policyDecision.reason
        );
    }

    /** Each line's discount as it is now, so a rejection or recall can put it back. */
    private static String snapshotLineDiscounts(RequestPlan requestPlan) {

        Map<Id, Decimal> discountByLine = new Map<Id, Decimal>();

        for (QuoteLineItem quoteLine : requestPlan.quoteContext.lines) {
            discountByLine.put(quoteLine.Id, quoteLine.Discount);
        }

        return JSON.serialize(discountByLine);
    }

    private static Quote routingFields(Id quoteId, RequestPlan requestPlan, String lineSnapshot) {

        List<Id> approverIds = requestPlan.approverUser.allIds;
        Boolean isDirectorLevel = requestPlan.policyDecision.approvalLevel > 1;

        return new Quote(
            Id = quoteId,
            Prior_Line_Discounts__c = lineSnapshot,
            Approval_Level__c = isDirectorLevel ? 2 : 1,
            Approver__c = approverIds[0],
            Director_Approver_2__c = directorSlot(approverIds, 1, isDirectorLevel),
            Director_Approver_3__c = directorSlot(approverIds, 2, isDirectorLevel),
            Director_Approver_4__c = directorSlot(approverIds, 3, isDirectorLevel),
            Director_Approver_5__c = directorSlot(approverIds, 4, isDirectorLevel)
        );
    }

    /**
     * The approval step needs every Director field filled, so a slot with no Director of its
     * own repeats the first Director. Salesforce treats a repeated user as one approver.
     * At level 1 the Director step is skipped, so the slots are cleared.
     */
    private static Id directorSlot(List<Id> approverIds, Integer index, Boolean isDirectorLevel) {

        if (!isDirectorLevel) {
            return null;
        }

        return approverIds.size() > index ? approverIds[index] : approverIds[0];
    }

    private static void submitForApproval(
        RequestPlan requestPlan,
        Quote quote,
        Decimal requestedDiscountPercent
    ) {

        // The discount goes on the lines first: the approval process reads the quote
        // discount, and the lock that follows keeps it from being changed by hand.
        String lineSnapshot = snapshotLineDiscounts(requestPlan);

        setLineDiscounts(requestPlan, requestedDiscountPercent);

        // DELIBERATE SYSTEM MODE: reps have read-only access to the routing fields so they
        // cannot pick their own approver. This one write records the level and who it went to,
        // plus the line discounts from before, so a rejection or recall can put them back.
        // Level 1 goes to Approver__c (the manager). Level 2 goes to every Director listed
        // in Approver__c and the Director Approver 2 to 5 fields; the first response decides.
        Database.update(
            routingFields(quote.Id, requestPlan, lineSnapshot),
            AccessLevel.SYSTEM_MODE
        );

        Approval.ProcessSubmitRequest approvalSubmitRequest = new Approval.ProcessSubmitRequest();
        approvalSubmitRequest.setObjectId(quote.Id);
        approvalSubmitRequest.setSubmitterId(UserInfo.getUserId());
        approvalSubmitRequest.setProcessDefinitionNameOrId(APPROVAL_PROCESS_NAME);
        approvalSubmitRequest.setComments(
            String.isNotBlank(requestPlan.request.reason)
                ? requestPlan.request.reason
                : 'Requested through the agent: ' + requestedDiscountPercent
                    + '% on quote ' + quote.QuoteNumber
        );

        Approval.ProcessResult approvalSubmitResult = Approval.process(approvalSubmitRequest);

        if (!approvalSubmitResult.isSuccess()) {
            throw new QG_ActionException('The approval request could not be submitted.');
        }

        requestPlan.result.approverName = requestPlan.approverUser.name;

        recordResult(
            requestPlan,
            RESULT_NEEDS_APPROVAL,
            LOG_PENDING_HUMAN,
            recallNote(requestPlan) + 'A ' + requestedDiscountPercent
                + '% discount needs approval. I sent it to ' + requestPlan.approverUser.name
                + '. The quote is locked until they decide.',
            'Sent for approval to ' + requestPlan.approverUser.name + '. '
                + requestPlan.policyDecision.reason
        );
    }

    private static void recordBlockedRequest(
        RequestPlan requestPlan,
        Decimal requestedDiscountPercent
    ) {

        recordResult(
            requestPlan,
            RESULT_BLOCKED,
            LOG_BLOCKED,
            recallNote(requestPlan) + 'I can\'t apply this discount. '
                + requestPlan.policyDecision.reason + ' Nothing was changed.',
            'Blocked. ' + requestPlan.policyDecision.reason + ' Asked for '
                + requestedDiscountPercent + '%.'
        );
    }

    /** The ERP gave no usable answer. A failure never approves: hold the request. */
    private static void holdForReview(RequestPlan requestPlan, Quote quote) {

        Database.update(
            new Quote(Id = quote.Id, Status = QUOTE_STATUS_NEEDS_REVIEW),
            AccessLevel.USER_MODE
        );

        Id taskOwnerId = requestPlan.managerUser != null
            ? requestPlan.managerUser.id
            : UserInfo.getUserId();

        Task followUpTask = new Task(
            WhatId = quote.Id,
            OwnerId = taskOwnerId,
            Subject = 'Review held discount request on quote ' + quote.QuoteNumber,
            Description = 'The ERP credit check failed: ' + requestPlan.creditInfo.errorMessage,
            ActivityDate = Date.today().addDays(1)
        );

        Database.insert(followUpTask, AccessLevel.USER_MODE);

        recordResult(
            requestPlan,
            RESULT_HELD,
            LOG_BLOCKED,
            recallNote(requestPlan) + 'I couldn\'t check this customer\'s credit, so I\'ve held the request. '
                + 'The quote is marked Needs Review and your manager has a task. '
                + 'No discount was applied.',
            'Held. ' + requestPlan.creditInfo.errorMessage
        );
    }

    // ------------------------------------------------------------------
    // Small helpers
    // ------------------------------------------------------------------

    private static void setLineDiscounts(RequestPlan requestPlan, Decimal requestedDiscountPercent) {

        for (QuoteLineItem quoteLine : requestPlan.quoteContext.lines) {
            quoteLine.Discount = requestedDiscountPercent;
        }

        Database.update(requestPlan.quoteContext.lines, AccessLevel.USER_MODE);
    }

    private static String recallNote(RequestPlan requestPlan) {

        return requestPlan.recallDetail == null
            ? ''
            : 'I recalled your pending ' + requestPlan.previousPercent + '% request. ';
    }

    private static RequestPlan finishWithoutChanges(
        RequestPlan requestPlan,
        String resultCode,
        String logOutcome,
        String message,
        String logDetail
    ) {
        requestPlan.isFinished = true;
        recordResult(requestPlan, resultCode, logOutcome, message, logDetail);
        return requestPlan;
    }

    private static void recordResult(
        RequestPlan requestPlan,
        String resultCode,
        String logOutcome,
        String message,
        String logDetail
    ) {
        requestPlan.result.outcome = resultCode;
        requestPlan.result.message = message;
        requestPlan.logOutcome = logOutcome;
        requestPlan.logDetail = logDetail;
    }

    private static void writeActionLog(RequestPlan requestPlan) {

        Id quoteId = requestPlan.quoteContext != null && requestPlan.quoteContext.hasAccess
            ? requestPlan.quoteContext.quote.Id
            : null;

        Boolean isWaitingForApproval = requestPlan.result.outcome == RESULT_NEEDS_APPROVAL;
        Id approverId = isWaitingForApproval ? requestPlan.approverUser.id : null;

        if (requestPlan.recallDetail != null) {
            QG_ActionLogger.log(
                RECALL_ACTION_NAME,
                quoteId,
                LOG_SUCCESS,
                requestPlan.recallDetail,
                null,
                null
            );
        }

        // The approver also owns the next step, so both columns get the same user.
        QG_ActionLogger.log(
            ACTION_NAME,
            quoteId,
            requestPlan.logOutcome,
            requestPlan.logDetail,
            approverId,
            approverId
        );
    }

    private static List<ProcessInstanceWorkitem> findPendingWorkitems(Id quoteId) {

        // Approval records are system objects without user-mode support: they are read here
        // only to find the rep's own open request on a quote the rep can already see.
        return [
            SELECT Id
            FROM ProcessInstanceWorkitem
            WHERE ProcessInstance.TargetObjectId = :quoteId
              AND ProcessInstance.Status = 'Pending'
            LIMIT 1
        ];
    }

    /** The running user's manager, if there is one and they are active. */
    private static Approver findManager() {

        List<User> managerRows = [
            SELECT Manager.Id, Manager.Name, Manager.IsActive
            FROM User
            WHERE Id = :UserInfo.getUserId()
            WITH USER_MODE
        ];

        if (managerRows.isEmpty() || managerRows[0].Manager == null || managerRows[0].Manager.IsActive != true) {
            return null;
        }

        return new Approver(managerRows[0].Manager.Id, managerRows[0].Manager.Name);
    }

    /** Up to five active members of the Directors group (the approval step has five slots). */
    private static Approver findDirector() {

        List<GroupMember> members = [
            SELECT UserOrGroupId
            FROM GroupMember
            WHERE Group.DeveloperName = :DIRECTOR_GROUP_NAME
            WITH USER_MODE
        ];

        Set<Id> memberIds = new Set<Id>();

        for (GroupMember member : members) {
            memberIds.add(member.UserOrGroupId);
        }

        List<User> directors = [
            SELECT Id, Name
            FROM User
            WHERE Id IN :memberIds AND IsActive = true
            WITH USER_MODE
            ORDER BY Name
            LIMIT 5
        ];

        if (directors.isEmpty()) {
            return null;
        }

        Approver firstDirector = new Approver(directors[0].Id, directors[0].Name);
        List<String> names = new List<String>{ directors[0].Name };

        for (Integer index = 1; index < directors.size(); index++) {
            firstDirector.allIds.add(directors[index].Id);
            names.add(directors[index].Name);
        }

        // The reply names everyone who can decide: "A or B".
        firstDirector.name = String.join(names, ' or ');

        return firstDirector;
    }

    // ------------------------------------------------------------------
    // Quote reader, shared with QG_RequestCustomTermsAction
    // ------------------------------------------------------------------

    /**
     * Reads a quote and everything the actions need, as the running user.
     *
     * Every query uses WITH USER_MODE, so object access, field access and sharing
     * are all enforced. If the user cannot see the quote, or cannot read one of
     * the fields we ask for, the caller gets the same answer: hasAccess = false.
     * "Does not exist" and "not allowed" are deliberately indistinguishable, so
     * the agent cannot be used to probe for records.
     */
    public static QuoteContext getQuoteContext(Id quoteId, String quoteNumber) {

        QuoteContext quoteContext = new QuoteContext();

        if (quoteId == null && String.isBlank(quoteNumber)) {
            return quoteContext;
        }

        List<Quote> matchingQuotes;

        try {
            if (quoteId != null) {
                matchingQuotes = [
                    SELECT Id, QuoteNumber, Name, Status, GrandTotal, Discount, Approval_Status__c,
                           Approval_Level__c, AccountId, Account.Name, Account.ERP_Customer_Id__c
                    FROM Quote
                    WHERE Id = :quoteId
                    WITH USER_MODE
                    LIMIT 1
                ];
            } else {
                matchingQuotes = [
                    SELECT Id, QuoteNumber, Name, Status, GrandTotal, Discount, Approval_Status__c,
                           Approval_Level__c, AccountId, Account.Name, Account.ERP_Customer_Id__c
                    FROM Quote
                    WHERE QuoteNumber = :quoteNumber
                    WITH USER_MODE
                    LIMIT 1
                ];
            }

            if (matchingQuotes.isEmpty()) {
                return quoteContext;
            }

            quoteContext.lines = [
                SELECT Id, Discount, Quantity, UnitPrice
                FROM QuoteLineItem
                WHERE QuoteId = :matchingQuotes[0].Id
                WITH USER_MODE
            ];
        } catch (QueryException fieldAccessException) {
            // A field or object the user cannot read: same answer as "not found".
            return new QuoteContext();
        }

        quoteContext.quote = matchingQuotes[0];
        quoteContext.accountName = matchingQuotes[0].Account.Name;
        quoteContext.erpCustomerId = matchingQuotes[0].Account.ERP_Customer_Id__c;
        quoteContext.hasAccess = true;

        return quoteContext;
    }

    /** The policy needs the tiers in Sort_Order__c order, so the query sorts them.
     *  Custom metadata is public configuration, not user data. A rep without access to the type
     *  gets "not supported" under USER_MODE, so this one query runs without it. */
    private static List<QG_Discount_Tier__mdt> loadSortedTiers() {

        return [
            SELECT DeveloperName, Max_Discount__c, Requires_Approval__c, Sort_Order__c
            FROM QG_Discount_Tier__mdt
            ORDER BY Sort_Order__c ASC
        ];
    }

    public class QG_ActionException extends Exception {}
}
