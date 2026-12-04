public interface IPixProvider {
    String getName();
    PixProviderResult createCharge(Decimal amount, String description, String idempotencyKey);
    PixProviderResult fetchStatus(String providerPaymentId);
}
