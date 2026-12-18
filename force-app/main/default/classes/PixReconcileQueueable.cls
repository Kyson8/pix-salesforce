public class PixReconcileQueueable implements Queueable, Database.AllowsCallouts {
    private static final Integer MAX_RETRIES = 3;
    private final Id chargeId;
    private final Integer attempt;

    public PixReconcileQueueable(Id chargeId) {
        this(chargeId, 0);
    }

    private PixReconcileQueueable(Id chargeId, Integer attempt) {
        this.chargeId = chargeId;
        this.attempt = attempt;
    }

    public void execute(QueueableContext ctx) {
        Pix_Charge__c charge = PixReconcileService.syncChargeSystem(chargeId);
        if (
            !String.isBlank(charge.LastError__c) &&
            charge.Status__c != 'Divergent' &&
            charge.Status__c != 'PartiallyRefunded' &&
            attempt < MAX_RETRIES
        ) {
            System.enqueueJob(new PixReconcileQueueable(chargeId, attempt + 1));
        }
    }
}
