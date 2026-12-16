/**
 * Puts the quote lines back to the discounts they had before a request wrote the
 * requested one. Used when the request ends without approval: the approver rejects
 * (called from the Log Approval Decision flow) or the rep recalls it for a new one.
 *
 * DELIBERATE without sharing and system mode: the approver who rejects is not the rep and
 * may not be able to edit the lines. This only ever writes back values the quote already
 * held, taken from the snapshot the request action stored. It also clears the routing
 * fields, because no approval is open any more.
 */
public without sharing class QG_RestoreLineDiscounts {

    @InvocableMethod(
        label='Restore quote line discounts'
        description='Puts the lines back to the discounts they had before the request, and clears the approval routing fields.'
    )
    public static void restore(List<Id> quoteIds) {

        if (quoteIds == null || quoteIds.isEmpty()) {
            return;
        }

        List<Quote> quotes = [
            SELECT Id, Prior_Line_Discounts__c FROM Quote WHERE Id IN :quoteIds
        ];

        Map<Id, Quote> quotesById = new Map<Id, Quote>(quotes);

        List<QuoteLineItem> linesToRestore = new List<QuoteLineItem>();

        for (QuoteLineItem line : [
            SELECT Id, QuoteId, Discount FROM QuoteLineItem WHERE QuoteId IN :quotesById.keySet()
        ]) {
            Map<String, Object> snapshot = readSnapshot(quotesById.get(line.QuoteId));

            if (snapshot.containsKey(line.Id)) {
                Object priorValue = snapshot.get(line.Id);
                line.Discount = priorValue == null ? null : Decimal.valueOf(String.valueOf(priorValue));
                linesToRestore.add(line);
            }
        }

        if (!linesToRestore.isEmpty()) {
            Database.update(linesToRestore, AccessLevel.SYSTEM_MODE);
        }

        List<Quote> quotesToClear = new List<Quote>();

        for (Quote quote : quotes) {
            quotesToClear.add(new Quote(
                Id = quote.Id,
                Prior_Line_Discounts__c = null,
                Approval_Level__c = null,
                Approver__c = null,
                Director_Approver_2__c = null,
                Director_Approver_3__c = null,
                Director_Approver_4__c = null,
                Director_Approver_5__c = null
            ));
        }

        Database.update(quotesToClear, AccessLevel.SYSTEM_MODE);
    }

    /** Line Id to its prior discount, as text. An empty map when there is no snapshot. */
    private static Map<String, Object> readSnapshot(Quote quote) {

        if (quote == null || String.isBlank(quote.Prior_Line_Discounts__c)) {
            return new Map<String, Object>();
        }

        return (Map<String, Object>) JSON.deserializeUntyped(quote.Prior_Line_Discounts__c);
    }
}
