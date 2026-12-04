public with sharing class PixReconcileService {
    public static Pix_Charge__c syncCharge(Id chargeId) {
        Pix_Charge__c charge = [
            SELECT
                Id,
                Amount__c,
                Status__c,
                Provider__c,
                ProviderPaymentId__c,
                Opportunity__c,
                EndToEndId__c,
                PaidAt__c
            FROM Pix_Charge__c
            WHERE Id = :chargeId
            LIMIT 1
        ];

        if (charge.Status__c == 'Paid') {
            return charge;
        }

        IPixProvider provider = providerByName(charge.Provider__c);
        PixProviderResult remote = provider.fetchStatus(charge.ProviderPaymentId__c);
        return applyResult(charge, remote);
    }

    public static Pix_Charge__c simulateMockPayment(Id chargeId) {
        Pix_Charge__c charge = [
            SELECT Id, Provider__c, ProviderPaymentId__c, Status__c, Amount__c, Opportunity__c
            FROM Pix_Charge__c
            WHERE Id = :chargeId
            LIMIT 1
        ];
        if (charge.Provider__c != 'Mock') {
            throw new PixChargeService.PixException('Simulate payment is only available for Mock provider.');
        }
        MockPixProvider.markPaid(charge.ProviderPaymentId__c);
        return syncCharge(charge.Id);
    }

    public static Pix_Charge__c applyResult(Pix_Charge__c charge, PixProviderResult remote) {
        if (remote == null) {
            return charge;
        }
        if (!String.isBlank(remote.errorMessage) && remote.status == 'Failed') {
            charge.LastError__c = remote.errorMessage;
            charge.Status__c = 'Failed';
            update charge;
            return charge;
        }

        if (remote.status == 'Paid') {
            if (remote.paidAmount != null && remote.paidAmount != charge.Amount__c) {
                charge.Status__c = 'Divergent';
                charge.LastError__c =
                    'Paid amount ' +
                    remote.paidAmount +
                    ' differs from charge ' +
                    charge.Amount__c;
                update charge;
                return charge;
            }
            markPaid(charge, remote);
        } else if (remote.status == 'Expired' || remote.status == 'Failed' || remote.status == 'Pending') {
            charge.Status__c = remote.status;
            if (!String.isBlank(remote.copyPaste)) {
                charge.CopyPaste__c = remote.copyPaste;
            }
            if (!String.isBlank(remote.qrBase64)) {
                charge.QrBase64__c = remote.qrBase64;
            }
            update charge;
        }
        return [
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
            WHERE Id = :charge.Id
        ];
    }

    private static void markPaid(Pix_Charge__c charge, PixProviderResult remote) {
        String eventId = String.isBlank(remote.rawEventId)
            ? charge.ProviderPaymentId__c
            : remote.rawEventId;

        List<Pix_Transaction__c> existing = [
            SELECT Id
            FROM Pix_Transaction__c
            WHERE ExternalEventId__c = :eventId
            LIMIT 1
        ];
        if (!existing.isEmpty() && charge.Status__c == 'Paid') {
            return;
        }

        charge.Status__c = 'Paid';
        charge.PaidAt__c = Datetime.now();
        charge.EndToEndId__c = remote.endToEndId;
        charge.LastError__c = null;
        update charge;

        if (existing.isEmpty()) {
            insert new Pix_Transaction__c(
                Pix_Charge__c = charge.Id,
                Amount__c = charge.Amount__c,
                EndToEndId__c = remote.endToEndId,
                ExternalEventId__c = eventId
            );
        }

        if (charge.Opportunity__c != null) {
            update new Opportunity(Id = charge.Opportunity__c, StageName = 'Closed Won');
        }
    }

    private static IPixProvider providerByName(String name) {
        if (name == 'MercadoPago') {
            return new MercadoPagoPixProvider();
        }
        return new MockPixProvider();
    }
}
