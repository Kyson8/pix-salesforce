@IsTest
private class PixChargeServiceTest {
    @IsTest
    static void mockCreateAndSimulatePayment() {
        Opportunity opp = new Opportunity(
            Name = 'PIX Test',
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(7),
            Amount = 150.50
        );
        insert opp;

        Test.startTest();
        Pix_Charge__c charge = PixChargeService.createForOpportunity(opp.Id);
        System.assertEquals('Pending', charge.Status__c);
        System.assertEquals('Mock', charge.Provider__c);
        System.assertNotEquals(null, charge.CopyPaste__c);

        Pix_Charge__c paid = PixReconcileService.simulateMockPayment(charge.Id);
        Test.stopTest();

        System.assertEquals('Paid', paid.Status__c);
        Opportunity updated = [SELECT StageName FROM Opportunity WHERE Id = :opp.Id];
        System.assertEquals('Closed Won', updated.StageName);
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Pix_Transaction__c WHERE Pix_Charge__c = :charge.Id]
        );

        // idempotent second sync
        Pix_Charge__c again = PixReconcileService.syncCharge(charge.Id);
        System.assertEquals('Paid', again.Status__c);
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Pix_Transaction__c WHERE Pix_Charge__c = :charge.Id]
        );
    }

    @IsTest
    static void mercadoPagoCreateUsesCallout() {
        Opportunity opp = new Opportunity(
            Name = 'PIX MP',
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(7),
            Amount = 10
        );
        insert opp;

        Pix_Settings__c settings = new Pix_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Provider__c = 'MercadoPago'
        );
        upsert settings;

        Test.setMock(HttpCalloutMock.class, new MercadoPagoHttpMock());
        Test.startTest();
        Pix_Charge__c charge = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertEquals('MercadoPago', charge.Provider__c);
        System.assertEquals('Pending', charge.Status__c);
        System.assert(charge.CopyPaste__c != null && charge.CopyPaste__c.contains('pix'));
    }

    @IsTest
    static void mercadoPagoSyncMarksPaid() {
        Opportunity opp = new Opportunity(
            Name = 'PIX MP Sync',
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(7),
            Amount = 10
        );
        insert opp;
        Pix_Charge__c charge = new Pix_Charge__c(
            Opportunity__c = opp.Id,
            Amount__c = 10,
            Status__c = 'Pending',
            Provider__c = 'MercadoPago',
            ProviderPaymentId__c = '12345'
        );
        insert charge;

        Test.setMock(HttpCalloutMock.class, new MercadoPagoHttpMock());
        Test.startTest();
        Pix_Charge__c synced = PixReconcileService.syncCharge(charge.Id);
        Test.stopTest();
        System.assertEquals('Paid', synced.Status__c);
    }

    @IsTest
    static void mercadoPagoApprovedAtCreateSettles() {
        Opportunity opp = new Opportunity(
            Name = 'PIX MP Instant',
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(7),
            Amount = 10
        );
        insert opp;

        Pix_Settings__c settings = new Pix_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Provider__c = 'MercadoPago'
        );
        upsert settings;

        Test.setMock(HttpCalloutMock.class, new MercadoPagoApprovedCreateMock());
        Test.startTest();
        Pix_Charge__c charge = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertEquals('Paid', charge.Status__c);
        System.assertNotEquals(null, charge.PaidAt__c);
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Pix_Transaction__c WHERE Pix_Charge__c = :charge.Id]
        );
        Opportunity updated = [SELECT StageName FROM Opportunity WHERE Id = :opp.Id];
        System.assertEquals('Closed Won', updated.StageName);
    }

    @IsTest
    static void createDedupesByProviderPaymentId() {
        Opportunity opp = new Opportunity(
            Name = 'PIX Dedupe',
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(7),
            Amount = 10
        );
        insert opp;

        Pix_Settings__c settings = new Pix_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Provider__c = 'MercadoPago'
        );
        upsert settings;

        // Seed the row the provider will return; create must reuse it (no second insert).
        Pix_Charge__c existing = new Pix_Charge__c(
            Opportunity__c = opp.Id,
            Amount__c = 10,
            Status__c = 'Pending',
            Provider__c = 'MercadoPago',
            ProviderPaymentId__c = '12345',
            CopyPaste__c = 'seed-pix'
        );
        insert existing;

        Test.setMock(HttpCalloutMock.class, new MercadoPagoHttpMock());
        Test.startTest();
        Pix_Charge__c again = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertEquals(existing.Id, again.Id);
        System.assertEquals('12345', again.ProviderPaymentId__c);
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Pix_Charge__c WHERE Opportunity__c = :opp.Id]
        );
    }

    private class MercadoPagoHttpMock implements HttpCalloutMock {
        public HTTPResponse respond(HTTPRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setStatusCode(200);
            Boolean approved = req.getMethod() == 'GET';
            String status = approved ? 'approved' : 'pending';
            res.setBody(
                '{"id":12345,"status":"' +
                    status +
                    '","transaction_amount":10,' +
                    '"point_of_interaction":{"transaction_data":{"qr_code":"000201pix-demo","qr_code_base64":"abc"}}}'
            );
            return res;
        }
    }

    private class MercadoPagoApprovedCreateMock implements HttpCalloutMock {
        public HTTPResponse respond(HTTPRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setStatusCode(200);
            res.setBody(
                '{"id":99901,"status":"approved","transaction_amount":10,' +
                    '"point_of_interaction":{"transaction_data":{"qr_code":"000201pix-demo","qr_code_base64":"abc"}}}'
            );
            return res;
        }
    }
}
