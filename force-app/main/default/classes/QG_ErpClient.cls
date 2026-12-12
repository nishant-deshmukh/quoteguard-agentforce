/**
 * Asks the ERP about a customer's credit. Never throws: every failure comes back
 * as a CreditInfo with ok = false and a specific errorMessage. Logs nothing;
 * the caller logs.
 *
 * ORDER OF OPERATIONS: callouts must happen before any DML in the same
 * transaction. If a callout follows DML, Salesforce throws "You have
 * uncommitted work pending". So the caller must call getCredit() first and only
 * then write records. This rule decides the shape of QG-06.
 */
public with sharing class QG_ErpClient {

    /** What the ERP said about a customer's credit. ok = false means we could not get a usable answer. */
    public class CreditInfo {
        public Boolean ok;
        public String status;
        public Integer overdueInvoices;
        public String errorMessage;
    }

    private static final Integer TIMEOUT_MS = 8000;

    public static CreditInfo getCredit(String erpCustomerId) {

        if (String.isBlank(erpCustomerId)) {
            return buildFailedCreditResponse('No ERP customer ID was given.');
        }

        HttpRequest erpHttpRequest = new HttpRequest();

        erpHttpRequest.setEndpoint(
            'callout:QG_ERP/erp/customers/' +
            EncodingUtil.urlEncode(erpCustomerId, 'UTF-8') +
            '/credit'
        );

        erpHttpRequest.setMethod('GET');
        erpHttpRequest.setTimeout(TIMEOUT_MS);

        HttpResponse erpHttpResponse;

        try {
            erpHttpResponse = new Http().send(erpHttpRequest);
        } catch (CalloutException calloutException) {
            return buildFailedCreditResponse(
                'The ERP could not be reached: ' + calloutException.getMessage()
            );
        }

        Integer httpStatusCode = erpHttpResponse.getStatusCode();

        if (httpStatusCode < 200 || httpStatusCode > 299) {
            return buildFailedCreditResponse(
                'The ERP answered with status ' + httpStatusCode + '.'
            );
        }

        Object parsedJsonResponse;

        try {
            parsedJsonResponse = JSON.deserializeUntyped(erpHttpResponse.getBody());
        } catch (JSONException jsonException) {
            return buildFailedCreditResponse('The ERP answer was not valid JSON.');
        }

        if (!(parsedJsonResponse instanceof Map<String, Object>)) {
            return buildFailedCreditResponse('The ERP answer was not a JSON object.');
        }

        Map<String, Object> erpResponseBody =
            (Map<String, Object>) parsedJsonResponse;

        String erpCreditStatus = erpResponseBody.get('creditStatus') instanceof String
            ? (String) erpResponseBody.get('creditStatus')
            : null;

        if (String.isBlank(erpCreditStatus)) {
            return buildFailedCreditResponse('The ERP answer has no creditStatus.');
        }

        CreditInfo erpCreditResponse = new CreditInfo();

        erpCreditResponse.ok = true;
        erpCreditResponse.status = erpCreditStatus;

        erpCreditResponse.overdueInvoices =
            erpResponseBody.get('overdueInvoices') instanceof Integer
                ? (Integer) erpResponseBody.get('overdueInvoices')
                : null;

        return erpCreditResponse;
    }

    private static CreditInfo buildFailedCreditResponse(String errorMessage) {

        CreditInfo erpCreditResponse = new CreditInfo();

        erpCreditResponse.ok = false;
        erpCreditResponse.errorMessage = errorMessage;

        return erpCreditResponse;
    }
}