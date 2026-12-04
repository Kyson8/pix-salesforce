public class MercadoPagoPixProvider implements IPixProvider {
    private static final String NAMED_CREDENTIAL = 'callout:MercadoPago';

    public String getName() {
        return 'MercadoPago';
    }

    public PixProviderResult createCharge(Decimal amount, String description, String idempotencyKey) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(NAMED_CREDENTIAL + '/v1/payments');
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/json');
        req.setHeader('X-Idempotency-Key', idempotencyKey);
        Map<String, Object> body = new Map<String, Object>{
            'transaction_amount' => amount,
            'description' => description,
            'payment_method_id' => 'pix',
            'payer' => new Map<String, Object>{ 'email' => UserInfo.getUserEmail() }
        };
        req.setBody(JSON.serialize(body));

        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() >= 300) {
            PixProviderResult err = new PixProviderResult();
            err.status = 'Failed';
            err.errorMessage = 'Mercado Pago HTTP ' + res.getStatusCode() + ': ' + res.getBody();
            return err;
        }
        return parsePayment(res.getBody());
    }

    public PixProviderResult fetchStatus(String providerPaymentId) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(NAMED_CREDENTIAL + '/v1/payments/' + EncodingUtil.urlEncode(providerPaymentId, 'UTF-8'));
        req.setMethod('GET');
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() >= 300) {
            PixProviderResult err = new PixProviderResult();
            err.providerPaymentId = providerPaymentId;
            err.status = 'Failed';
            err.errorMessage = 'Mercado Pago HTTP ' + res.getStatusCode() + ': ' + res.getBody();
            return err;
        }
        return parsePayment(res.getBody());
    }

    @TestVisible
    private static PixProviderResult parsePayment(String jsonBody) {
        Map<String, Object> root = (Map<String, Object>) JSON.deserializeUntyped(jsonBody);
        PixProviderResult r = new PixProviderResult();
        r.providerPaymentId = String.valueOf(root.get('id'));
        r.rawEventId = r.providerPaymentId;
        String mpStatus = String.valueOf(root.get('status'));
        r.status = mapStatus(mpStatus);
        if (root.get('transaction_amount') != null) {
            r.paidAmount = Decimal.valueOf(String.valueOf(root.get('transaction_amount')));
        }

        Map<String, Object> poi = (Map<String, Object>) root.get('point_of_interaction');
        if (poi != null) {
            Map<String, Object> tx = (Map<String, Object>) poi.get('transaction_data');
            if (tx != null) {
                r.copyPaste = (String) tx.get('qr_code');
                r.qrBase64 = (String) tx.get('qr_code_base64');
            }
        }

        if (root.get('date_of_expiration') != null) {
            r.expiresAt = parseIso((String) root.get('date_of_expiration'));
        }
        return r;
    }

    private static String mapStatus(String mpStatus) {
        if (mpStatus == 'approved') {
            return 'Paid';
        }
        if (mpStatus == 'pending' || mpStatus == 'in_process') {
            return 'Pending';
        }
        if (mpStatus == 'cancelled' || mpStatus == 'rejected') {
            return 'Failed';
        }
        if (mpStatus == 'expired') {
            return 'Expired';
        }
        return 'Pending';
    }

    private static Datetime parseIso(String iso) {
        if (String.isBlank(iso)) {
            return null;
        }
        // 2024-01-01T12:00:00.000-04:00 or Z
        String normalized = iso.replace('Z', '+0000');
        if (normalized.length() > 24 && (normalized.contains('+') || normalized.lastIndexOf('-') > 10)) {
            // Datetime.valueOfGmt prefers yyyy-MM-dd HH:mm:ss
            String core = normalized.substring(0, 19).replace('T', ' ');
            return Datetime.valueOfGmt(core);
        }
        return Datetime.valueOfGmt(normalized.replace('T', ' ').left(19));
    }
}
