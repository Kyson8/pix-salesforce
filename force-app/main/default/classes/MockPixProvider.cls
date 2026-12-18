public class MockPixProvider implements IPixProvider {
    @TestVisible
    private static final Map<String, String> MOCK_STATUS = new Map<String, String>();

    public String getName() {
        return 'Mock';
    }

    public PixProviderResult createCharge(
        Decimal amount,
        String description,
        String idempotencyKey,
        PixPayer payer
    ) {
        String paymentId = String.isBlank(idempotencyKey)
            ? 'mock_' + String.valueOf(Crypto.getRandomLong()).replace('-', 'n')
            : 'mock' + idempotencyKey.replaceAll('[^A-Za-z0-9]', '');
        String payload =
            '00020126580014br.gov.bcb.pix0136' +
            paymentId.leftPad(32, '0').right(32) +
            '520400005303986540' +
            formatAmount(amount) +
            '5802BR5913PIX Salesforce6009SAO PAULO62070503***6304ABCD';

        MOCK_STATUS.put(paymentId, 'Pending');
        return PixProviderResult.pending(
            paymentId,
            payload,
            null,
            Datetime.now().addHours(1)
        );
    }

    public PixProviderResult fetchStatus(String providerPaymentId) {
        PixProviderResult r = new PixProviderResult();
        r.providerPaymentId = providerPaymentId;
        r.status = MOCK_STATUS.containsKey(providerPaymentId)
            ? MOCK_STATUS.get(providerPaymentId)
            : 'Pending';
        if (r.status == 'Paid') {
            r.paidAmount = null;
            r.endToEndId = 'E' + providerPaymentId.right(20);
            r.rawEventId = 'mock_event_' + providerPaymentId;
            r.paidAt = Datetime.now();
        }
        return r;
    }

    public static void markPaid(String providerPaymentId) {
        MOCK_STATUS.put(providerPaymentId, 'Paid');
    }

    private static String formatAmount(Decimal amount) {
        String n = String.valueOf(amount.setScale(2));
        String len = String.valueOf(n.length()).leftPad(2, '0');
        return len + n;
    }
}
