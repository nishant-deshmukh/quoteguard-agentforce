/**
 * Reads a quote and everything the actions need, as the running user.
 *
 * Every query uses WITH USER_MODE, so object access, field access and sharing
 * are all enforced. If the user cannot see the quote, or cannot read one of
 * the fields we ask for, the caller gets the same answer: hasAccess = false.
 * "Does not exist" and "not allowed" are deliberately indistinguishable, so the
 * agent cannot be used to probe for records.
 */
public with sharing class QG_QuoteService {

    public class QuoteContext {
        public Boolean hasAccess = false;
        public Quote quote;
        public List<QuoteLineItem> lines = new List<QuoteLineItem>();
        public String accountName;
        public String erpCustomerId;
    }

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
}
