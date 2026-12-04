# Segurança

- **Nunca** abra issue ou PR com Access Token, certificado (`.pem` / `.p12`), senha ou Named Credential.
- Tokens do Mercado Pago ficam só na org (Named Credential), nunca no Git.
- Se um segredo vazou neste repositório: revogue o token/credencial no provedor imediatamente e abra uma issue **sem** colar o segredo (ou contate o maintainer por canal privado).
