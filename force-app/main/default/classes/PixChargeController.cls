public with sharing class PixChargeController {
    @AuraEnabled
    public static Pix_Charge__c getLatestCharge(Id opportunityId) {
        try {
            return PixChargeService.getLatestForOpportunity(opportunityId);
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled
    public static Pix_Charge__c generateCharge(Id opportunityId) {
        try {
            return PixChargeService.createForOpportunity(opportunityId);
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled
    public static Pix_Charge__c syncCharge(Id chargeId) {
        try {
            return PixReconcileService.syncCharge(chargeId);
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled
    public static Pix_Charge__c simulatePayment(Id chargeId) {
        try {
            return PixReconcileService.simulateMockPayment(chargeId);
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled(cacheable=true)
    public static String getActiveProvider() {
        IPixProvider p = PixProviderFactory.getProvider();
        return p.getName();
    }
}
