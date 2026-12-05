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
sf project deploy start --source-dir force-app --target-org pix-de
sf org assign permset --name Pix_User --target-org pix-de
sf apex run --file scripts/apex/smoke_pix.apex --target-org pix-de
```

Esperado no smoke: charge `Paid` e Opportunity `Closed Won`.  
O smoke cria a Opportunity `Smoke PIX Mock` e já a deixa paga — **não** use essa record para testar **Gerar PIX** na UI.

### Na UI

1. Object Manager → Opportunity → Lightning Record Pages → ative **Opportunity PIX**  
   (ou arraste o componente **PIX QR Panel** na sidebar)  
2. Crie uma **nova** Opportunity com **Amount** > 0 (sem cobrança PIX ainda)  
3. **Gerar PIX** → **Copiar** → **Simular pagamento** (Mock)

### Fluxo na Opportunity

Capturas de exemplo com Mercado Pago (no Mock o provider não envia imagem de QR — só copia-e-cola).

**1. Antes de gerar** — valor da oportunidade e botão Gerar PIX:

![Antes de gerar o PIX](docs/screenshots/01-gerar.png)

**2. Aguardando pagamento** — QR, copia e cola, sincronizar:

![PIX pendente com QR](docs/screenshots/02-pendente.png)

**3. Pago** — confirmação na Opportunity:

![PIX pago](docs/screenshots/03-pago.png)

## Mercado Pago (opcional)

1. Setup → Custom Settings → **PIX Settings** → Manage → New (nível Organization)  
   - `Provider` = `MercadoPago`  
   - `Access Token` (opcional, até 255 chars): cole o token `APP_USR-...` da org — **nunca no Git**
2. Named Credential com nome exato **`MercadoPago`**  
   - URL: `https://api.mercadopago.com` (obrigatória para o callout)  
   - Auth: Bearer via merge field / senha da NC (desmarque “Generate Authorization Header” se usar Password legacy)  
   - Se o token tiver **mais de 255** caracteres: deixe `Access Token` do Settings vazio e coloque o token inteiro na senha da Named Credential
3. **Gerar PIX** de novo na Opportunity (não reutilize QR antigo)  
4. Depois do pagamento: **Sincronizar** no painel (caminho recomendado; sem Site)  
5. Webhook (opcional): `POST /services/apexrest/pix/webhook/mercadopago` — **sem verificação de assinatura**; não exponha em Site público até assinar. Prefira **Sincronizar**.

**Sobre este adapter:** o Mercado Pago no repo é um **exemplo/demo**. O payer no código é placeholder (não use como integração de produção com dados reais de cliente). QR com credenciais de **teste** não passa no app do banco. Token só na org, nunca em issue/PR/Git.

## Testes

```bash
sf apex run test --tests PixChargeServiceTest --result-format human --wait 10 --target-org pix-de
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
