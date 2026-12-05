public with sharing class PixChargeService {
    public class PixException extends Exception {
    }

    public static Pix_Charge__c createForOpportunity(Id opportunityId) {
        Opportunity opp = [
            SELECT Id, Name, Amount, StageName
            FROM Opportunity
            WHERE Id = :opportunityId
            LIMIT 1
        ];
        if (opp.Amount == null || opp.Amount <= 0) {
            throw new PixException('Opportunity Amount must be greater than zero.');
        }

        IPixProvider provider = PixProviderFactory.getProvider();
        // COUNT is only a PSP hint; local truth is ProviderPaymentId after the callout.
        String idempotencyKey = buildIdempotencyKey(opportunityId);
        PixProviderResult result = provider.createCharge(
            opp.Amount,
            'Opportunity ' + opp.Name,
            idempotencyKey
        );

        if (!String.isBlank(result.providerPaymentId)) {
            Pix_Charge__c existing = findByProviderPayment(
                provider.getName(),
                result.providerPaymentId
            );
            if (existing != null) {
                if (result.status == 'Paid' && existing.Status__c != 'Paid') {
                    return PixReconcileService.applyResult(existing, result);
                }
                return existing;
            }
        }

        Pix_Charge__c charge = new Pix_Charge__c(
            Opportunity__c = opp.Id,
            Amount__c = opp.Amount,
            Provider__c = provider.getName(),
            Status__c = String.isBlank(result.status) ? 'Pending' : result.status,
            CopyPaste__c = result.copyPaste,
            QrBase64__c = result.qrBase64,
            ProviderPaymentId__c = result.providerPaymentId,
            ExpiresAt__c = result.expiresAt,
            LastError__c = result.errorMessage
        );
        if (charge.Status__c == 'Failed') {
            insert charge;
            throw new PixException(result.errorMessage);
        }
        // Persist first; if provider already returned Paid, settle via the same path as sync.
        if (charge.Status__c == 'Paid') {
            charge.Status__c = 'Pending';
        }
        insert charge;
        if (result.status == 'Paid') {
            return PixReconcileService.applyResult(charge, result);
        }
        return getLatestForOpportunity(opportunityId);
    }

    private static String buildIdempotencyKey(Id opportunityId) {
        Integer attempt = [
            SELECT COUNT()
            FROM Pix_Charge__c
            WHERE Opportunity__c = :opportunityId
        ];
        return String.valueOf(opportunityId) + '-' + String.valueOf(attempt);
    }

    private static Pix_Charge__c findByProviderPayment(String providerName, String providerPaymentId) {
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
            WHERE Provider__c = :providerName AND ProviderPaymentId__c = :providerPaymentId
            ORDER BY CreatedDate ASC
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    public static Pix_Charge__c getLatestForOpportunity(Id opportunityId) {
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
            WHERE Opportunity__c = :opportunityId
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }
}
