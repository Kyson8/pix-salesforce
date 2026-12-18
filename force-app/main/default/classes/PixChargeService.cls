public without sharing class PixChargeService {
    public class PixException extends Exception {
    }

    public static Pix_Charge__c createForOpportunity(Id opportunityId) {
        List<Opportunity> opportunities = [
            SELECT Id, Name, Amount, StageName, IsClosed, ContactId
            FROM Opportunity
            WHERE Id = :opportunityId
            WITH USER_MODE
            LIMIT 1
            FOR UPDATE
        ];
        if (opportunities.isEmpty()) {
            throw new PixException('Opportunity not found or access denied.');
        }
        Opportunity opp = opportunities[0];
        if (!canEditOpportunity(opportunityId)) {
            throw new PixException('You do not have edit access to this Opportunity.');
        }
        if (opp.IsClosed) {
            throw new PixException('Cannot create a PIX charge for a closed Opportunity.');
        }
        if (opp.Amount == null || opp.Amount <= 0) {
            throw new PixException('Opportunity Amount must be greater than zero.');
        }

        IPixProvider provider = PixProviderFactory.getProvider();
        // The Opportunity lock also covers the PSP call, so no other create can pass this check.
        String idempotencyKey = buildIdempotencyKey(opportunityId);
        Pix_Charge__c blocking = findBlockingCharge(opportunityId, provider.getName());
        if (blocking != null) {
            return blocking;
        }

        PixPayer payer = loadPayer(opp.ContactId);
        PixProviderResult result = provider.createCharge(
            opp.Amount,
            'Opportunity ' + opp.Name,
            idempotencyKey,
            payer
        );

        if (!String.isBlank(result.providerPaymentId)) {
            Pix_Charge__c existing = findByProviderPayment(
                provider.getName(),
                result.providerPaymentId
            );
            if (existing != null) {
                return reuseExisting(existing, opp.Id, result);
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
            insert as system charge;
            return loadCharge(charge.Id);
        }
        // Persist first; if provider already returned Paid, settle via the same path as sync.
        if (charge.Status__c == 'Paid') {
            charge.Status__c = 'Pending';
        }
        try {
            insert as system charge;
        } catch (DmlException e) {
            if (
                e.getDmlType(0) == StatusCode.DUPLICATE_VALUE &&
                !String.isBlank(result.providerPaymentId)
            ) {
                Pix_Charge__c existing = findByProviderPayment(
                    provider.getName(),
                    result.providerPaymentId
                );
                if (existing != null) {
                    return reuseExisting(existing, opp.Id, result);
                }
            }
            throw e;
        }
        if (result.status == 'Paid') {
            return PixReconcileService.applyResult(charge, result);
        }
        return loadCharge(charge.Id);
    }

    private static Pix_Charge__c reuseExisting(
        Pix_Charge__c existing,
        Id opportunityId,
        PixProviderResult result
    ) {
        if (existing.Opportunity__c != opportunityId) {
            throw new PixException('Provider payment already belongs to another Opportunity.');
        }
        if (result.status == 'Paid' && existing.Status__c != 'Paid') {
            return PixReconcileService.applyResult(existing, result);
        }
        return existing;
    }

    private static String buildIdempotencyKey(Id opportunityId) {
        Integer attempt = [
            SELECT COUNT()
            FROM Pix_Charge__c
            WHERE Opportunity__c = :opportunityId
            WITH SYSTEM_MODE
        ];
        return String.valueOf(opportunityId) + '-' + String.valueOf(attempt);
    }

    /**
     * Payer data belongs to the Opportunity Contact, never to the Salesforce user
     * generating the charge. The explicit access check was already done on the Opportunity.
     */
    private static PixPayer loadPayer(Id contactId) {
        if (contactId == null) {
            return null;
        }
        List<Contact> rows = [
            SELECT Email, FirstName, LastName, Pix_Document__c
            FROM Contact
            WHERE Id = :contactId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return rows.isEmpty() ? null : PixPayer.fromContact(rows[0]);
    }

    private static Pix_Charge__c findBlockingCharge(Id opportunityId, String providerName) {
        Datetime now = Datetime.now();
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
            WHERE
                Opportunity__c = :opportunityId
                AND Status__c NOT IN ('Expired', 'Failed')
                AND (Status__c NOT IN ('Draft', 'Pending') OR ExpiresAt__c = null OR ExpiresAt__c > :now)
                AND (Provider__c = :providerName OR Provider__c != 'Mock')
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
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
            WITH SYSTEM_MODE
            ORDER BY CreatedDate ASC
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    public static Pix_Charge__c getLatestForOpportunity(Id opportunityId) {
        if (opportunityId == null || !canReadOpportunity(opportunityId)) {
            return null;
        }
        return latestCharge(opportunityId);
    }

    private static Pix_Charge__c latestCharge(Id opportunityId) {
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
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC, Id DESC
            LIMIT 1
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

    private static Boolean canReadOpportunity(Id opportunityId) {
        return ![SELECT Id FROM Opportunity WHERE Id = :opportunityId WITH USER_MODE LIMIT 1]
        .isEmpty();
    }

    public static Boolean canEditOpportunity(Id opportunityId) {
        if (opportunityId == null) {
            return false;
        }
        List<UserRecordAccess> rows = [
            SELECT RecordId, HasEditAccess
            FROM UserRecordAccess
            WHERE UserId = :UserInfo.getUserId() AND RecordId = :opportunityId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return !rows.isEmpty() && rows[0].HasEditAccess;
    }
}
