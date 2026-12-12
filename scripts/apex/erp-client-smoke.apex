// QG-04 smoke test: call the real mock ERP through QG_ErpClient for a good, a down and a garbled customer.
for (String customerId : new List<String>{ 'ACME', 'DOWN', 'GARBLE' }) {
    QG_ErpClient.CreditInfo info = QG_ErpClient.getCredit(customerId);
    System.debug(customerId + ' ok=' + info.ok + ' status=' + info.status + ' overdue=' + info.overdueInvoices + ' error=' + info.errorMessage);
}
