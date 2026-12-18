public class PixPayer {
    public String email;
    public String firstName;
    public String lastName;
    public String documentType;
    public String documentNumber;

    public static PixPayer fromContact(Contact contact) {
        if (contact == null) {
            return null;
        }
        PixPayer payer = new PixPayer();
        payer.email = trimToNull(contact.Email);
        payer.firstName = trimToNull(contact.FirstName);
        payer.lastName = trimToNull(contact.LastName);
        String digits = contact.Pix_Document__c == null
            ? ''
            : contact.Pix_Document__c.replaceAll('[^0-9]', '');
        if (!String.isBlank(digits)) {
            payer.documentNumber = digits;
            if (digits.length() == 11) {
                payer.documentType = 'CPF';
            } else if (digits.length() == 14) {
                payer.documentType = 'CNPJ';
            }
        }
        return payer;
    }

    private static String trimToNull(String value) {
        if (value == null) {
            return null;
        }
        String trimmed = value.trim();
        return String.isBlank(trimmed) ? null : trimmed;
    }
}
