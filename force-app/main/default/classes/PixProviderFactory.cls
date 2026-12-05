public class PixProviderFactory {
    public static IPixProvider getProvider() {
        Pix_Settings__c settings = Pix_Settings__c.getInstance();
        String name = settings != null && !String.isBlank(settings.Provider__c)
            ? settings.Provider__c
            : 'Mock';
        return fromName(name);
    }

    /** Resolve by the name stored on the charge (or settings). Blank → Mock. */
    public static IPixProvider fromName(String name) {
        if (String.isBlank(name) || name == 'Mock') {
            return new MockPixProvider();
        }
        if (name == 'MercadoPago') {
            return new MercadoPagoPixProvider();
        }
        throw new PixChargeService.PixException('Unknown PIX provider: ' + name);
    }
}
