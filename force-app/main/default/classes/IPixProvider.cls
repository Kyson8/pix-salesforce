public interface IPixProvider {
    String getName();
    PixProviderResult createCharge(
        Decimal amount,
        String description,
        String idempotencyKey,
        PixPayer payer
    );
    PixProviderResult fetchStatus(String providerPaymentId);
}
