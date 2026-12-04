public class PixReconcileQueueable implements Queueable, Database.AllowsCallouts {
    private final Id chargeId;

    public PixReconcileQueueable(Id chargeId) {
        this.chargeId = chargeId;
    }

    public void execute(QueueableContext ctx) {
        PixReconcileService.syncCharge(chargeId);
    }
}
