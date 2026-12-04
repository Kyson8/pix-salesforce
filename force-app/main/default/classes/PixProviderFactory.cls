public class PixProviderFactory {
    public static IPixProvider getProvider() {
        Pix_Settings__c settings = Pix_Settings__c.getInstance();
        String name = settings != null && !String.isBlank(settings.Provider__c)
            ? settings.Provider__c
            : 'Mock';
        if (name == 'MercadoPago') {
            return new MercadoPagoPixProvider();
        }
        return new MockPixProvider();
    }
}
