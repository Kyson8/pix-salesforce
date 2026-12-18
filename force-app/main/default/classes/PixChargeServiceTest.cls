@IsTest
private class PixChargeServiceTest {
    @TestSetup
    static void setupLimitedUser() {
        List<Profile> profiles = [
            SELECT Id
            FROM Profile
            WHERE Name IN ('Standard User', 'Usuário Padrão')
            LIMIT 1
        ];
        if (profiles.isEmpty()) {
            profiles = [
                SELECT Id
                FROM Profile
                WHERE
                    UserType = 'Standard'
                    AND UserLicense.Name = 'Salesforce'
                    AND PermissionsApiEnabled = true
                    AND PermissionsModifyAllData = false
                    AND PermissionsViewAllData = false
                ORDER BY Name
                LIMIT 1
            ];
        }
        System.assert(!profiles.isEmpty(), 'A standard non-admin profile is required.');
        User user = new User(
            Alias = 'pixusr',
            Email = 'pix.test@example.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'PIX Test',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = profiles[0].Id,
            TimeZoneSidKey = 'America/Sao_Paulo',
            UserName = 'pix.test.' + String.valueOf(DateTime.now().getTime()) + '@example.com'
        );
        insert user;
        PermissionSet permissionSet = [SELECT Id FROM PermissionSet WHERE Name = 'Pix_User' LIMIT 1];
        insert new PermissionSetAssignment(AssigneeId = user.Id, PermissionSetId = permissionSet.Id);
    }

    @IsTest
    static void mockCreateAndSimulatePayment() {
        Opportunity opp = newOpportunity(150.50);
        System.assertEquals('Mock', PixChargeController.getActiveProvider());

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
            [SELECT COUNT() FROM Pix_Transaction__c WHERE Pix_Charge__c = :charge.Id WITH SYSTEM_MODE]
        );

        // Idempotent second sync; simulating again must not work after settlement.
        Pix_Charge__c again = PixChargeController.syncCharge(charge.Id);
        System.assertEquals('Paid', again.Status__c);
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Pix_Transaction__c WHERE Pix_Charge__c = :charge.Id WITH SYSTEM_MODE]
        );
        try {
            PixReconcileService.simulateMockPayment(charge.Id);
            System.assert(false, 'A paid charge must not be simulated again.');
        } catch (PixChargeService.PixException expected) {
            System.assert(expected.getMessage().contains('pending'));
        }
    }

    @IsTest
    static void mercadoPagoCreateUsesCallout() {
        Opportunity opp = newOpportunity(10);
        saveSettings('MercadoPago');

        CapturingHttpMock mock = new CapturingHttpMock(201, pendingBody(12345, 10));
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        Pix_Charge__c charge = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertEquals('MercadoPago', charge.Provider__c);
        System.assertEquals('Pending', charge.Status__c);
        System.assertEquals('ORD12345', charge.ProviderPaymentId__c);
        System.assert(charge.CopyPaste__c != null && charge.CopyPaste__c.contains('pix'));
        System.assertEquals('POST', mock.request.getMethod());
        System.assertEquals('callout:MercadoPago/v1/orders', mock.request.getEndpoint());
        System.assertEquals(
            opp.Id + '-0',
            mock.request.getHeader('X-Idempotency-Key')
        );

        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(
            mock.request.getBody()
        );
        System.assertEquals('online', body.get('type'));
        System.assertEquals('automatic', body.get('processing_mode'));
        System.assertEquals('10.00', body.get('total_amount'));
        System.assertEquals(opp.Id + '-0', body.get('external_reference'));
        Map<String, Object> transactions = (Map<String, Object>) body.get('transactions');
        List<Object> payments = (List<Object>) transactions.get('payments');
        System.assertEquals(1, payments.size());
        Map<String, Object> payment = (Map<String, Object>) payments[0];
        System.assertEquals('10.00', payment.get('amount'));
        Map<String, Object> paymentMethod = (Map<String, Object>) payment.get('payment_method');
        System.assertEquals('pix', paymentMethod.get('id'));
        System.assertEquals('bank_transfer', paymentMethod.get('type'));

        Map<String, Object> payer = (Map<String, Object>) body.get('payer');
        Contact contact = [SELECT Email FROM Contact WHERE Id = :opp.ContactId LIMIT 1];
        System.assertEquals(contact.Email, payer.get('email'));
        System.assertNotEquals(UserInfo.getUserEmail(), payer.get('email'));
        System.assertEquals('Ana', payer.get('first_name'));
        System.assertEquals('Pagadora', payer.get('last_name'));
        Map<String, Object> identification = (Map<String, Object>) payer.get('identification');
        System.assertEquals('CPF', identification.get('type'));
        System.assertEquals('52998224725', identification.get('number'));
    }

    @IsTest
    static void mercadoPagoAcceptsCnpjPayerFromContact() {
        Opportunity opp = newOpportunity(10);
        Contact contact = [SELECT Id, Email FROM Contact WHERE Id = :opp.ContactId LIMIT 1];
        contact.Pix_Document__c = '11.222.333/0001-81';
        update as system contact;
        saveSettings('MercadoPago');
        CapturingHttpMock mock = new CapturingHttpMock(201, pendingBody(12345, 10));
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(
            mock.request.getBody()
        );
        Map<String, Object> payer = (Map<String, Object>) body.get('payer');
        Map<String, Object> identification = (Map<String, Object>) payer.get('identification');
        System.assertEquals('CNPJ', identification.get('type'));
        System.assertEquals('11222333000181', identification.get('number'));
    }

    @IsTest
    static void mercadoPagoRequiresContactWithEmailBeforeCallout() {
        Opportunity opp = new Opportunity(
            Name = 'PIX sem contato',
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(7),
            Amount = 10
        );
        insert opp;
        saveSettings('MercadoPago');

        Test.startTest();
        try {
            PixChargeService.createForOpportunity(opp.Id);
            System.assert(false, 'Mercado Pago must require an Opportunity Contact with an email.');
        } catch (PixChargeService.PixException expected) {
            System.assert(expected.getMessage().contains('Contact with an email'));
        }
        Test.stopTest();
        System.assertEquals(
            0,
            [SELECT COUNT() FROM Pix_Charge__c WHERE Opportunity__c = :opp.Id WITH SYSTEM_MODE]
        );
    }

    @IsTest
    static void mercadoPagoRejectsInvalidDocumentBeforeCallout() {
        Opportunity opp = newOpportunity(10);
        Contact contact = [SELECT Id FROM Contact WHERE Id = :opp.ContactId LIMIT 1];
        contact.Pix_Document__c = '123.456.789-0';
        update as system contact;
        saveSettings('MercadoPago');

        Test.startTest();
        try {
            PixChargeService.createForOpportunity(opp.Id);
            System.assert(false, 'An invalid CPF/CNPJ length must be rejected before the callout.');
        } catch (PixChargeService.PixException expected) {
            System.assert(expected.getMessage().contains('11 digits'));
        }
        Test.stopTest();
        System.assertEquals(
            0,
            [SELECT COUNT() FROM Pix_Charge__c WHERE Opportunity__c = :opp.Id WITH SYSTEM_MODE]
        );
    }

    @IsTest
    static void mercadoPagoAcceptsPayerWithoutDocument() {
        Opportunity opp = newOpportunity(10);
        Contact contact = [SELECT Id, Email FROM Contact WHERE Id = :opp.ContactId LIMIT 1];
        contact.Pix_Document__c = null;
        update as system contact;
        saveSettings('MercadoPago');
        CapturingHttpMock mock = new CapturingHttpMock(201, pendingBody(12345, 10));
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(
            mock.request.getBody()
        );
        Map<String, Object> payer = (Map<String, Object>) body.get('payer');
        System.assertEquals(contact.Email, payer.get('email'));
        System.assert(!payer.containsKey('identification'));
    }

    @IsTest
    static void mercadoPagoSyncMarksPaid() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Pending');

        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, approvedBody(12345, 10)));
        Test.startTest();
        Pix_Charge__c synced = PixReconcileService.syncCharge(charge.Id);
        Test.stopTest();
        System.assertEquals('Paid', synced.Status__c);
    }

    @IsTest
    static void mercadoPagoMapsOrderStatuses() {
        System.assertEquals(
            'Pending',
            MercadoPagoPixProvider.parseOrder(
                orderBody(1, 10, 'action_required', 'waiting_transfer', 0)
            ).status
        );
        System.assertEquals(
            'Failed',
            MercadoPagoPixProvider.parseOrder(
                orderBody(2, 10, 'canceled', 'canceled', 0)
            ).status
        );
        System.assertEquals(
            'Expired',
            MercadoPagoPixProvider.parseOrder(
                orderBody(3, 10, 'canceled', 'expired', 0)
            ).status
        );
        System.assertEquals(
            'Expired',
            MercadoPagoPixProvider.parseOrder(
                orderBody(6, 10, 'failed', 'expired', 0)
            ).status
        );
        System.assertEquals(
            'Failed',
            MercadoPagoPixProvider.parseOrder(
                orderBody(4, 10, 'failed', 'high_risk', 0)
            ).status
        );
        PixProviderResult paid = MercadoPagoPixProvider.parseOrder(approvedBody(5, 10));
        System.assertEquals('Paid', paid.status);
        System.assertEquals('E5', paid.endToEndId);
        System.assertEquals('PAY5', paid.rawEventId);
        System.assertNotEquals(null, paid.expiresAt);
    }

    @IsTest
    static void mercadoPagoApprovedAtCreateSettles() {
        Opportunity opp = newOpportunity(10);
        saveSettings('MercadoPago');

        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, approvedBody(99901, 10)));
        Test.startTest();
        Pix_Charge__c charge = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertEquals('Paid', charge.Status__c);
        System.assertNotEquals(null, charge.PaidAt__c);
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Pix_Transaction__c WHERE Pix_Charge__c = :charge.Id WITH SYSTEM_MODE]
        );
        Opportunity updated = [SELECT StageName FROM Opportunity WHERE Id = :opp.Id];
        System.assertEquals('Closed Won', updated.StageName);
    }

    @IsTest
    static void secondGenerateReusesActiveCharge() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c first = PixChargeService.createForOpportunity(opp.Id);

        Test.startTest();
        Pix_Charge__c second = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertEquals(first.Id, second.Id);
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Pix_Charge__c WHERE Opportunity__c = :opp.Id WITH SYSTEM_MODE]
        );
    }

    @IsTest
    static void mockProviderHonorsIdempotencyKey() {
        MockPixProvider provider = new MockPixProvider();
        PixProviderResult first = provider.createCharge(10, 'PIX Test', 'opp-0', null);
        PixProviderResult second = provider.createCharge(10, 'PIX Test', 'opp-0', null);

        System.assertEquals(first.providerPaymentId, second.providerPaymentId);
        System.assertNotEquals(
            first.providerPaymentId,
            provider.createCharge(10, 'PIX Test', 'opp-1', null).providerPaymentId
        );
    }

    @IsTest
    static void providerPaymentIdIsUnique() {
        Opportunity opp = newOpportunity(10);
        insertCharge(opp.Id, 10, 'MercadoPago', 'same-payment', 'Pending');

        try {
            insertCharge(opp.Id, 10, 'MercadoPago', 'same-payment', 'Pending');
            System.assert(false, 'Provider payment id must be unique.');
        } catch (DmlException expected) {
            System.assertEquals(StatusCode.DUPLICATE_VALUE, expected.getDmlType(0));
        }
    }

    @IsTest
    static void closedOpportunityIsRejected() {
        Opportunity opp = new Opportunity(
            Name = 'PIX Closed',
            StageName = 'Closed Lost',
            CloseDate = Date.today().addDays(7),
            Amount = 10
        );
        insert opp;

        try {
            PixChargeService.createForOpportunity(opp.Id);
            System.assert(false, 'A closed Opportunity must not accept a PIX charge.');
        } catch (PixChargeService.PixException expected) {
            System.assert(expected.getMessage().contains('closed'));
        }
        System.assertEquals(
            0,
            [SELECT COUNT() FROM Pix_Charge__c WHERE Opportunity__c = :opp.Id WITH SYSTEM_MODE]
        );
    }

    @IsTest
    static void zeroAmountOpportunityIsRejected() {
        Opportunity opp = newOpportunity(0);

        try {
            PixChargeService.createForOpportunity(opp.Id);
            System.assert(false, 'A zero amount must not create a charge.');
        } catch (PixChargeService.PixException expected) {
            System.assert(expected.getMessage().contains('greater than zero'));
        }
    }

    @IsTest
    static void providerPaymentFromAnotherOpportunityIsRejected() {
        Opportunity opp = newOpportunity(10);
        Opportunity otherOpp = newOpportunity(10);
        insertCharge(otherOpp.Id, 10, 'MercadoPago', 'ORD999', 'Expired');
        saveSettings('MercadoPago');
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, pendingBody(999, 10)));

        Test.startTest();
        try {
            PixChargeService.createForOpportunity(opp.Id);
            System.assert(false, 'A payment from another Opportunity must not be reused.');
        } catch (PixChargeService.PixException expected) {
            System.assert(expected.getMessage().contains('another Opportunity'));
        }
        Test.stopTest();

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Pix_Charge__c WHERE Opportunity__c = :opp.Id WITH SYSTEM_MODE]
        );
    }

    @IsTest
    static void expiredChargeWithSameProviderPaymentIsReused() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c expired = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Expired');
        saveSettings('MercadoPago');
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, pendingBody(12345, 10)));

        Test.startTest();
        Pix_Charge__c reused = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertEquals(expired.Id, reused.Id);
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Pix_Charge__c WHERE Opportunity__c = :opp.Id WITH SYSTEM_MODE]
        );
    }

    @IsTest
    static void transientFetchErrorKeepsPending() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Pending');
        ErrorThenPendingMock mock = new ErrorThenPendingMock();
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        Pix_Charge__c unreachable = PixReconcileService.syncCharge(charge.Id);
        Test.stopTest();
        System.assertEquals('Pending', unreachable.Status__c);
        System.assert(unreachable.LastError__c.contains('503'));
        System.assertEquals(1, mock.callCount);
    }

    @IsTest
    static void queueableRetriesAfterTransientError() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Pending');
        ErrorThenPendingMock mock = new ErrorThenPendingMock();
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        System.AsyncOptions options = new System.AsyncOptions();
        options.MaximumQueueableStackDepth = 5;
        System.enqueueJob(new PixReconcileQueueable(charge.Id), options);
        Test.stopTest();

        Pix_Charge__c current = PixChargeService.getLatestForOpportunity(opp.Id);
        System.assertEquals('Pending', current.Status__c);
        System.assertEquals(null, current.LastError__c);
        System.assertEquals(2, mock.callCount);
    }

    @IsTest
    static void successfulPendingSyncClearsLastError() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Pending');
        charge.LastError__c = 'old error';
        update as system charge;
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, pendingBody(12345, 10)));

        Test.startTest();
        Pix_Charge__c refreshed = PixReconcileService.syncCharge(charge.Id);
        Test.stopTest();

        System.assertEquals('Pending', refreshed.Status__c);
        System.assertEquals(null, refreshed.LastError__c);
    }

    @IsTest
    static void successfulPaidSyncClearsLastError() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = PixChargeService.createForOpportunity(opp.Id);
        Pix_Charge__c paid = PixReconcileService.simulateMockPayment(charge.Id);
        paid.LastError__c = 'old error';
        update as system paid;

        Pix_Charge__c refreshed = PixReconcileService.syncCharge(paid.Id);

        System.assertEquals('Paid', refreshed.Status__c);
        System.assertEquals(null, refreshed.LastError__c);
    }

    @IsTest
    static void stalePendingResultDoesNotDowngradePaid() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c stale = PixChargeService.createForOpportunity(opp.Id);
        Pix_Charge__c paid = PixReconcileService.simulateMockPayment(stale.Id);
        Datetime paidAt = paid.PaidAt__c;

        Test.startTest();
        PixReconcileService.applyResult(
            stale,
            PixProviderResult.pending(stale.ProviderPaymentId__c, stale.CopyPaste__c, null, null)
        );
        Test.stopTest();

        Pix_Charge__c current = PixChargeService.getLatestForOpportunity(opp.Id);
        System.assertEquals('Paid', current.Status__c);
        System.assertEquals(paidAt, current.PaidAt__c);
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Pix_Transaction__c WHERE Pix_Charge__c = :stale.Id WITH SYSTEM_MODE]
        );
        System.assertEquals(
            'Closed Won',
            [SELECT StageName FROM Opportunity WHERE Id = :opp.Id].StageName
        );
    }

    @IsTest
    static void divergentPaymentIsNotSettled() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Pending');
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, approvedBody(12345, 9)));

        Test.startTest();
        Pix_Charge__c result = PixReconcileService.syncCharge(charge.Id);
        Test.stopTest();

        System.assertEquals('Divergent', result.Status__c);
        System.assert(result.LastError__c.contains('differs'));
        System.assertEquals(
            0,
            [SELECT COUNT() FROM Pix_Transaction__c WHERE Pix_Charge__c = :charge.Id WITH SYSTEM_MODE]
        );
        System.assertEquals('Prospecting', [SELECT StageName FROM Opportunity WHERE Id = :opp.Id].StageName);
    }

    @IsTest
    static void paidChargeCanSyncAndDetectRefund() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Paid');
        charge.PaidAt__c = Datetime.now();
        update as system charge;
        Pix_Transaction__c txn = new Pix_Transaction__c(
            Pix_Charge__c = charge.Id,
            Amount__c = 10,
            ExternalEventId__c = 'PAY12345'
        );
        insert as system txn;
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, refundedBody(12345, 10)));

        Test.startTest();
        Pix_Charge__c refunded = PixReconcileService.syncCharge(charge.Id);
        Test.stopTest();

        System.assertEquals('Refunded', refunded.Status__c);
        System.assertEquals('Refunded', MercadoPagoPixProvider.parseOrder(refundedBody(1, 10)).status);
        System.assertEquals(
            'ChargedBack',
            MercadoPagoPixProvider.parseOrder(
                orderBody(1, 10, 'charged_back', 'settled', 10)
            ).status
        );
    }

    @IsTest
    static void providerPaidAtAndTimezoneAreParsed() {
        Datetime expected = Datetime.valueOfGmt('2024-01-01 16:00:00');
        System.assertEquals(
            expected,
            MercadoPagoPixProvider.parseIso('2024-01-01T12:00:00.000-04:00')
        );
        System.assertEquals(
            Datetime.valueOfGmt('2024-01-01 06:30:00'),
            MercadoPagoPixProvider.parseIso('2024-01-01T12:00:00+05:30')
        );
        System.assertEquals(
            expected,
            MercadoPagoPixProvider.parseIso('2024-01-01T16:00:00Z')
        );

        PixProviderResult approved = MercadoPagoPixProvider.parseOrder(approvedBody(12345, 10));
        System.assertEquals(expected, approved.paidAt);

        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Pending');
        Pix_Charge__c paid = PixReconcileService.applyResult(charge, approved);
        System.assertEquals('Paid', paid.Status__c);
        System.assertEquals(expected, paid.PaidAt__c);
    }

    @IsTest
    static void pixUserCanUsePanelButCannotEditFinancialRecords() {
        User pixUser = [SELECT Id FROM User WHERE Alias = 'pixusr' LIMIT 1];
        Opportunity opp = new Opportunity(
            Name = 'PIX Limited User',
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(7),
            Amount = 10,
            OwnerId = pixUser.Id
        );
        insert opp;

        Test.startTest();
        System.runAs(pixUser) {
            Pix_Charge__c charge = PixChargeController.generateCharge(opp.Id);

            try {
                charge.Status__c = 'Paid';
                update charge;
                System.assert(false, 'Pix_User must not edit a charge directly.');
            } catch (Exception expected) {
                System.assert(
                    expected.getMessage().toLowerCase().contains('access') ||
                    expected.getMessage().toLowerCase().contains('insufficient'),
                    'Unexpected error: ' + expected.getMessage()
                );
            }

            Pix_Charge__c paid = PixChargeController.simulatePayment(charge.Id);
            System.assertEquals('Paid', paid.Status__c);
            System.assertEquals(charge.Id, PixChargeController.getLatestCharge(opp.Id).Id);
        }
        Test.stopTest();

        System.assertEquals(
            'Closed Won',
            [SELECT StageName FROM Opportunity WHERE Id = :opp.Id].StageName
        );
    }

    @IsTest
    static void expiredPendingChargeCanBeReplaced() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c expired = insertCharge(opp.Id, 10, 'Mock', 'mock-old', 'Pending');
        expired.ExpiresAt__c = Datetime.now().addMinutes(-1);
        update as system expired;

        try {
            PixReconcileService.simulateMockPayment(expired.Id);
            System.assert(false, 'An expired Mock charge must not be simulated.');
        } catch (PixChargeService.PixException expected) {
            System.assert(expected.getMessage().contains('Expired'));
        }

        Test.startTest();
        Pix_Charge__c replacement = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertNotEquals(expired.Id, replacement.Id);
        System.assertEquals('Pending', replacement.Status__c);
        System.assertEquals(
            2,
            [SELECT COUNT() FROM Pix_Charge__c WHERE Opportunity__c = :opp.Id WITH SYSTEM_MODE]
        );
    }

    @IsTest
    static void providerSwitchAllowsNewMercadoPagoCharge() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c oldMock = insertCharge(opp.Id, 10, 'Mock', 'mock-old', 'Pending');
        oldMock.ExpiresAt__c = Datetime.now().addHours(1);
        update as system oldMock;
        saveSettings('MercadoPago');
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, pendingBody(555, 10)));

        Test.startTest();
        Pix_Charge__c replacement = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertNotEquals(oldMock.Id, replacement.Id);
        System.assertEquals('MercadoPago', replacement.Provider__c);
        System.assertEquals('Pending', replacement.Status__c);
        System.assertEquals(
            2,
            [SELECT COUNT() FROM Pix_Charge__c WHERE Opportunity__c = :opp.Id WITH SYSTEM_MODE]
        );
    }

    @IsTest
    static void failedChargeIsPersisted() {
        Opportunity opp = newOpportunity(10);
        saveSettings('MercadoPago');
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(400, '{"message":"bad request"}'));

        Test.startTest();
        Pix_Charge__c failed = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertNotEquals(null, failed.Id);
        System.assertEquals('Failed', failed.Status__c);
        System.assert(failed.LastError__c.contains('HTTP 400'));
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Pix_Charge__c WHERE Opportunity__c = :opp.Id WITH SYSTEM_MODE]
        );
    }

    @IsTest
    static void mercadoPagoErrorDoesNotPersistRawPayerData() {
        Opportunity opp = newOpportunity(10);
        saveSettings('MercadoPago');
        String responseBody =
            '{"message":"invalid payer","payer":{"email":"private.payer@example.com"},' +
            '"details":"SENSITIVE_RESPONSE_BODY"}';
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(400, responseBody));

        Test.startTest();
        Pix_Charge__c failed = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertEquals('Failed', failed.Status__c);
        System.assert(failed.LastError__c.contains('Mercado Pago HTTP 400'));
        System.assert(failed.LastError__c.contains('invalid payer'));
        System.assert(!failed.LastError__c.contains('private.payer@example.com'));
        System.assert(!failed.LastError__c.contains('SENSITIVE_RESPONSE_BODY'));
    }

    @IsTest
    static void failedChargeDoesNotBlockNewAttempt() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c failed = insertCharge(opp.Id, 10, 'MercadoPago', 'old-attempt', 'Failed');
        saveSettings('MercadoPago');
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, pendingBody(777, 10)));

        Test.startTest();
        Pix_Charge__c nextAttempt = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertNotEquals(failed.Id, nextAttempt.Id);
        System.assertEquals('Pending', nextAttempt.Status__c);
        System.assertEquals('ORD777', nextAttempt.ProviderPaymentId__c);
    }

    @IsTest
    static void partialRefundIsMappedAndApplied() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Paid');
        charge.PaidAt__c = Datetime.now();
        update as system charge;
        Pix_Transaction__c txn = new Pix_Transaction__c(
            Pix_Charge__c = charge.Id,
            Amount__c = 10,
            ExternalEventId__c = 'PAY12345'
        );
        insert as system txn;
        String body = partialRefundBody(12345, 10, 2.5);
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, body));

        Test.startTest();
        Pix_Charge__c partial = PixReconcileService.syncCharge(charge.Id);
        Test.stopTest();

        System.assertEquals('PartiallyRefunded', partial.Status__c);
        System.assert(partial.LastError__c.contains('2.5'));
        PixProviderResult parsed = MercadoPagoPixProvider.parseOrder(body);
        System.assertEquals('PartiallyRefunded', parsed.status);
        System.assertEquals(2.5, parsed.refundedAmount);
        System.assertEquals(
            1,
            [SELECT COUNT() FROM Pix_Transaction__c WHERE Pix_Charge__c = :charge.Id WITH SYSTEM_MODE]
        );
    }

    @IsTest
    static void divergentIsNotOverwrittenByRefundOrStaleError() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Pending');
        PixProviderResult paidLess = MercadoPagoPixProvider.parseOrder(
            orderBody(12345, 9, 'processed', 'accredited', 9)
        );
        Pix_Charge__c divergent = PixReconcileService.applyResult(charge, paidLess);
        System.assertEquals('Divergent', divergent.Status__c);
        String reason = divergent.LastError__c;

        PixProviderResult refund = new PixProviderResult();
        refund.status = 'Refunded';
        refund.rawEventId = 'PAY12345';
        Pix_Charge__c afterRefund = PixReconcileService.applyResult(divergent, refund);
        System.assertEquals('Divergent', afterRefund.Status__c);
        System.assertEquals(reason, afterRefund.LastError__c);

        PixProviderResult transientError = new PixProviderResult();
        transientError.errorMessage = 'HTTP 503';
        Pix_Charge__c afterError = PixReconcileService.applyResult(charge, transientError);
        System.assertEquals('Divergent', afterError.Status__c);
        System.assertEquals(reason, afterError.LastError__c);
    }

    @IsTest
    static void opportunityAmountChangeMakesPaymentDivergent() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Pending');
        opp.Amount = 12;
        update as system opp;
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, approvedBody(12345, 10)));

        Test.startTest();
        Pix_Charge__c result = PixReconcileService.syncCharge(charge.Id);
        Test.stopTest();

        System.assertEquals('Divergent', result.Status__c);
        System.assert(result.LastError__c.contains('Opportunity amount'));
        System.assertEquals(
            0,
            [SELECT COUNT() FROM Pix_Transaction__c WHERE Pix_Charge__c = :charge.Id WITH SYSTEM_MODE]
        );
        System.assertEquals('Prospecting', [SELECT StageName FROM Opportunity WHERE Id = :opp.Id].StageName);
    }

    @IsTest
    static void queueableRetriesTransientErrorOnPaidCharge() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Paid');
        charge.PaidAt__c = Datetime.now();
        update as system charge;
        Pix_Transaction__c txn = new Pix_Transaction__c(
            Pix_Charge__c = charge.Id,
            Amount__c = 10,
            ExternalEventId__c = 'PAY12345'
        );
        insert as system txn;
        ErrorThenRefundedMock mock = new ErrorThenRefundedMock();
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        System.AsyncOptions options = new System.AsyncOptions();
        options.MaximumQueueableStackDepth = 5;
        System.enqueueJob(new PixReconcileQueueable(charge.Id), options);
        Test.stopTest();

        Pix_Charge__c current = PixChargeService.getLatestForOpportunity(opp.Id);
        System.assertEquals('Refunded', current.Status__c);
        System.assertEquals(null, current.LastError__c);
        System.assertEquals(2, mock.callCount);
    }

    @IsTest
    static void opportunityWithChargeCannotBeDeleted() {
        Opportunity opp = newOpportunity(10);
        insertCharge(opp.Id, 10, 'Mock', 'mock-old', 'Pending');

        try {
            delete opp;
            System.assert(false, 'An Opportunity with a PIX charge must not be deleted.');
        } catch (DmlException expected) {
            System.assert(true, 'Delete was blocked.');
        }
    }

    @IsTest
    static void controllerWrapsServiceErrors() {
        Opportunity closedOpp = new Opportunity(
            Name = 'PIX Closed Controller',
            StageName = 'Closed Won',
            CloseDate = Date.today().addDays(7),
            Amount = 10
        );
        insert closedOpp;
        try {
            PixChargeController.generateCharge(closedOpp.Id);
            System.assert(false, 'Expected AuraHandledException.');
        } catch (AuraHandledException expected) {
            // Expected: the controller hides the service exception details.
        }

        Opportunity opp = newOpportunity(10);
        Pix_Charge__c noPaymentId = insertCharge(opp.Id, 10, 'Mock', null, 'Pending');
        try {
            PixChargeController.syncCharge(noPaymentId.Id);
            System.assert(false, 'Expected AuraHandledException.');
        } catch (AuraHandledException expected) {
            // Expected: the controller hides the service exception details.
        }

        Opportunity mockOpp = newOpportunity(10);
        Pix_Charge__c mockCharge = PixChargeService.createForOpportunity(mockOpp.Id);
        PixReconcileService.simulateMockPayment(mockCharge.Id);
        try {
            PixChargeController.simulatePayment(mockCharge.Id);
            System.assert(false, 'Expected AuraHandledException.');
        } catch (AuraHandledException expected) {
            // Expected: the controller hides the service exception details.
        }
    }

    @IsTest
    static void webhookRejectsUnsignedAndTamperedRequests() {
        configureWebhook(TEST_WEBHOOK_SECRET);
        Long now = Datetime.now().getTime();
        String dataId = 'ORD12345';
        String requestId = 'request-123';
        String valid = webhookSignature(requestId, dataId, now, TEST_WEBHOOK_SECRET);

        setWebhookRequest(dataId, null, requestId);
        PixWebhookRest.handlePost();
        System.assertEquals(401, RestContext.response.statusCode);
        System.assert(RestContext.response.responseBody.toString().contains('unauthorized'));

        setWebhookRequest(dataId, 'ts=' + now + ',v1=not-hex', requestId);
        PixWebhookRest.handlePost();
        System.assertEquals(401, RestContext.response.statusCode);

        setWebhookRequest('ORDOTHER', valid, requestId);
        PixWebhookRest.handlePost();
        System.assertEquals(401, RestContext.response.statusCode);

        setWebhookRequest(dataId, valid, 'another-request');
        PixWebhookRest.handlePost();
        System.assertEquals(401, RestContext.response.statusCode);

        setWebhookRequest(dataId, valid, null);
        PixWebhookRest.handlePost();
        System.assertEquals(401, RestContext.response.statusCode);
    }

    @IsTest
    static void webhookRejectsWhenSecretIsMissing() {
        configureWebhook('');
        Long now = Datetime.now().getTime();
        String dataId = 'ORD12345';
        String requestId = 'request-123';
        setWebhookRequest(
            dataId,
            webhookSignature(requestId, dataId, now, TEST_WEBHOOK_SECRET),
            requestId
        );

        PixWebhookRest.handlePost();

        System.assertEquals(401, RestContext.response.statusCode);
    }

    @IsTest
    static void webhookRejectsStaleAndFutureSignatures() {
        configureWebhook(TEST_WEBHOOK_SECRET);
        Long now = Datetime.now().getTime();
        Long stale = now - MercadoPagoPixProvider.WEBHOOK_TOLERANCE_MS - 1;
        Long future = now + MercadoPagoPixProvider.WEBHOOK_TOLERANCE_MS + 60000;
        String dataId = 'ORD12345';
        String requestId = 'request-123';

        String staleSignature = webhookSignature(
            requestId,
            dataId,
            stale,
            TEST_WEBHOOK_SECRET
        );
        String futureSignature = webhookSignature(
            requestId,
            dataId,
            future,
            TEST_WEBHOOK_SECRET
        );
        System.assert(
            !MercadoPagoPixProvider.isWebhookSignatureValid(
                staleSignature,
                requestId,
                dataId,
                TEST_WEBHOOK_SECRET,
                now
            )
        );
        System.assert(
            !MercadoPagoPixProvider.isWebhookSignatureValid(
                futureSignature,
                requestId,
                dataId,
                TEST_WEBHOOK_SECRET,
                now
            )
        );
        String boundarySignature = webhookSignature(
            requestId,
            dataId,
            now - MercadoPagoPixProvider.WEBHOOK_TOLERANCE_MS,
            TEST_WEBHOOK_SECRET
        );
        System.assert(
            MercadoPagoPixProvider.isWebhookSignatureValid(
                boundarySignature,
                requestId,
                dataId,
                TEST_WEBHOOK_SECRET,
                now
            )
        );

        setWebhookRequest(dataId, staleSignature, requestId);
        PixWebhookRest.handlePost();
        System.assertEquals(401, RestContext.response.statusCode);

        setWebhookRequest(dataId, futureSignature, requestId);
        PixWebhookRest.handlePost();
        System.assertEquals(401, RestContext.response.statusCode);
    }

    @IsTest
    static void webhookIgnoresUnknownOrderAfterSignatureCheck() {
        configureWebhook(TEST_WEBHOOK_SECRET);
        Long now = Datetime.now().getTime();
        String dataId = 'does-not-exist';
        String requestId = 'request-unknown';
        setWebhookRequest(
            dataId,
            webhookSignature(requestId, dataId, now, TEST_WEBHOOK_SECRET),
            requestId
        );

        PixWebhookRest.handlePost();

        System.assertEquals(202, RestContext.response.statusCode);
        System.assert(RestContext.response.responseBody.toString().contains('ignored'));
    }

    @IsTest
    static void webhookRejectsMissingOrderIdEvenWithValidSignature() {
        configureWebhook(TEST_WEBHOOK_SECRET);
        Long now = Datetime.now().getTime();
        String requestId = 'request-no-id';
        setWebhookRequest(
            null,
            webhookSignature(requestId, null, now, TEST_WEBHOOK_SECRET),
            requestId
        );

        PixWebhookRest.handlePost();

        System.assertEquals(400, RestContext.response.statusCode);
        System.assert(RestContext.response.responseBody.toString().contains('missing order id'));
    }

    @IsTest
    static void webhookSignatureUsesLowercaseOrderIdAndOptionalRequestId() {
        Long now = Datetime.now().getTime();
        String dataId = 'ORD01ABC';
        String requestId = 'request-abc';
        String signature = webhookSignature(requestId, dataId, now, TEST_WEBHOOK_SECRET);

        System.assert(
            MercadoPagoPixProvider.isWebhookSignatureValid(
                signature,
                requestId,
                dataId,
                TEST_WEBHOOK_SECRET,
                now
            )
        );
        System.assert(
            !MercadoPagoPixProvider.isWebhookSignatureValid(
                signature,
                requestId,
                'ORD01OTHER',
                TEST_WEBHOOK_SECRET,
                now
            )
        );

        String signatureWithoutRequestId = webhookSignature(
            null,
            dataId,
            now,
            TEST_WEBHOOK_SECRET
        );
        System.assert(
            MercadoPagoPixProvider.isWebhookSignatureValid(
                signatureWithoutRequestId,
                null,
                dataId,
                TEST_WEBHOOK_SECRET,
                now
            )
        );
    }

    @IsTest
    static void webhookQueuesKnownOrderAfterSignatureCheck() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', 'ORD12345', 'Pending');
        configureWebhook(TEST_WEBHOOK_SECRET);
        Long now = Datetime.now().getTime();
        String dataId = 'ORD12345';
        String requestId = 'request-known';
        setWebhookRequest(
            dataId,
            webhookSignature(requestId, dataId, now, TEST_WEBHOOK_SECRET),
            requestId
        );
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, pendingBody(12345, 10)));

        Test.startTest();
        PixWebhookRest.handlePost();
        System.assertEquals(200, RestContext.response.statusCode);
        System.assert(RestContext.response.responseBody.toString().contains('queued'));
        Test.stopTest();

        Pix_Charge__c current = [
            SELECT Status__c, LastError__c
            FROM Pix_Charge__c
            WHERE Id = :charge.Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals('Pending', current.Status__c);
        System.assertEquals(null, current.LastError__c);
    }

    private static Opportunity newOpportunity(Decimal amount) {
        contactSequence++;
        Contact contact = new Contact(
            FirstName = 'Ana',
            LastName = 'Pagadora',
            Email = 'ana.pagadora+' + String.valueOf(contactSequence) + '@example.com',
            Pix_Document__c = '529.982.247-25'
        );
        insert as system contact;
        Opportunity opp = new Opportunity(
            Name = 'PIX Test',
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(7),
            Amount = amount,
            ContactId = contact.Id
        );
        insert opp;
        return opp;
    }

    private static Integer contactSequence = 0;

    private static Pix_Charge__c insertCharge(
        Id opportunityId,
        Decimal amount,
        String provider,
        String providerPaymentId,
        String status
    ) {
        Pix_Charge__c charge = new Pix_Charge__c(
            Opportunity__c = opportunityId,
            Amount__c = amount,
            Provider__c = provider,
            ProviderPaymentId__c = providerPaymentId,
            Status__c = status,
            CopyPaste__c = '000201pix-test',
            QrBase64__c = 'abc'
        );
        insert as system charge;
        return charge;
    }

    private static void saveSettings(String provider) {
        upsert new Pix_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Provider__c = provider
        );
    }

    private static void configureWebhook(String secret) {
        upsert new Pix_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Provider__c = 'MercadoPago',
            WebhookSecret__c = secret
        );
    }

    private static final String TEST_WEBHOOK_SECRET = 'test-only-webhook-secret';

    private static String webhookSignature(
        String requestId,
        String dataId,
        Long timestamp,
        String secret
    ) {
        String manifest = '';
        if (!String.isBlank(dataId)) {
            manifest += 'id:' + dataId.toLowerCase() + ';';
        }
        if (!String.isBlank(requestId)) {
            manifest += 'request-id:' + requestId + ';';
        }
        manifest += 'ts:' + timestamp + ';';
        Blob mac = Crypto.generateMac(
            'hmacSHA256',
            Blob.valueOf(manifest),
            Blob.valueOf(secret)
        );
        return 'ts=' + timestamp + ',v1=' + EncodingUtil.convertToHex(mac);
    }

    private static void setWebhookRequest(
        String dataId,
        String signature,
        String requestId
    ) {
        RestContext.request = new RestRequest();
        RestContext.request.httpMethod = 'POST';
        if (dataId != null) {
            RestContext.request.params.put('data.id', dataId);
        }
        if (signature != null) {
            RestContext.request.headers.put('x-signature', signature);
        }
        if (requestId != null) {
            RestContext.request.headers.put('x-request-id', requestId);
        }
        RestContext.response = new RestResponse();
    }

    private static String pendingBody(Integer paymentId, Decimal amount) {
        return orderBody(paymentId, amount, 'action_required', 'waiting_transfer', 0);
    }

    private static String approvedBody(Integer paymentId, Decimal amount) {
        return orderBody(paymentId, amount, 'processed', 'accredited', amount);
    }

    private static String refundedBody(Integer paymentId, Decimal amount) {
        return orderBody(paymentId, amount, 'refunded', 'refunded', amount);
    }

    private static String partialRefundBody(Integer paymentId, Decimal amount, Decimal refunded) {
        Map<String, Object> root = (Map<String, Object>) JSON.deserializeUntyped(
            orderBody(paymentId, amount, 'processed', 'partially_refunded', amount)
        );
        Map<String, Object> transactions = (Map<String, Object>) root.get('transactions');
        transactions.put(
            'refunds',
            new List<Object>{
                new Map<String, Object>{
                    'id' => 'REF-' + paymentId,
                    'status' => 'processed',
                    'amount' => String.valueOf(refunded.setScale(2))
                }
            }
        );
        return JSON.serialize(root);
    }

    private static String orderBody(
        Integer paymentId,
        Decimal amount,
        String status,
        String statusDetail,
        Decimal paidAmount
    ) {
        Map<String, Object> paymentMethod = new Map<String, Object>{
            'id' => 'pix',
            'type' => 'bank_transfer',
            'qr_code' => '000201pix-demo',
            'qr_code_base64' => 'abc',
            'e2e_id' => 'E' + paymentId
        };
        Map<String, Object> payment = new Map<String, Object>{
            'id' => 'PAY' + paymentId,
            'amount' => String.valueOf(amount.setScale(2)),
            'paid_amount' => String.valueOf(paidAmount.setScale(2)),
            'status' => status,
            'status_detail' => statusDetail,
            'payment_method' => paymentMethod,
            'date_of_expiration' => '2099-01-01T12:00:00.000-03:00'
        };
        Map<String, Object> root = new Map<String, Object>{
            'id' => 'ORD' + paymentId,
            'status' => status,
            'status_detail' => statusDetail,
            'total_amount' => String.valueOf(amount.setScale(2)),
            'total_paid_amount' => String.valueOf(paidAmount.setScale(2)),
            'last_updated_date' => '2024-01-01T12:00:00.000-04:00',
            'transactions' => new Map<String, Object>{ 'payments' => new List<Object>{ payment } }
        };
        return JSON.serialize(root);
    }

    private class JsonHttpMock implements HttpCalloutMock {
        private final Integer statusCode;
        private final String body;

        JsonHttpMock(Integer statusCode, String body) {
            this.statusCode = statusCode;
            this.body = body;
        }

        public HTTPResponse respond(HTTPRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setStatusCode(statusCode);
            res.setBody(body);
            return res;
        }
    }

    private class CapturingHttpMock implements HttpCalloutMock {
        private final Integer statusCode;
        private final String body;
        HTTPRequest request;

        CapturingHttpMock(Integer statusCode, String body) {
            this.statusCode = statusCode;
            this.body = body;
        }

        public HTTPResponse respond(HTTPRequest req) {
            this.request = req;
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setStatusCode(statusCode);
            res.setBody(body);
            return res;
        }
    }

    private class ErrorThenPendingMock implements HttpCalloutMock {
        Integer callCount = 0;

        public HTTPResponse respond(HTTPRequest req) {
            callCount++;
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            if (callCount == 1) {
                res.setStatusCode(503);
                res.setBody('{"message":"temporarily unavailable"}');
            } else {
                res.setStatusCode(200);
                res.setBody(pendingBody(12345, 10));
            }
            return res;
        }
    }

    private class ErrorThenRefundedMock implements HttpCalloutMock {
        Integer callCount = 0;

        public HTTPResponse respond(HTTPRequest req) {
            callCount++;
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            if (callCount == 1) {
                res.setStatusCode(503);
                res.setBody('{"message":"temporarily unavailable"}');
            } else {
                res.setStatusCode(200);
                res.setBody(refundedBody(12345, 10));
            }
            return res;
        }
    }
}
