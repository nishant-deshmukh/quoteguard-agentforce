/**
 * Asks the ERP about a customer's credit. Never throws: every failure comes back
 * as a QG_CreditInfo with ok = false and a specific errorMessage. Logs nothing;
 * the caller logs.
 *
 * ORDER OF OPERATIONS: callouts must happen before any DML in the same
 * transaction. If a callout follows DML, Salesforce throws "You have
 * uncommitted work pending". So the caller must call getCredit() first and only
 * then write records. This rule decides the shape of QG-06.
 */
public with sharing class QG_ErpClient {

    private static final Integer TIMEOUT_MS = 8000;

    public static QG_CreditInfo getCredit(String erpCustomerId) {
        if (String.isBlank(erpCustomerId)) {
            return failed('No ERP customer ID was given.');
        }

        HttpRequest req = new HttpRequest();
        req.setEndpoint(
            'callout:QG_ERP/erp/customers/' +
            EncodingUtil.urlEncode(erpCustomerId, 'UTF-8') +
            '/credit'
        );
        req.setMethod('GET');
        req.setTimeout(TIMEOUT_MS);

        HttpResponse res;
        try {
            res = new Http().send(req);
        } catch (CalloutException e) {
            return failed('The ERP could not be reached: ' + e.getMessage());
        }

        if (res.getStatusCode() < 200 || res.getStatusCode() > 299) {
            return failed('The ERP answered with status ' + res.getStatusCode() + '.');
        }

        Object parsed;
        try {
            parsed = JSON.deserializeUntyped(res.getBody());
        } catch (JSONException e) {
            return failed('The ERP answer was not valid JSON.');
        }

        if (!(parsed instanceof Map<String, Object>)) {
            return failed('The ERP answer was not a JSON object.');
        }
        Map<String, Object> body = (Map<String, Object>) parsed;

        String status = body.get('creditStatus') instanceof String
            ? (String) body.get('creditStatus')
            : null;
        if (String.isBlank(status)) {
            return failed('The ERP answer has no creditStatus.');
        }

        QG_CreditInfo info = new QG_CreditInfo();
        info.ok = true;
        info.status = status;
        info.overdueInvoices = body.get('overdueInvoices') instanceof Integer
            ? (Integer) body.get('overdueInvoices')
            : null;
        return info;
    }

    private static QG_CreditInfo failed(String message) {
        QG_CreditInfo info = new QG_CreditInfo();
        info.ok = false;
        info.errorMessage = message;
        return info;
    }
}
