// QG-01 sample data. Safe to re-run: it only creates what is missing.
// All data access runs as the current user (USER_MODE).

// 1. Standard Price Book must be active before quotes can use it
Pricebook2 standardBook = [SELECT Id, IsActive FROM Pricebook2 WHERE IsStandard = true WITH USER_MODE LIMIT 1];
if (!standardBook.IsActive) {
    standardBook.IsActive = true;
    update as user standardBook;
}

// 2. Three Kestrel products, matched by ProductCode
List<Product2> wanted = new List<Product2>{
    new Product2(Name = 'Kestrel Split AC 1.5T', ProductCode = 'KES-AC-15', Family = 'Air Conditioners', IsActive = true),
    new Product2(Name = 'Kestrel Washing Machine 7kg', ProductCode = 'KES-WM-7', Family = 'Washing Machines', IsActive = true),
    new Product2(Name = 'Kestrel Air Purifier', ProductCode = 'KES-AP-1', Family = 'Air Purifiers', IsActive = true)
};
Map<String, Decimal> priceByCode = new Map<String, Decimal>{ 'KES-AC-15' => 42000, 'KES-WM-7' => 28000, 'KES-AP-1' => 15000 };

Map<String, Product2> products = new Map<String, Product2>();
for (Product2 p : [SELECT Id, ProductCode FROM Product2 WHERE ProductCode IN :priceByCode.keySet() WITH USER_MODE]) {
    products.put(p.ProductCode, p);
}
List<Product2> newProducts = new List<Product2>();
for (Product2 p : wanted) {
    if (!products.containsKey(p.ProductCode)) {
        newProducts.add(p);
        products.put(p.ProductCode, p);
    }
}
insert as user newProducts;

// 3. A standard price for each product
Map<String, PricebookEntry> entries = new Map<String, PricebookEntry>();
for (PricebookEntry e : [SELECT Id, Product2.ProductCode, UnitPrice FROM PricebookEntry
        WHERE Pricebook2Id = :standardBook.Id AND Product2.ProductCode IN :priceByCode.keySet() WITH USER_MODE]) {
    entries.put(e.Product2.ProductCode, e);
}
List<PricebookEntry> newEntries = new List<PricebookEntry>();
for (String code : priceByCode.keySet()) {
    if (!entries.containsKey(code)) {
        PricebookEntry e = new PricebookEntry(Pricebook2Id = standardBook.Id, Product2Id = products.get(code).Id,
            UnitPrice = priceByCode.get(code), IsActive = true);
        newEntries.add(e);
        entries.put(code, e);
    }
}
insert as user newEntries;

// 4. Accounts, matched by ERP_Customer_Id__c. The id tells the mock ERP how to behave.
Map<String, String> accountNames = new Map<String, String>{
    'ACME' => 'Acme Dealers',      // credit OK
    'BOLT' => 'Bolt Appliances',   // overdue invoices
    'DOWN' => 'Crest Retail',      // ERP returns 500
    'HOLD' => 'Dune Stores',       // credit on hold
    'GARBLE' => 'Echo Traders'     // ERP returns broken JSON
};
Map<String, Account> accounts = new Map<String, Account>();
for (Account a : [SELECT Id, ERP_Customer_Id__c FROM Account WHERE ERP_Customer_Id__c IN :accountNames.keySet() WITH USER_MODE]) {
    accounts.put(a.ERP_Customer_Id__c, a);
}
List<Account> newAccounts = new List<Account>();
for (String erpId : accountNames.keySet()) {
    if (!accounts.containsKey(erpId)) {
        Account a = new Account(Name = accountNames.get(erpId), ERP_Customer_Id__c = erpId);
        newAccounts.add(a);
        accounts.put(erpId, a);
    }
}
insert as user newAccounts;

// 5. One opportunity per account
Map<Id, Opportunity> opps = new Map<Id, Opportunity>();
for (Opportunity o : [SELECT Id, AccountId FROM Opportunity WHERE Name LIKE 'QG - %' WITH USER_MODE]) {
    opps.put(o.AccountId, o);
}
List<Opportunity> newOpps = new List<Opportunity>();
for (String erpId : accounts.keySet()) {
    Id accountId = accounts.get(erpId).Id;
    if (!opps.containsKey(accountId)) {
        Opportunity o = new Opportunity(Name = 'QG - ' + accountNames.get(erpId), AccountId = accountId,
            StageName = 'Prospecting', CloseDate = Date.today().addDays(30), Pricebook2Id = standardBook.Id);
        newOpps.add(o);
        opps.put(accountId, o);
    }
}
insert as user newOpps;

// 6. Quotes, matched by name. Lines are written as quantity per product code.
Map<String, String> quoteAccount = new Map<String, String>{
    'QG Acme Main' => 'ACME', 'QG Acme Small Order' => 'ACME', 'QG Acme Empty' => 'ACME',
    'QG Bolt' => 'BOLT', 'QG Crest' => 'DOWN', 'QG Dune' => 'HOLD', 'QG Echo' => 'GARBLE'
};
Map<String, Map<String, Integer>> quoteLines = new Map<String, Map<String, Integer>>{
    'QG Acme Main' => new Map<String, Integer>{ 'KES-AC-15' => 20, 'KES-WM-7' => 10 },  // 1,120,000
    'QG Acme Small Order' => new Map<String, Integer>{ 'KES-AC-15' => 5 },              // 210,000
    'QG Bolt' => new Map<String, Integer>{ 'KES-AC-15' => 10 },
    'QG Crest' => new Map<String, Integer>{ 'KES-AC-15' => 10 },
    'QG Dune' => new Map<String, Integer>{ 'KES-AC-15' => 10 },
    'QG Echo' => new Map<String, Integer>{ 'KES-AC-15' => 10 }
};
Map<String, Quote> quotes = new Map<String, Quote>();
for (Quote q : [SELECT Id, Name FROM Quote WHERE Name IN :quoteAccount.keySet() WITH USER_MODE]) {
    quotes.put(q.Name, q);
}
List<Quote> newQuotes = new List<Quote>();
for (String name : quoteAccount.keySet()) {
    if (!quotes.containsKey(name)) {
        Quote q = new Quote(Name = name, Pricebook2Id = standardBook.Id,
            OpportunityId = opps.get(accounts.get(quoteAccount.get(name)).Id).Id);
        newQuotes.add(q);
        quotes.put(name, q);
    }
}
insert as user newQuotes;

// 7. Lines, only for quotes that have none yet
Set<Id> quotesWithLines = new Set<Id>();
for (QuoteLineItem li : [SELECT QuoteId FROM QuoteLineItem WHERE QuoteId IN :new Map<Id, Quote>(quotes.values()).keySet() WITH USER_MODE]) {
    quotesWithLines.add(li.QuoteId);
}
List<QuoteLineItem> newLines = new List<QuoteLineItem>();
for (String name : quoteLines.keySet()) {
    Id quoteId = quotes.get(name).Id;
    if (!quotesWithLines.contains(quoteId)) {
        for (String code : quoteLines.get(name).keySet()) {
            newLines.add(new QuoteLineItem(QuoteId = quoteId, PricebookEntryId = entries.get(code).Id,
                Quantity = quoteLines.get(name).get(code), UnitPrice = priceByCode.get(code)));
        }
    }
}
insert as user newLines;

System.debug('Created: ' + newAccounts.size() + ' accounts, ' + newQuotes.size() + ' quotes, ' + newLines.size() + ' lines');
