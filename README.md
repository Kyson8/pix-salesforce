# PIX Salesforce

Cobrança PIX nativa no **Sales Cloud**: Opportunity → gera PIX → cliente paga → CRM marca como pago.

Provider **Mock** funciona sem conta de banco/PSP. **Mercado Pago** é opcional.

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

## Pré-requisitos

- [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli) (`sf`)
- Uma org Developer Edition ou sandbox

**Não precisa de `npm install`** para usar o Mock — só a CLI `sf`.

## Quick start (Mock)

```bash
git clone https://github.com/Kyson8/pix-salesforce.git
cd pix-salesforce
sf org login web --alias pix-de --set-default
sf project deploy start --target-org pix-de
sf org assign permset --name Pix_User --target-org pix-de
sf apex run --file scripts/apex/smoke_pix.apex --target-org pix-de
```

Esperado no smoke: charge `Paid` e Opportunity `Closed Won`.

### Na UI

1. Abra uma Opportunity com **Amount** > 0  
2. Object Manager → Opportunity → Lightning Record Pages → ative **Opportunity PIX**  
   (ou arraste o componente **PIX QR Panel** na sidebar)  
3. **Gerar PIX** → **Copiar** → **Simular pagamento** (Mock)

## Mercado Pago (opcional)

1. Setup → Custom Settings → **PIX Settings** → Manage → New (nível Organization)  
   - `Provider` = `MercadoPago`
2. Named Credential com nome exato **`MercadoPago`**
   - URL: `https://api.mercadopago.com`
   - Access Token de **teste** (nunca no Git)
3. Gere PIX de novo na Opportunity  
4. Webhook (opcional): `POST /services/apexrest/pix/webhook/mercadopago` via Site  
   Sem Site, use **Sincronizar** no painel

## Testes

```bash
sf apex run test --tests PixChargeServiceTest --result-format human --wait 10
```

## Estrutura

| Peça | Papel |
|------|--------|
| `Pix_Charge__c` | Cobrança |
| `Pix_Transaction__c` | Liquidação (idempotente) |
| `Pix_Settings__c` | `Mock` ou `MercadoPago` |
| `MockPixProvider` / `MercadoPagoPixProvider` | PSP |
| `pixQrPanel` | UI Lightning |
| `PixWebhookRest` | Webhook MP |

## Contribuir / segurança

Ver [CONTRIBUTING.md](CONTRIBUTING.md) e [SECURITY.md](SECURITY.md).  
Issues: https://github.com/Kyson8/pix-salesforce/issues

## Fora do v1

Pix Automático, WhatsApp, Efí/mTLS, payouts, NF-e, AppExchange.

## Licença

[MIT](LICENSE)
