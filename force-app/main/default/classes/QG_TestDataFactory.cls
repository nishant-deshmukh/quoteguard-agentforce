/**
 * Test data shared by the QG-06 test classes. Test only: nothing here ships logic.
 */
@IsTest
public class QG_TestDataFactory {

    public static final String ERP_CUSTOMER_ID = 'ERP-1001';
    public static final String REP_USERNAME = 'qg.rep@quoteguard-test.example.com';
    public static final String RESTRICTED_USERNAME = 'qg.restricted@quoteguard-test.example.com';

    /** Standard price book entry used by every test quote line. */
    public static void createPricebookEntry() {

        // runAs starts a fresh DML context, so this does not clash with the
        // setup-object DML (user and permission set assignment) done earlier.
        System.runAs(new User(Id = UserInfo.getUserId())) {

            Product2 testProduct = new Product2(Name = 'QG Test Product', IsActive = true);
            insert testProduct;

            insert new PricebookEntry(
                Pricebook2Id = Test.getStandardPricebookId(),
                Product2Id = testProduct.Id,
                UnitPrice = 1000,
                IsActive = true
            );
        }
    }

    /** A sales rep (with the QG Sales Rep permission set) and a user with no access. */
    public static void createUsers() {

        Profile standardProfile = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        Profile minimumAccessProfile = [
            SELECT Id FROM Profile WHERE Name = 'Minimum Access - Salesforce' LIMIT 1
        ];

        User salesRep = buildUser('QGRep', REP_USERNAME, standardProfile.Id);
        User restrictedUser = buildUser('QGRestr', RESTRICTED_USERNAME, minimumAccessProfile.Id);
        insert new List<User>{ salesRep, restrictedUser };

        PermissionSet salesRepPermissionSet = [
            SELECT Id FROM PermissionSet WHERE Name = 'QG_Sales_Rep' LIMIT 1
        ];

        insert new PermissionSetAssignment(
            AssigneeId = salesRep.Id,
            PermissionSetId = salesRepPermissionSet.Id
        );
    }

    public static User getRep() {
        return [SELECT Id FROM User WHERE Username = :REP_USERNAME LIMIT 1];
    }

    public static User getRestrictedUser() {
        return [SELECT Id FROM User WHERE Username = :RESTRICTED_USERNAME LIMIT 1];
    }

    /** Account with an ERP customer ID, an opportunity, and a quote. Run as the rep. */
    public static Quote createQuote(String quoteName, Boolean withErpCustomerId) {

        Account testAccount = new Account(
            Name = quoteName + ' Account',
            ERP_Customer_Id__c = withErpCustomerId ? ERP_CUSTOMER_ID : null
        );
        insert testAccount;

        Opportunity testOpportunity = new Opportunity(
            Name = quoteName + ' Opportunity',
            AccountId = testAccount.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30),
            Pricebook2Id = Test.getStandardPricebookId()
        );
        insert testOpportunity;

        Quote testQuote = new Quote(
            Name = quoteName,
            OpportunityId = testOpportunity.Id,
            Pricebook2Id = Test.getStandardPricebookId()
        );
        insert testQuote;

        return testQuote;
    }

    public static void addLine(Id quoteId, Decimal unitPrice) {

        PricebookEntry standardEntry = [
            SELECT Id FROM PricebookEntry
            WHERE Pricebook2Id = :Test.getStandardPricebookId()
            LIMIT 1
        ];

        insert new QuoteLineItem(
            QuoteId = quoteId,
            PricebookEntryId = standardEntry.Id,
            Quantity = 1,
            UnitPrice = unitPrice
        );
    }

    /** Fake ERP. Counts calls so a test can prove one call per customer. */
    public class ErpMock implements HttpCalloutMock {

        public Integer statusCode;
        public String responseBody;
        public Integer callCount = 0;

        public ErpMock(Integer statusCode, String responseBody) {
            this.statusCode = statusCode;
            this.responseBody = responseBody;
        }

        public HttpResponse respond(HttpRequest request) {

            callCount++;

            HttpResponse response = new HttpResponse();
            response.setStatusCode(statusCode);
            response.setHeader('Content-Type', 'application/json');
            response.setBody(responseBody);

            return response;
        }
    }


    /** Fake ERP that fails with a very long message, to prove a failed save rolls back. */
    public class OversizedErrorMock implements HttpCalloutMock {

        public HttpResponse respond(HttpRequest request) {

            CalloutException calloutFailure = new CalloutException();
            calloutFailure.setMessage('x'.repeat(40000));

            throw calloutFailure;
        }
    }

    public static ErpMock okCustomer(Integer overdueInvoices) {
        return new ErpMock(
            200,
            '{"creditStatus":"OK","overdueInvoices":' + overdueInvoices + '}'
        );
    }

    private static User buildUser(String alias, String username, Id profileId) {
        return new User(
            Alias = alias,
            Username = username,
            Email = username,
            LastName = alias,
            ProfileId = profileId,
            TimeZoneSidKey = 'America/Los_Angeles',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
    }
}
