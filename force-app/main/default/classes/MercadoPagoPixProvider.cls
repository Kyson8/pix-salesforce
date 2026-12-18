public class MercadoPagoPixProvider implements IPixProvider {
    private static final String NAMED_CREDENTIAL = 'callout:MercadoPago';

    @TestVisible
    private static final Long WEBHOOK_TOLERANCE_MS = 3600000;

    public String getName() {
        return 'MercadoPago';
    }

    public PixProviderResult createCharge(
        Decimal amount,
        String description,
        String idempotencyKey,
        PixPayer payer
    ) {
        validatePayer(payer);
        if (String.isBlank(idempotencyKey)) {
            throw new PixChargeService.PixException('Mercado Pago requires an idempotency key.');
        }

        HttpRequest req = new HttpRequest();
        req.setEndpoint(NAMED_CREDENTIAL + '/v1/orders');
        req.setMethod('POST');
        applyAuth(req);
        req.setHeader('Content-Type', 'application/json');
        req.setHeader('X-Idempotency-Key', idempotencyKey);
        req.setBody(JSON.serialize(buildOrderBody(amount, description, idempotencyKey, payer)));

        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() < 200 || res.getStatusCode() >= 300) {
            return failed(res.getStatusCode(), res.getBody(), res.getHeader('x-request-id'), null);
        }
        try {
            return parseOrder(res.getBody());
        } catch (Exception e) {
            PixProviderResult invalid = new PixProviderResult();
            invalid.status = 'Failed';
            invalid.errorMessage = 'Mercado Pago returned an invalid order response.';
            return invalid;
        }
    }

    public PixProviderResult fetchStatus(String providerPaymentId) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(
            NAMED_CREDENTIAL + '/v1/orders/' + EncodingUtil.urlEncode(providerPaymentId, 'UTF-8')
        );
        req.setMethod('GET');
        applyAuth(req);
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() < 200 || res.getStatusCode() >= 300) {
            return failed(
                res.getStatusCode(),
                res.getBody(),
                res.getHeader('x-request-id'),
                providerPaymentId
            );
        }
        try {
            PixProviderResult result = parseOrder(res.getBody());
            if (String.isBlank(result.providerPaymentId)) {
                result.providerPaymentId = providerPaymentId;
            }
            return result;
        } catch (Exception e) {
            PixProviderResult invalid = new PixProviderResult();
            invalid.providerPaymentId = providerPaymentId;
            invalid.errorMessage = 'Mercado Pago returned an invalid order response.';
            return invalid;
        }
    }

    /**
     * Orders API: Pix is charged inside an online order. Payer data comes from the
     * Opportunity Contact; there are no demo values and no fallback to the running user.
     */
    @TestVisible
    private static Map<String, Object> buildOrderBody(
        Decimal amount,
        String description,
        String idempotencyKey,
        PixPayer payer
    ) {
        String amountText = money(amount);
        Map<String, Object> paymentMethod = new Map<String, Object>{
            'id' => 'pix',
            'type' => 'bank_transfer'
        };
        Map<String, Object> payment = new Map<String, Object>{
            'amount' => amountText,
            'payment_method' => paymentMethod
        };
        Map<String, Object> transactions = new Map<String, Object>{
            'payments' => new List<Object>{ payment }
        };

        Map<String, Object> payerBody = new Map<String, Object>{ 'email' => payer.email };
        if (!String.isBlank(payer.firstName)) {
            payerBody.put('first_name', payer.firstName.left(100));
        }
        if (!String.isBlank(payer.lastName)) {
            payerBody.put('last_name', payer.lastName.left(100));
        }
        if (!String.isBlank(payer.documentNumber)) {
            payerBody.put(
                'identification',
                new Map<String, Object>{
                    'type' => payer.documentType,
                    'number' => payer.documentNumber
                }
            );
        }

        Map<String, Object> body = new Map<String, Object>{
            'type' => 'online',
            'processing_mode' => 'automatic',
            'total_amount' => amountText,
            'external_reference' => idempotencyKey,
            'transactions' => transactions,
            'payer' => payerBody
        };
        if (!String.isBlank(description)) {
            body.put('description', description.left(256));
        }
        return body;
    }

    private static void validatePayer(PixPayer payer) {
        if (payer == null || String.isBlank(payer.email)) {
            throw new PixChargeService.PixException(
                'Mercado Pago requires an Opportunity Contact with an email.'
            );
        }
        if (
            payer.email.length() > 254 ||
            !payer.email.contains('@') ||
            payer.email.startsWith('@') ||
            payer.email.endsWith('@')
        ) {
            throw new PixChargeService.PixException(
                'The Opportunity Contact has an invalid email for Mercado Pago.'
            );
        }
        if (!String.isBlank(payer.documentNumber)) {
            String expectedType = null;
            if (payer.documentNumber.length() == 11) {
                expectedType = 'CPF';
            } else if (payer.documentNumber.length() == 14) {
                expectedType = 'CNPJ';
            }
            if (String.isBlank(expectedType) || String.isBlank(payer.documentType) ||
                payer.documentType != expectedType) {
                throw new PixChargeService.PixException(
                    'The Opportunity Contact PIX Document must have 11 digits (CPF) or 14 digits (CNPJ).'
                );
            }
        }
    }

    private static void applyAuth(HttpRequest req) {
        // The Named Credential must expose Password and allow merge fields in HTTP headers.
        req.setHeader('Authorization', 'Bearer {!$Credential.Password}');
    }

    @TestVisible
    private static PixProviderResult parseOrder(String jsonBody) {
        Map<String, Object> root = asMap(JSON.deserializeUntyped(jsonBody));
        if (root == null) {
            throw new PixChargeService.PixException(
                'Mercado Pago returned an invalid order response.'
            );
        }

        PixProviderResult result = new PixProviderResult();
        result.providerPaymentId = text(root.get('id'));
        result.status = mapStatus(text(root.get('status')), text(root.get('status_detail')));

        Map<String, Object> transactions = asMap(root.get('transactions'));
        Map<String, Object> payment = firstPayment(transactions);
        Map<String, Object> paymentMethod = payment == null
            ? null
            : asMap(payment.get('payment_method'));
        if (paymentMethod != null) {
            result.copyPaste = text(paymentMethod.get('qr_code'));
            result.qrBase64 = text(paymentMethod.get('qr_code_base64'));
            result.endToEndId = text(paymentMethod.get('e2e_id'));
        }
        if (payment != null) {
            result.expiresAt = parseIso(text(payment.get('date_of_expiration')));
            result.rawEventId = text(payment.get('id'));
        }
        if (String.isBlank(result.rawEventId)) {
            result.rawEventId = result.providerPaymentId;
        }

        result.paidAmount =
            toDecimal(root.get('total_paid_amount')) ??
            (payment == null ? null : toDecimal(payment.get('paid_amount'))) ??
            toDecimal(root.get('total_amount'));
        result.refundedAmount = sumRefunds(transactions);

        if (result.status == 'Paid' || result.status == 'PartiallyRefunded') {
            result.paidAt = parseIso(text(root.get('last_updated_date')));
        }
        if (result.status == 'Failed') {
            String detail = text(root.get('status_detail'));
            result.errorMessage = String.isBlank(detail)
                ? 'Mercado Pago order failed.'
                : 'Mercado Pago order failed: ' + detail.left(200);
        }
        return result;
    }

    @TestVisible
    private static String mapStatus(String orderStatus, String statusDetail) {
        String statusValue = orderStatus == null ? '' : orderStatus.toLowerCase();
        String detail = statusDetail == null ? '' : statusDetail.toLowerCase();
        if (detail == 'partially_refunded') {
            return 'PartiallyRefunded';
        }
        if (detail == 'expired') {
            return 'Expired';
        }
        if (statusValue == 'processed' || detail == 'accredited') {
            return 'Paid';
        }
        if (statusValue == 'refunded' || detail == 'refunded') {
            return 'Refunded';
        }
        if (statusValue == 'charged_back') {
            return 'ChargedBack';
        }
        if (statusValue == 'failed') {
            return 'Failed';
        }
        if (statusValue == 'canceled' || statusValue == 'cancelled') {
            return 'Failed';
        }
        return 'Pending';
    }

    private static Map<String, Object> firstPayment(Map<String, Object> transactions) {
        if (transactions == null) {
            return null;
        }
        Map<String, Object> first = null;
        for (Object raw : asList(transactions.get('payments'))) {
            Map<String, Object> payment = asMap(raw);
            if (payment == null) {
                continue;
            }
            if (first == null) {
                first = payment;
            }
            Map<String, Object> method = asMap(payment.get('payment_method'));
            if (method != null && text(method.get('id')) == 'pix') {
                return payment;
            }
        }
        return first;
    }

    private static Decimal sumRefunds(Map<String, Object> transactions) {
        if (transactions == null) {
            return null;
        }
        Decimal total = 0;
        Boolean found = false;
        for (Object raw : asList(transactions.get('refunds'))) {
            Map<String, Object> refund = asMap(raw);
            if (refund == null) {
                continue;
            }
            String status = text(refund.get('status'));
            String normalized = status == null ? '' : status.toLowerCase();
            if (
                normalized == 'rejected' ||
                normalized == 'canceled' ||
                normalized == 'cancelled' ||
                normalized == 'failed'
            ) {
                continue;
            }
            Decimal amount = toDecimal(refund.get('amount'));
            if (amount != null) {
                found = true;
                total += amount;
            }
        }
        return found ? total : null;
    }

    private static PixProviderResult failed(
        Integer statusCode,
        String responseBody,
        String requestId,
        String providerPaymentId
    ) {
        PixProviderResult result = new PixProviderResult();
        result.providerPaymentId = providerPaymentId;
        result.errorMessage = providerError(statusCode, responseBody, requestId);
        // Creation failures are persisted as Failed. A read failure must not erase the
        // current status; applyResult keeps it and records LastError for a retry.
        result.status = providerPaymentId == null ? 'Failed' : null;
        return result;
    }

    /**
     * Keep only a provider error message/code and request id. Never persist the raw
     * response body: an error payload can echo payer data.
     */
    private static String providerError(Integer statusCode, String responseBody, String requestId) {
        String detail = null;
        if (!String.isBlank(responseBody)) {
            try {
                Map<String, Object> root = asMap(JSON.deserializeUntyped(responseBody));
                if (root != null) {
                    detail = firstText(root.get('message'), root.get('error'), root.get('error_description'));
                    if (String.isBlank(detail)) {
                        List<Object> errors = asList(root.get('errors'));
                        if (!errors.isEmpty()) {
                            Map<String, Object> firstError = asMap(errors[0]);
                            if (firstError != null) {
                                detail = firstText(
                                    firstError.get('message'),
                                    firstError.get('description'),
                                    firstError.get('code'),
                                    firstError.get('error')
                                );
                            }
                        }
                    }
                }
            } catch (Exception e) {
                detail = null;
            }
        }
        String message = 'Mercado Pago HTTP ' + statusCode;
        if (!String.isBlank(detail)) {
            message += ': ' + detail.replaceAll('[\\r\\n]+', ' ');
        } else if (statusCode == 429) {
            message += ': rate limited';
        }
        if (!String.isBlank(requestId)) {
            message += ' (x-request-id ' + requestId.left(100) + ')';
        }
        return message.left(1000);
    }

    private static String firstText(Object a, Object b, Object c) {
        for (Object value : new List<Object>{ a, b, c }) {
            String candidate = text(value);
            if (!String.isBlank(candidate)) {
                return candidate;
            }
        }
        return null;
    }

    private static String firstText(Object a, Object b, Object c, Object d) {
        for (Object value : new List<Object>{ a, b, c, d }) {
            String candidate = text(value);
            if (!String.isBlank(candidate)) {
                return candidate;
            }
        }
        return null;
    }

    /**
     * Mercado Pago signs: id:<data.id>;request-id:<x-request-id>;ts:<ts>;
     * data.id is lowercased and absent parts are omitted, as documented by Mercado Pago.
     */
    @TestVisible
    public static Boolean isWebhookSignatureValid(
        String signatureHeader,
        String requestId,
        String dataId,
        String secret,
        Long nowMillis
    ) {
        if (String.isBlank(signatureHeader) || String.isBlank(secret)) {
            return false;
        }
        String timestamp = null;
        String signature = null;
        for (String part : signatureHeader.split(',')) {
            Integer separator = part.indexOf('=');
            if (separator <= 0) {
                continue;
            }
            String key = part.substring(0, separator).trim();
            String value = part.substring(separator + 1).trim();
            if (key == 'ts') {
                timestamp = value;
            } else if (key == 'v1') {
                signature = value;
            }
        }
        if (String.isBlank(timestamp) || String.isBlank(signature)) {
            return false;
        }
        if (!Pattern.matches('[0-9a-f]{64}', signature.toLowerCase())) {
            return false;
        }

        Long sentAt;
        try {
            sentAt = Long.valueOf(timestamp);
        } catch (Exception e) {
            return false;
        }
        Long now = nowMillis == null ? Datetime.now().getTime() : nowMillis;
        if (sentAt < now - WEBHOOK_TOLERANCE_MS || sentAt > now + WEBHOOK_TOLERANCE_MS) {
            return false;
        }

        String manifest = '';
        if (!String.isBlank(dataId)) {
            manifest += 'id:' + dataId.toLowerCase() + ';';
        }
        if (!String.isBlank(requestId)) {
            manifest += 'request-id:' + requestId + ';';
        }
        manifest += 'ts:' + timestamp + ';';

        try {
            return Crypto.verifyHMac(
                'hmacSHA256',
                Blob.valueOf(manifest),
                Blob.valueOf(secret),
                EncodingUtil.convertFromHex(signature.toLowerCase())
            );
        } catch (Exception e) {
            return false;
        }
    }

    private static String money(Decimal amount) {
        return String.valueOf(amount.setScale(2));
    }

    private static String text(Object value) {
        if (value == null) {
            return null;
        }
        String result = String.valueOf(value).trim();
        return String.isBlank(result) ? null : result;
    }

    private static Decimal toDecimal(Object value) {
        String raw = text(value);
        if (raw == null) {
            return null;
        }
        try {
            return Decimal.valueOf(raw);
        } catch (Exception e) {
            return null;
        }
    }

    private static List<Object> asList(Object value) {
        if (value instanceof List<Object>) {
            return (List<Object>) value;
        }
        return new List<Object>();
    }

    private static Map<String, Object> asMap(Object value) {
        if (value instanceof Map<String, Object>) {
            return (Map<String, Object>) value;
        }
        return null;
    }

    @TestVisible
    private static Datetime parseIso(String iso) {
        if (String.isBlank(iso) || iso.length() < 19) {
            return null;
        }
        String value = iso.trim();
        Datetime local = Datetime.valueOfGmt(value.substring(0, 19).replace('T', ' '));
        if (value.endsWith('Z')) {
            return local;
        }

        Integer offsetIndex = value.lastIndexOf('+');
        if (offsetIndex < 19) {
            offsetIndex = value.lastIndexOf('-');
        }
        if (offsetIndex < 19) {
            return local;
        }

        String sign = value.substring(offsetIndex, offsetIndex + 1);
        String digits = value.substring(offsetIndex + 1).replace(':', '');
        Integer offsetSeconds =
            (Integer.valueOf(digits.substring(0, 2)) * 3600 +
            Integer.valueOf(digits.substring(2, 4)) * 60) *
            (sign == '-' ? -1 : 1);
        return local.addSeconds(-offsetSeconds);
    }
}
