public without sharing class PixReconcileService {
    public static Pix_Charge__c syncCharge(Id chargeId) {
        Pix_Charge__c charge = loadCharge(chargeId);
        assertCanEdit(charge);
        return syncLoaded(charge);
    }

    // Internal entry point for the trusted webhook queueable; never expose as AuraEnabled.
    public static Pix_Charge__c syncChargeSystem(Id chargeId) {
        Pix_Charge__c charge = loadCharge(chargeId);
        if (charge == null) {
            throw new PixChargeService.PixException('PIX charge not found.');
        }
        return syncLoaded(charge);
    }

    public static Pix_Charge__c simulateMockPayment(Id chargeId) {
        Pix_Charge__c charge = loadCharge(chargeId);
        assertCanEdit(charge);
        if (charge.Provider__c != 'Mock') {
            throw new PixChargeService.PixException('Simulate payment is only available for Mock provider.');
        }
        if (charge.Status__c != 'Pending') {
            throw new PixChargeService.PixException('Only pending charges can be simulated.');
        }
        if (charge.ExpiresAt__c != null && charge.ExpiresAt__c <= Datetime.now()) {
            throw new PixChargeService.PixException('Expired charges cannot be simulated.');
        }
        if (PixProviderFactory.getProvider().getName() != 'Mock') {
            throw new PixChargeService.PixException('Simulate payment is only available while Mock is active.');
        }
        MockPixProvider.markPaid(charge.ProviderPaymentId__c);
        return syncLoaded(charge);
    }

    private static Pix_Charge__c syncLoaded(Pix_Charge__c charge) {
        if (String.isBlank(charge.ProviderPaymentId__c)) {
            throw new PixChargeService.PixException('PIX charge has no provider payment id.');
        }
        IPixProvider provider = PixProviderFactory.fromName(charge.Provider__c);
        PixProviderResult remote;
        try {
            remote = provider.fetchStatus(charge.ProviderPaymentId__c);
        } catch (Exception e) {
            remote = new PixProviderResult();
            remote.providerPaymentId = charge.ProviderPaymentId__c;
            remote.errorMessage = String.isBlank(e.getMessage())
                ? 'Provider status check failed.'
                : e.getMessage();
        }
        return applyResult(charge, remote);
    }

    private static void assertCanEdit(Pix_Charge__c charge) {
        if (charge == null || !PixChargeService.canEditOpportunity(charge.Opportunity__c)) {
            throw new PixChargeService.PixException('PIX charge not found or access denied.');
        }
    }

    public static Pix_Charge__c applyResult(Pix_Charge__c charge, PixProviderResult remote) {
        if (remote == null) {
            return charge;
        }
        Pix_Charge__c current = lockCharge(charge.Id);
        if (current == null) {
            throw new PixChargeService.PixException('PIX charge not found.');
        }

        if (!String.isBlank(remote.errorMessage)) {
            if (current.Status__c != charge.Status__c) {
                return current;
            }
            if (current.Status__c == 'Divergent' || current.Status__c == 'PartiallyRefunded') {
                return current;
            }
            current.LastError__c = remote.errorMessage;
            if (remote.status == 'Failed' && !isProtectedStatus(current.Status__c)) {
                current.Status__c = 'Failed';
            }
            update as system current;
            return loadCharge(current.Id);
        }

        if (remote.status == 'PartiallyRefunded') {
            if (
                current.Status__c == 'Divergent' ||
                current.Status__c == 'Refunded' ||
                current.Status__c == 'ChargedBack'
            ) {
                return current;
            }
            current.Status__c = 'PartiallyRefunded';
            current.LastError__c =
                'Payment partially refunded: ' +
                (remote.refundedAmount == null
                    ? 'unknown amount'
                    : String.valueOf(remote.refundedAmount)) +
                ' of ' +
                current.Amount__c;
            update as system current;
        } else if (remote.status == 'Paid') {
            if (isProtectedStatus(current.Status__c) && current.Status__c != 'Paid') {
                return current;
            }
            if (remote.paidAmount != null && remote.paidAmount != current.Amount__c) {
                current.Status__c = 'Divergent';
                current.LastError__c =
                    'Paid amount ' +
                    remote.paidAmount +
                    ' differs from charge ' +
                    current.Amount__c;
                update as system current;
                return loadCharge(current.Id);
            }
            markPaid(current, remote);
        } else if (remote.status == 'Refunded' || remote.status == 'ChargedBack') {
            if (current.Status__c == 'Divergent') {
                return current;
            }
            current.Status__c = remote.status;
            current.LastError__c = null;
            update as system current;
        } else if (remote.status == 'Expired' || remote.status == 'Failed' || remote.status == 'Pending') {
            // Do not let a slow, stale response overwrite a newer terminal state.
            if (current.Status__c != charge.Status__c || isProtectedStatus(current.Status__c)) {
                return current;
            }
            current.Status__c = remote.status;
            current.LastError__c = null;
            if (!String.isBlank(remote.copyPaste)) {
                current.CopyPaste__c = remote.copyPaste;
            }
            if (!String.isBlank(remote.qrBase64)) {
                current.QrBase64__c = remote.qrBase64;
            }
            update as system current;
        }
        return loadCharge(current.Id);
    }

    private static Boolean isProtectedStatus(String status) {
        return (
            status == 'Paid' ||
            status == 'Refunded' ||
            status == 'ChargedBack' ||
            status == 'PartiallyRefunded' ||
            status == 'Divergent'
        );
    }

    private static Pix_Charge__c lockCharge(Id chargeId) {
        List<Pix_Charge__c> rows = [
            SELECT
                Id,
                Name,
                Amount__c,
                Status__c,
                CopyPaste__c,
                QrBase64__c,
                Provider__c,
                ProviderPaymentId__c,
                EndToEndId__c,
                ExpiresAt__c,
                PaidAt__c,
                LastError__c,
                Opportunity__c
            FROM Pix_Charge__c
            WHERE Id = :chargeId
            WITH SYSTEM_MODE
            LIMIT 1
            FOR UPDATE
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    private static Pix_Charge__c loadCharge(Id chargeId) {
        List<Pix_Charge__c> rows = [
            SELECT
                Id,
                Name,
                Amount__c,
                Status__c,
                CopyPaste__c,
                QrBase64__c,
                Provider__c,
                ProviderPaymentId__c,
                EndToEndId__c,
                ExpiresAt__c,
                PaidAt__c,
                LastError__c,
                Opportunity__c
            FROM Pix_Charge__c
            WHERE Id = :chargeId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    private static Opportunity lockOpportunity(Id opportunityId) {
        List<Opportunity> rows = [
            SELECT Id, Amount
            FROM Opportunity
            WHERE Id = :opportunityId
            WITH SYSTEM_MODE
            LIMIT 1
            FOR UPDATE
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    private static void markPaid(Pix_Charge__c charge, PixProviderResult remote) {
        String eventId = String.isBlank(remote.rawEventId)
            ? charge.ProviderPaymentId__c
            : remote.rawEventId;

        List<Pix_Transaction__c> existing = [
            SELECT Id
            FROM Pix_Transaction__c
            WHERE ExternalEventId__c = :eventId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (!existing.isEmpty() && charge.Status__c == 'Paid') {
            if (charge.LastError__c != null) {
                charge.LastError__c = null;
                update as system charge;
            }
            return;
        }

        Opportunity opp;
        if (charge.Opportunity__c != null) {
            opp = lockOpportunity(charge.Opportunity__c);
            if (opp == null) {
                charge.Status__c = 'Divergent';
                charge.LastError__c = 'PIX charge points to a missing Opportunity.';
                update as system charge;
                return;
            }
            if (opp.Amount != charge.Amount__c) {
                charge.Status__c = 'Divergent';
                charge.LastError__c =
                    'Opportunity amount ' +
                    opp.Amount +
                    ' differs from charge ' +
                    charge.Amount__c;
                update as system charge;
                return;
            }

            List<Pix_Charge__c> otherPaid = [
                SELECT Id
                FROM Pix_Charge__c
                WHERE Opportunity__c = :charge.Opportunity__c AND Id != :charge.Id AND Status__c = 'Paid'
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            if (!otherPaid.isEmpty()) {
                charge.Status__c = 'Divergent';
                charge.LastError__c = 'Another PIX charge is already paid for this Opportunity.';
                update as system charge;
                return;
            }
        }

        charge.Status__c = 'Paid';
        charge.PaidAt__c = remote.paidAt != null ? remote.paidAt : Datetime.now();
        charge.EndToEndId__c = remote.endToEndId;
        charge.LastError__c = null;
        update as system charge;

        if (existing.isEmpty()) {
            Pix_Transaction__c txn = new Pix_Transaction__c(
                Pix_Charge__c = charge.Id,
                Amount__c = charge.Amount__c,
                EndToEndId__c = remote.endToEndId,
                ExternalEventId__c = eventId
            );
            insert as system txn;
        }

        if (opp != null) {
            opp.StageName = 'Closed Won';
            update as system opp;
        }
    }
}
