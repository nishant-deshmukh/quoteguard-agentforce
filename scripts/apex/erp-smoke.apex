// QG-02 smoke test: call the mock ERP through the Named Credential, once per customer.
for (String customerId : new List<String>{ 'ACME', 'BOLT', 'HOLD', 'DOWN', 'GARBLE' }) {
    HttpRequest req = new HttpRequest();
    req.setEndpoint('callout:QG_ERP/erp/customers/' + customerId + '/credit');
    req.setMethod('GET');
    HttpResponse res = new Http().send(req);
    System.debug(customerId + ' ' + res.getStatusCode() + ' ' + res.getBody().replaceAll('\\s+', ''));
}
