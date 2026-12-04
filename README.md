# PIX Salesforce

Cobrança PIX nativa no **Sales Cloud** (Opportunity → QR/copia-e-cola → conciliação).

Pronto para clonar: o provider **Mock** funciona sem conta de PSP. **Mercado Pago** é opcional (token só na org).

## O que faz

1. Gera cobrança PIX a partir da Opportunity (`Amount`)
2. Mostra código copia-e-cola + botão **Copiar** (e QR quando o PSP devolver)
3. Concilia pagamento e marca a Opportunity como **Closed Won**

## Requisitos

- Salesforce CLI (`sf`)
- Developer Edition ou sandbox
- (Opcional) conta [Mercado Pago Developers](https://www.mercadopago.com.br/developers) com Access Token de **teste**

## Quick start (Mock — &lt; 30 min)

```bash
git clone https://github.com/Kyson8/pix-salesforce.git
cd pix-salesforce
sf org login web --alias pix-de --set-default
sf project deploy start --target-org pix-de
sf org assign permset --name Pix_User --target-org pix-de
sf apex run --file scripts/apex/smoke_pix.apex --target-org pix-de
```

Smoke esperado: charge `Paid` + Opportunity `Closed Won`.

### UI na Opportunity

1. Abra uma Opportunity com **Amount** &gt; 0
2. Setup → Object Manager → Opportunity → Lightning Record Pages  
   - Ative a página **Opportunity PIX**, **ou**
   - Edite a página atual → arraste o componente **PIX QR Panel** para a sidebar
3. **Gerar PIX** → **Copiar** → **Simular pagamento** (só no Mock)

## Trocar para Mercado Pago

1. Setup → Custom Settings → **PIX Settings** → Manage → New (Organization Level)  
   - `Provider` = `MercadoPago`
2. Crie uma **Named Credential** chamada exatamente `MercadoPago`:
   - URL: `https://api.mercadopago.com`
   - Identity Type: Named Principal (ou o fluxo Legacy Password / External Credential com Bearer token)
   - Header / password: Access Token de **teste** do MP  
   - **Nunca** commit o token no Git
3. Gere PIX de novo numa Opportunity — o QR/base64 vem da API do MP
4. Webhook (opcional): exponha o Apex REST  
   `POST /services/apexrest/pix/webhook/mercadopago`  
   via Site/Experience (Guest só nesse endpoint). O handler **reconsulta** o payment no MP (não confia só no body).  
   Enquanto o Site não estiver pronto, use **Sincronizar** no painel.

## Estrutura

| Peça | Papel |
|------|--------|
| `Pix_Charge__c` | Cobrança |
| `Pix_Transaction__c` | Liquidação (idempotente) |
| `Pix_Settings__c` | `Mock` ou `MercadoPago` |
| `IPixProvider` + factory | Troca de PSP |
| `MockPixProvider` | Demo sem conta |
| `MercadoPagoPixProvider` | PSP real |
| `pixQrPanel` | UI Lightning |
| `PixWebhookRest` | Webhook MP |

## Testes

```bash
sf apex run test --tests PixChargeServiceTest --result-format human --wait 10
```

## Segurança / GitHub

- `.sf/`, `.sfdx/`, `.env` estão no `.gitignore`
- Não versionar Access Token, certificado, Named Credential com secret
- Default do pacote = **Mock**

## Fora do v1

Pix Automático, WhatsApp share, Efí/mTLS, payouts, NF-e, AppExchange packaging.

## Licença

MIT — use, forke, melhore.
