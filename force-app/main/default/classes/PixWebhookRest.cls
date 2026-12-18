@RestResource(urlMapping='/pix/webhook/mercadopago')
global without sharing class PixWebhookRest {
    @HttpPost
    global static void handlePost() {
        RestRequest req = RestContext.request;
        String body = req.requestBody != null ? req.requestBody.toString() : '';
        String paymentId = extractPaymentId(body, req.params);

        if (String.isBlank(paymentId)) {
            RestContext.response.statusCode = 400;
            RestContext.response.responseBody = Blob.valueOf('{"error":"missing payment id"}');
            return;
        }

        List<Pix_Charge__c> charges = [
            SELECT Id
            FROM Pix_Charge__c
            WHERE ProviderPaymentId__c = :paymentId AND Provider__c = 'MercadoPago'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (charges.isEmpty()) {
            RestContext.response.statusCode = 202;
            RestContext.response.responseBody = Blob.valueOf('{"status":"ignored"}');
            return;
        }

        System.enqueueJob(new PixReconcileQueueable(charges[0].Id));
        RestContext.response.statusCode = 200;
        RestContext.response.responseBody = Blob.valueOf('{"status":"queued"}');
    }

    private static String extractPaymentId(String body, Map<String, String> params) {
        if (params != null && params.containsKey('data.id')) {
            return params.get('data.id');
        }
        if (params != null && params.containsKey('id')) {
            return params.get('id');
        }
        if (String.isBlank(body)) {
            return null;
        }
        try {
            Map<String, Object> root = (Map<String, Object>) JSON.deserializeUntyped(body);
            if (root.containsKey('data')) {
                Object data = root.get('data');
                if (data instanceof Map<String, Object>) {
                    return String.valueOf(((Map<String, Object>) data).get('id'));
                }
            }
            if (root.containsKey('id')) {
                return String.valueOf(root.get('id'));
            }
        } catch (Exception e) {
            return null;
        }
        return null;
    }
}
