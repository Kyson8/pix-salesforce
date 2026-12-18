public class PixProviderResult {
    public String providerPaymentId;
    public String copyPaste;
    public String qrBase64;
    public String status;
    public Datetime expiresAt;
    public String endToEndId;
    public Datetime paidAt;
    public Decimal paidAmount;
    public Decimal refundedAmount;
    public String rawEventId;
    public String errorMessage;

    public static PixProviderResult pending(
        String providerPaymentId,
        String copyPaste,
        String qrBase64,
        Datetime expiresAt
    ) {
        PixProviderResult r = new PixProviderResult();
        r.providerPaymentId = providerPaymentId;
        r.copyPaste = copyPaste;
        r.qrBase64 = qrBase64;
        r.status = 'Pending';
        r.expiresAt = expiresAt;
        return r;
    }
}
