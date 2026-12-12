/**
 * The agent's Get Quote Summary action. Read only: every query runs in USER_MODE
 * through QG_RequestDiscountAction.getQuoteContext, so the rep only ever sees what they may see.
 */
public with sharing class QG_GetQuoteSummaryAction {

    private static final String ACTION_NAME = 'Get Quote Summary';
    private static final String LOG_SUCCESS = 'Success';
    private static final String LOG_NO_ACCESS = 'No Access';
    private static final String LOG_MISSING_DATA = 'Missing Data';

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
    }

    public class Result {
        @InvocableVariable(
            label='Summary'
            description='A short text summary of the quote: number, account, status, line count, total and current discount. Relay it as it is.'
        )
        public String summary;
    }

    @InvocableMethod(
        label='Get Quote Summary'
        description='Returns a short read only summary of a quote the user can see. Changes nothing.'
    )
    public static List<Result> getQuoteSummary(List<Request> requests) {

        List<Result> results = new List<Result>();

        for (Request request : requests) {
            results.add(summarize(request));
        }

        return results;
    }

    private static Result summarize(Request request) {

        Result result = new Result();

        if (request.quoteId == null && String.isBlank(request.quoteNumber)) {
            result.summary = 'I need the quote (an ID or a quote number) before I can do that.';
            QG_ActionLogger.log(ACTION_NAME, null, LOG_MISSING_DATA, 'Missing: the quote.', null, null);
            return result;
        }

        QG_RequestDiscountAction.QuoteContext quoteContext = QG_RequestDiscountAction.getQuoteContext(
            request.quoteId,
            request.quoteNumber
        );

        if (!quoteContext.hasAccess) {
            result.summary = 'I can\'t find that quote, or you don\'t have access to it.';
            QG_ActionLogger.log(
                ACTION_NAME, null, LOG_NO_ACCESS,
                'The quote was not found or is not visible to the user.', null, null
            );
            return result;
        }

        Quote quote = quoteContext.quote;

        result.summary = 'Quote ' + quote.QuoteNumber
            + ' for ' + quoteContext.accountName
            + '. Status: ' + quote.Status
            + '. Lines: ' + quoteContext.lines.size()
            + '. Total: ' + quote.GrandTotal
            + '. Current discount: ' + (quote.Discount == null ? 0 : quote.Discount) + '%.';

        QG_ActionLogger.log(ACTION_NAME, quote.Id, LOG_SUCCESS, result.summary, null, null);

        return result;
    }
}
