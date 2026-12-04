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
        String idempotencyKey = String.valueOf(opportunityId) + '-' + String.valueOf(Datetime.now().getTime());
        PixProviderResult result = provider.createCharge(
            opp.Amount,
            'Opportunity ' + opp.Name,
            idempotencyKey
        );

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
        insert charge;
        return getLatestForOpportunity(opportunityId);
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
