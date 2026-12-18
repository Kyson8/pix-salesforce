# Segurança

- **Nunca** abra issue ou PR com Access Token, certificado (`.pem` / `.p12`), senha ou Named Credential.
- Tokens do Mercado Pago ficam somente na senha da Named Credential `MercadoPago` — nunca no Git, em Custom Setting ou no código. O antigo campo `Pix_Settings__c.Access_Token__c` foi removido; rotacione qualquer token que já tenha sido gravado nele.
- O webhook REST **não valida assinatura** do PSP. Não publique Site/endpoint público por padrão; use **Sincronizar** no painel até haver verificação de remetente.
- Se um segredo vazou neste repositório: revogue o token/credencial no provedor imediatamente e abra uma issue **sem** colar o segredo (ou contate o maintainer por canal privado).
