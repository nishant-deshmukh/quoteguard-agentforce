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
    private static final String APPROVAL_PROCESS_NAME = 'QG_Exception_Approval';

    // Outcome codes returned to the agent.
    private static final String RESULT_AUTO_APPLY = 'AUTO_APPLY';
    private static final String RESULT_NEEDS_APPROVAL = 'NEEDS_APPROVAL';
    private static final String RESULT_BLOCKED = 'BLOCKED';
    private static final String RESULT_HELD = 'HELD';
    private static final String RESULT_MISSING_DATA = 'MISSING_DATA';
    private static final String RESULT_NO_ACCESS = 'NO_ACCESS';
    private static final String RESULT_FAILED = 'FAILED';

    // Agent_Action_Log__c.Outcome__c picklist values.
    private static final String LOG_SUCCESS = 'Success';
    private static final String LOG_PENDING_HUMAN = 'Pending Human';
    private static final String LOG_BLOCKED = 'Blocked';
    private static final String LOG_FAILED = 'Failed';
    private static final String LOG_NO_ACCESS = 'No Access';
    private static final String LOG_MISSING_DATA = 'Missing Data';

    // Quote_Exception__c.Outcome__c picklist values.
    private static final String EXCEPTION_AUTO_APPLIED = 'Auto Applied';
    private static final String EXCEPTION_PENDING_APPROVAL = 'Pending Approval';
    private static final String EXCEPTION_BLOCKED = 'Blocked';
    private static final String EXCEPTION_HELD = 'Held';

    private static final String QUOTE_STATUS_NEEDS_REVIEW = 'Needs Review';

    private static final String NO_ACCESS_MESSAGE =
        'I can\'t find that quote, or you don\'t have access to it.';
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
    }

    public class Result {
        @InvocableVariable(
            label='Outcome'
            description='One of AUTO_APPLY, NEEDS_APPROVAL, BLOCKED, HELD, MISSING_DATA, NO_ACCESS or FAILED.'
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

    /** Everything learned about one request before any DML happens. */
    private class RequestPlan {
        Request request;
        Result result = new Result();
        QuoteContext quoteContext;
        QG_DiscountPolicy.Decision policyDecision;
        QG_ErpClient.CreditInfo creditInfo;
        User approverUser;
        User salesManagerUser;

        // True when phase 1 already knows the final answer; phase 2 then only logs it.
        Boolean isFinished = false;
        String logOutcome;
        String logDetail;
    }

    @InvocableMethod(
        label='Request Discount'
        description='Requests a discount on a quote. Checks the customer credit, then applies the discount, sends it for approval, blocks it or holds it. Always relay the message it returns.'
    )
    public static List<Result> requestDiscount(List<Request> requests) {

        List<QG_Discount_Tier__mdt> sortedTiers = loadSortedTiers();
        Map<String, QG_ErpClient.CreditInfo> creditByErpCustomerId = new Map<String, QG_ErpClient.CreditInfo>();
        Map<String, User> userByUsername = new Map<String, User>();

        List<RequestPlan> requestPlans = new List<RequestPlan>();

        for (Request request : requests) {
            requestPlans.add(
                buildPlan(request, sortedTiers, creditByErpCustomerId, userByUsername)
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
        List<QG_Discount_Tier__mdt> sortedTiers,
        Map<String, QG_ErpClient.CreditInfo> creditByErpCustomerId,
        Map<String, User> userByUsername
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

        // Step 3: the data the decision needs.
        if (requestPlan.quoteContext.lines.isEmpty()) {
            return finishWithoutChanges(
                requestPlan,
                RESULT_MISSING_DATA,
                LOG_MISSING_DATA,
                'Quote ' + requestPlan.quoteContext.quote.QuoteNumber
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

        // Step 4: the callout comes first. One call per customer.
        String erpCustomerId = requestPlan.quoteContext.erpCustomerId;

        if (!creditByErpCustomerId.containsKey(erpCustomerId)) {
            creditByErpCustomerId.put(erpCustomerId, QG_ErpClient.getCredit(erpCustomerId));
        }

        requestPlan.creditInfo = creditByErpCustomerId.get(erpCustomerId);

        // Step 5: the policy decides, using the tiers from Custom Metadata.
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

            requestPlan.approverUser = findActiveUser(
                requestPlan.policyDecision.approverUsername,
                userByUsername
            );

            if (requestPlan.approverUser == null) {
                return finishWithoutChanges(
                    requestPlan,
                    RESULT_MISSING_DATA,
                    LOG_MISSING_DATA,
                    'This discount needs approval, but no approver is set up for it. Nothing was changed.',
                    'No active user found for the approver of tier '
                        + requestPlan.policyDecision.tierName + '.'
                );
            }
        }

        if (policyOutcome == QG_DiscountPolicy.Outcome.HELD) {
            requestPlan.salesManagerUser = findActiveUser(
                findFirstApprovalUsername(sortedTiers),
                userByUsername
            );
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
            if (policyDecision.outcome == QG_DiscountPolicy.Outcome.AUTO_APPLY) {
                applyAutoDiscount(requestPlan, quote, requestedDiscountPercent);

            } else if (policyDecision.outcome == QG_DiscountPolicy.Outcome.NEEDS_APPROVAL) {
                submitForApproval(requestPlan, quote, requestedDiscountPercent);

            } else if (policyDecision.outcome == QG_DiscountPolicy.Outcome.BLOCKED) {
                recordBlockedRequest(requestPlan, quote, requestedDiscountPercent);

            } else {
                holdForReview(requestPlan, quote, requestedDiscountPercent);
            }

        } catch (Exception actionException) {

            Database.rollback(savepointBeforeChanges);

            requestPlan.result.approverName = null;

            recordResult(
                requestPlan,
                RESULT_FAILED,
                LOG_FAILED,
                FAILED_MESSAGE,
                actionException.getTypeName() + ': ' + actionException.getMessage()
            );
        }
    }

    private static void applyAutoDiscount(
        RequestPlan requestPlan,
        Quote quote,
        Decimal requestedDiscountPercent
    ) {

        for (QuoteLineItem quoteLine : requestPlan.quoteContext.lines) {
            quoteLine.Discount = requestedDiscountPercent;
        }

        Database.update(requestPlan.quoteContext.lines, AccessLevel.USER_MODE);

        Quote_Exception__c autoAppliedException = buildQuoteException(
            quote,
            requestedDiscountPercent,
            EXCEPTION_AUTO_APPLIED,
            requestPlan.policyDecision.reason
        );
        autoAppliedException.Applied__c = true;

        Database.insert(autoAppliedException, AccessLevel.USER_MODE);

        recordResult(
            requestPlan,
            RESULT_AUTO_APPLY,
            LOG_SUCCESS,
            'Done. I applied a ' + requestedDiscountPercent + '% discount to all '
                + requestPlan.quoteContext.lines.size() + ' lines on quote '
                + quote.QuoteNumber + '.',
            'Auto applied ' + requestedDiscountPercent + '%. '
                + requestPlan.policyDecision.reason
        );
    }

    private static void submitForApproval(
        RequestPlan requestPlan,
        Quote quote,
        Decimal requestedDiscountPercent
    ) {

        // Asking twice for the same discount must not create a second approval.
        List<Quote_Exception__c> openRequests = [
            SELECT Id
            FROM Quote_Exception__c
            WHERE Quote__c = :quote.Id
              AND Requested_Discount__c = :requestedDiscountPercent
              AND Outcome__c = :EXCEPTION_PENDING_APPROVAL
            WITH USER_MODE
            LIMIT 1
        ];

        if (!openRequests.isEmpty()) {
            requestPlan.result.approverName = requestPlan.approverUser.Name;

            recordResult(
                requestPlan,
                RESULT_NEEDS_APPROVAL,
                LOG_PENDING_HUMAN,
                'A ' + requestedDiscountPercent + '% discount on quote ' + quote.QuoteNumber
                    + ' is already waiting for approval from ' + requestPlan.approverUser.Name
                    + '. I did not send a second request.',
                'Duplicate request. An open approval for ' + requestedDiscountPercent
                    + '% already exists.'
            );
            return;
        }

        Quote_Exception__c pendingException = buildQuoteException(
            quote,
            requestedDiscountPercent,
            EXCEPTION_PENDING_APPROVAL,
            requestPlan.policyDecision.reason
        );
        pendingException.Approver__c = requestPlan.approverUser.Id;

        Database.insert(pendingException, AccessLevel.USER_MODE);

        Approval.ProcessSubmitRequest approvalSubmitRequest = new Approval.ProcessSubmitRequest();
        approvalSubmitRequest.setObjectId(pendingException.Id);
        approvalSubmitRequest.setSubmitterId(UserInfo.getUserId());
        approvalSubmitRequest.setProcessDefinitionNameOrId(APPROVAL_PROCESS_NAME);
        approvalSubmitRequest.setComments(
            'Requested through the agent: ' + requestedDiscountPercent
                + '% on quote ' + quote.QuoteNumber
        );

        Approval.ProcessResult approvalSubmitResult = Approval.process(approvalSubmitRequest);

        if (!approvalSubmitResult.isSuccess()) {
            throw new QG_ActionException('The approval request could not be submitted.');
        }

        // The discount is NOT applied here. It waits for the named human.
        requestPlan.result.approverName = requestPlan.approverUser.Name;

        recordResult(
            requestPlan,
            RESULT_NEEDS_APPROVAL,
            LOG_PENDING_HUMAN,
            'A ' + requestedDiscountPercent + '% discount needs approval. I sent it to '
                + requestPlan.approverUser.Name
                + '. Nothing changes on the quote until they approve.',
            'Sent for approval. ' + requestPlan.policyDecision.reason
        );
    }

    private static void recordBlockedRequest(
        RequestPlan requestPlan,
        Quote quote,
        Decimal requestedDiscountPercent
    ) {

        Database.insert(
            buildQuoteException(
                quote,
                requestedDiscountPercent,
                EXCEPTION_BLOCKED,
                requestPlan.policyDecision.reason
            ),
            AccessLevel.USER_MODE
        );

        recordResult(
            requestPlan,
            RESULT_BLOCKED,
            LOG_BLOCKED,
            'I can\'t apply this discount. ' + requestPlan.policyDecision.reason
                + ' Nothing was changed.',
            'Blocked. ' + requestPlan.policyDecision.reason
        );
    }

    /** The ERP gave no usable answer. A failure never approves: hold the request. */
    private static void holdForReview(
        RequestPlan requestPlan,
        Quote quote,
        Decimal requestedDiscountPercent
    ) {

        Quote_Exception__c heldException = buildQuoteException(
            quote,
            requestedDiscountPercent,
            EXCEPTION_HELD,
            requestPlan.creditInfo.errorMessage
        );

        Database.insert(heldException, AccessLevel.USER_MODE);

        Database.update(
            new Quote(Id = quote.Id, Status = QUOTE_STATUS_NEEDS_REVIEW),
            AccessLevel.USER_MODE
        );

        Id taskOwnerId = requestPlan.salesManagerUser != null
            ? requestPlan.salesManagerUser.Id
            : UserInfo.getUserId();

        Task followUpTask = new Task(
            WhatId = heldException.Id,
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
            'I couldn\'t check this customer\'s credit, so I\'ve held the request. '
                + 'The quote is marked Needs Review and the Sales Manager has a task. '
                + 'No discount was applied.',
            'Held. ' + requestPlan.creditInfo.errorMessage
        );
    }

    // ------------------------------------------------------------------
    // Small helpers
    // ------------------------------------------------------------------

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
        Id approverId = isWaitingForApproval ? requestPlan.approverUser.Id : null;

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

    private static Quote_Exception__c buildQuoteException(
        Quote quote,
        Decimal requestedDiscountPercent,
        String exceptionOutcome,
        String reason
    ) {
        return new Quote_Exception__c(
            Quote__c = quote.Id,
            Requested_Discount__c = requestedDiscountPercent,
            Outcome__c = exceptionOutcome,
            Reason__c = reason
        );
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
                    SELECT Id, QuoteNumber, Name, Status, GrandTotal, Discount,
                           AccountId, Account.Name, Account.ERP_Customer_Id__c
                    FROM Quote
                    WHERE Id = :quoteId
                    WITH USER_MODE
                    LIMIT 1
                ];
            } else {
                matchingQuotes = [
                    SELECT Id, QuoteNumber, Name, Status, GrandTotal, Discount,
                           AccountId, Account.Name, Account.ERP_Customer_Id__c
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

    private static List<QG_Discount_Tier__mdt> loadSortedTiers() {

        List<TierSortWrapper> tierWrappers = new List<TierSortWrapper>();

        for (QG_Discount_Tier__mdt discountTier : QG_Discount_Tier__mdt.getAll().values()) {
            tierWrappers.add(new TierSortWrapper(discountTier));
        }

        tierWrappers.sort();

        List<QG_Discount_Tier__mdt> sortedTiers = new List<QG_Discount_Tier__mdt>();

        for (TierSortWrapper tierWrapper : tierWrappers) {
            sortedTiers.add(tierWrapper.discountTier);
        }

        return sortedTiers;
    }

    private static String findFirstApprovalUsername(List<QG_Discount_Tier__mdt> sortedTiers) {

        for (QG_Discount_Tier__mdt discountTier : sortedTiers) {

            if (discountTier.Requires_Approval__c) {
                return discountTier.Approver_Username__c;
            }
        }

        return null;
    }

    private static User findActiveUser(String username, Map<String, User> userByUsername) {

        if (String.isBlank(username)) {
            return null;
        }

        if (!userByUsername.containsKey(username)) {

            List<User> matchingUsers = [
                SELECT Id, Name
                FROM User
                WHERE Username = :username AND IsActive = true
                WITH USER_MODE
                LIMIT 1
            ];

            userByUsername.put(
                username,
                matchingUsers.isEmpty() ? null : matchingUsers[0]
            );
        }

        return userByUsername.get(username);
    }

    /** Sorts tiers by Sort_Order__c ascending. The policy needs them in that order. */
    private class TierSortWrapper implements Comparable {

        QG_Discount_Tier__mdt discountTier;

        TierSortWrapper(QG_Discount_Tier__mdt discountTier) {
            this.discountTier = discountTier;
        }

        public Integer compareTo(Object otherWrapper) {

            Decimal thisSortOrder = discountTier.Sort_Order__c;
            Decimal otherSortOrder = ((TierSortWrapper) otherWrapper).discountTier.Sort_Order__c;

            if (thisSortOrder == otherSortOrder) {
                return 0;
            }

            return thisSortOrder < otherSortOrder ? -1 : 1;
        }
    }

    public class QG_ActionException extends Exception {}
}
