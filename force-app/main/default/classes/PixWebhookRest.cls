@RestResource(urlMapping='/pix/webhook/mercadopago')
global without sharing class PixWebhookRest {
    @HttpPost
    global static void handlePost() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        if (res == null) {
            res = new RestResponse();
            RestContext.response = res;
        }
        String orderId = req != null && req.params != null ? req.params.get('data.id') : null;
        String signature = header(req, 'x-signature');
        String requestId = header(req, 'x-request-id');
        Pix_Settings__c settings = Pix_Settings__c.getInstance();
        String secret = settings == null ? null : settings.WebhookSecret__c;

        if (!MercadoPagoPixProvider.isWebhookSignatureValid(
            signature,
            requestId,
            orderId,
            secret,
            Datetime.now().getTime()
        )) {
            respond(res, 401, '{"error":"unauthorized"}');
            return;
        }
        if (String.isBlank(orderId)) {
            respond(res, 400, '{"error":"missing order id"}');
            return;
        }

        // The signed notification is only a hint. The order is fetched from Mercado Pago
        // with the server-side credential before any charge is changed.
        List<Pix_Charge__c> charges = [
            SELECT Id
            FROM Pix_Charge__c
            WHERE ProviderPaymentId__c = :orderId AND Provider__c = 'MercadoPago'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (charges.isEmpty()) {
            respond(res, 202, '{"status":"ignored"}');
            return;
        }

        System.enqueueJob(new PixReconcileQueueable(charges[0].Id));
        respond(res, 200, '{"status":"queued"}');
    }

    private static String header(RestRequest req, String name) {
        if (req == null || req.headers == null) {
            return null;
        }
        for (String key : req.headers.keySet()) {
            if (key != null && key.toLowerCase() == name) {
                return req.headers.get(key);
            }
        }
        return null;
    }

    private static void respond(RestResponse res, Integer status, String body) {
        res.statusCode = status;
        res.responseBody = Blob.valueOf(body);
    }
}
