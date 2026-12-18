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

        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, pendingBody(12345, 10)));
        Test.startTest();
        Pix_Charge__c charge = PixChargeService.createForOpportunity(opp.Id);
        Test.stopTest();

        System.assertEquals('MercadoPago', charge.Provider__c);
        System.assertEquals('Pending', charge.Status__c);
        System.assert(charge.CopyPaste__c != null && charge.CopyPaste__c.contains('pix'));
    }

    @IsTest
    static void mercadoPagoSyncMarksPaid() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Pending');

        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, approvedBody(12345, 10)));
        Test.startTest();
        Pix_Charge__c synced = PixReconcileService.syncCharge(charge.Id);
        Test.stopTest();
        System.assertEquals('Paid', synced.Status__c);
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
        PixProviderResult first = provider.createCharge(10, 'PIX Test', 'opp-0');
        PixProviderResult second = provider.createCharge(10, 'PIX Test', 'opp-0');

        System.assertEquals(first.providerPaymentId, second.providerPaymentId);
        System.assertNotEquals(
            first.providerPaymentId,
            provider.createCharge(10, 'PIX Test', 'opp-1').providerPaymentId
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
        insertCharge(otherOpp.Id, 10, 'MercadoPago', '999', 'Expired');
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
        Pix_Charge__c expired = insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Expired');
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
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Pending');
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
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Pending');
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
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Pending');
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
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Pending');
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
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Paid');
        charge.PaidAt__c = Datetime.now();
        update as system charge;
        Pix_Transaction__c txn = new Pix_Transaction__c(
            Pix_Charge__c = charge.Id,
            Amount__c = 10,
            ExternalEventId__c = '12345'
        );
        insert as system txn;
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, '{"id":12345,"status":"refunded","transaction_amount":10}'));

        Test.startTest();
        Pix_Charge__c refunded = PixReconcileService.syncCharge(charge.Id);
        Test.stopTest();

        System.assertEquals('Refunded', refunded.Status__c);
        System.assertEquals('Refunded', MercadoPagoPixProvider.parsePayment('{"id":1,"status":"refunded"}').status);
        System.assertEquals('ChargedBack', MercadoPagoPixProvider.parsePayment('{"id":1,"status":"charged_back"}').status);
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

        PixProviderResult approved = MercadoPagoPixProvider.parsePayment(
            '{"id":12345,"status":"approved","transaction_amount":10,' +
                '"date_approved":"2024-01-01T12:00:00.000-04:00"}'
        );
        System.assertEquals(expected, approved.paidAt);

        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Pending');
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
        System.assertEquals('777', nextAttempt.ProviderPaymentId__c);
    }

    @IsTest
    static void partialRefundIsMappedAndApplied() {
        Opportunity opp = newOpportunity(10);
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Paid');
        charge.PaidAt__c = Datetime.now();
        update as system charge;
        Pix_Transaction__c txn = new Pix_Transaction__c(
            Pix_Charge__c = charge.Id,
            Amount__c = 10,
            ExternalEventId__c = '12345'
        );
        insert as system txn;
        String body =
            '{"id":12345,"status":"approved","status_detail":"partially_refunded",' +
            '"transaction_amount":10,"transaction_amount_refunded":2.5}';
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, body));

        Test.startTest();
        Pix_Charge__c partial = PixReconcileService.syncCharge(charge.Id);
        Test.stopTest();

        System.assertEquals('PartiallyRefunded', partial.Status__c);
        System.assert(partial.LastError__c.contains('2.5'));
        PixProviderResult parsed = MercadoPagoPixProvider.parsePayment(body);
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
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Pending');
        PixProviderResult paidLess = MercadoPagoPixProvider.parsePayment(
            '{"id":12345,"status":"approved","transaction_amount":9}'
        );
        Pix_Charge__c divergent = PixReconcileService.applyResult(charge, paidLess);
        System.assertEquals('Divergent', divergent.Status__c);
        String reason = divergent.LastError__c;

        PixProviderResult refund = new PixProviderResult();
        refund.status = 'Refunded';
        refund.rawEventId = '12345';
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
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Pending');
        opp.Amount = 12;
        update opp;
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
        Pix_Charge__c charge = insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Paid');
        charge.PaidAt__c = Datetime.now();
        update as system charge;
        Pix_Transaction__c txn = new Pix_Transaction__c(
            Pix_Charge__c = charge.Id,
            Amount__c = 10,
            ExternalEventId__c = '12345'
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
    static void webhookRejectsMissingPaymentId() {
        RestContext.request = new RestRequest();
        RestContext.request.requestBody = Blob.valueOf('not-json');
        RestContext.response = new RestResponse();

        PixWebhookRest.handlePost();

        System.assertEquals(400, RestContext.response.statusCode);
    }

    @IsTest
    static void webhookIgnoresUnknownPaymentId() {
        RestContext.request = new RestRequest();
        RestContext.request.requestBody = Blob.valueOf('{"data":{"id":"does-not-exist"}}');
        RestContext.response = new RestResponse();

        PixWebhookRest.handlePost();

        System.assertEquals(202, RestContext.response.statusCode);
        System.assert(RestContext.response.responseBody.toString().contains('ignored'));
    }

    @IsTest
    static void webhookReadsQueryParamAndRootId() {
        RestContext.request = new RestRequest();
        RestContext.request.params.put('data.id', 'unknown');
        RestContext.response = new RestResponse();
        PixWebhookRest.handlePost();
        System.assertEquals(202, RestContext.response.statusCode);

        RestContext.request = new RestRequest();
        RestContext.request.requestBody = Blob.valueOf('{"id":"unknown"}');
        RestContext.response = new RestResponse();
        PixWebhookRest.handlePost();
        System.assertEquals(202, RestContext.response.statusCode);
    }

    @IsTest
    static void webhookQueuesKnownPayment() {
        Opportunity opp = newOpportunity(10);
        insertCharge(opp.Id, 10, 'MercadoPago', '12345', 'Pending');
        RestContext.request = new RestRequest();
        RestContext.request.requestBody = Blob.valueOf('{"data":{"id":12345}}');
        RestContext.response = new RestResponse();
        Test.setMock(HttpCalloutMock.class, new JsonHttpMock(200, pendingBody(12345, 10)));

        Test.startTest();
        PixWebhookRest.handlePost();
        System.assertEquals(200, RestContext.response.statusCode);
        System.assert(RestContext.response.responseBody.toString().contains('queued'));
        Test.stopTest();
    }

    private static Opportunity newOpportunity(Decimal amount) {
        Opportunity opp = new Opportunity(
            Name = 'PIX Test',
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(7),
            Amount = amount
        );
        insert opp;
        return opp;
    }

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

    private static String pendingBody(Integer paymentId, Decimal amount) {
        return '{"id":' +
            paymentId +
            ',"status":"pending","transaction_amount":' +
            amount +
            ',"point_of_interaction":{"transaction_data":{"qr_code":"000201pix-demo","qr_code_base64":"abc"}}}';
    }

    private static String approvedBody(Integer paymentId, Decimal amount) {
        return '{"id":' +
            paymentId +
            ',"status":"approved","transaction_amount":' +
            amount +
            ',"point_of_interaction":{"transaction_data":{"qr_code":"000201pix-demo","qr_code_base64":"abc"}}}';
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
                res.setBody('{"id":12345,"status":"refunded","transaction_amount":10}');
            }
            return res;
        }
    }
}
