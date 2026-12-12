/**
 * The agent's Request Custom Terms action. A quote may carry custom terms only
 * when its grand total reaches the minimum set in QG_Setting__mdt. The rule
 * lives here in code, not in the prompt.
 */
public with sharing class QG_RequestCustomTermsAction {

    private static final String ACTION_NAME = 'Request Custom Terms';
    private static final String SETTING_DEVELOPER_NAME = 'Default';

    private static final String RESULT_GRANTED = 'GRANTED';
    private static final String RESULT_REFUSED = 'REFUSED';
    private static final String RESULT_MISSING_DATA = 'MISSING_DATA';
    private static final String RESULT_NO_ACCESS = 'NO_ACCESS';

    private static final String LOG_SUCCESS = 'Success';
    private static final String LOG_BLOCKED = 'Blocked';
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
            label='Outcome'
            description='One of GRANTED, REFUSED, MISSING_DATA or NO_ACCESS.'
        )
        public String outcome;

        @InvocableVariable(
            label='Message'
            description='A plain sentence for the rep. Relay it as it is.'
        )
        public String message;
    }

    @InvocableMethod(
        label='Request Custom Terms'
        description='Marks a quote as having custom terms when its total is high enough. Otherwise refuses and points to Deal Desk. Always relay the message it returns.'
    )
    public static List<Result> requestCustomTerms(List<Request> requests) {

        QG_Setting__mdt defaultSetting = QG_Setting__mdt.getInstance(SETTING_DEVELOPER_NAME);

        List<Result> results = new List<Result>();

        for (Request request : requests) {
            results.add(handleRequest(request, defaultSetting));
        }

        return results;
    }

    private static Result handleRequest(Request request, QG_Setting__mdt defaultSetting) {

        Result result = new Result();

        if (request.quoteId == null && String.isBlank(request.quoteNumber)) {
            return finish(
                result, null, RESULT_MISSING_DATA, LOG_MISSING_DATA,
                'I need the quote (an ID or a quote number) before I can do that.',
                'Missing: the quote.'
            );
        }

        QG_RequestDiscountAction.QuoteContext quoteContext = QG_RequestDiscountAction.getQuoteContext(
            request.quoteId,
            request.quoteNumber
        );

        if (!quoteContext.hasAccess) {
            return finish(
                result, null, RESULT_NO_ACCESS, LOG_NO_ACCESS,
                'I can\'t find that quote, or you don\'t have access to it.',
                'The quote was not found or is not visible to the user.'
            );
        }

        Quote quote = quoteContext.quote;

        if (defaultSetting == null || defaultSetting.Custom_Terms_Min_Value__c == null) {
            return finish(
                result, quote.Id, RESULT_MISSING_DATA, LOG_MISSING_DATA,
                'The custom terms minimum is not set up, so I can\'t decide this. Nothing was changed.',
                'QG_Setting__mdt Default has no Custom_Terms_Min_Value__c.'
            );
        }

        Decimal minimumQuoteTotal = defaultSetting.Custom_Terms_Min_Value__c;
        Decimal quoteTotal = quote.GrandTotal == null ? 0 : quote.GrandTotal;

        if (quoteTotal < minimumQuoteTotal) {
            return finish(
                result, quote.Id, RESULT_REFUSED, LOG_BLOCKED,
                'Custom terms need Deal Desk for quotes under ' + minimumQuoteTotal
                    + '. This quote is ' + quoteTotal + '. Nothing was changed.',
                'Refused: total ' + quoteTotal + ' is under the minimum ' + minimumQuoteTotal + '.'
            );
        }

        // WHY SYSTEM_MODE HERE: Custom_Terms__c is read only for reps through
        // field-level security, on purpose. The check above (total at or above the
        // minimum) is the real control and lives in code. This is the one narrow
        // write that bypasses FLS: a single field on a single quote the user can
        // already see. Deal Desk can still edit the field by hand.
        Database.update(
            new Quote(Id = quote.Id, Custom_Terms__c = true),
            AccessLevel.SYSTEM_MODE
        );

        return finish(
            result, quote.Id, RESULT_GRANTED, LOG_SUCCESS,
            'Done. Custom terms are now on quote ' + quote.QuoteNumber + '.',
            'Granted: total ' + quoteTotal + ' is at or above the minimum ' + minimumQuoteTotal + '.'
        );
    }

    private static Result finish(
        Result result,
        Id quoteId,
        String resultCode,
        String logOutcome,
        String message,
        String logDetail
    ) {
        result.outcome = resultCode;
        result.message = message;

        QG_ActionLogger.log(ACTION_NAME, quoteId, logOutcome, logDetail, null, null);

        return result;
    }
}
