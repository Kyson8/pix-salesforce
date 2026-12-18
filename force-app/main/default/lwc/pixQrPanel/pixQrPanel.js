import { LightningElement, api, wire } from 'lwc';
import { getRecord, getRecordNotifyChange } from 'lightning/uiRecordApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import AMOUNT_FIELD from '@salesforce/schema/Opportunity.Amount';
import IS_CLOSED_FIELD from '@salesforce/schema/Opportunity.IsClosed';
import getLatestCharge from '@salesforce/apex/PixChargeController.getLatestCharge';
import generateCharge from '@salesforce/apex/PixChargeController.generateCharge';
import syncCharge from '@salesforce/apex/PixChargeController.syncCharge';
import simulatePayment from '@salesforce/apex/PixChargeController.simulatePayment';
import getActiveProvider from '@salesforce/apex/PixChargeController.getActiveProvider';

const STATUS_PT = {
    Draft: 'Rascunho',
    Pending: 'Pendente',
    Paid: 'Pago',
    Expired: 'Expirado',
    Failed: 'Falhou',
    Divergent: 'Divergente',
    Refunded: 'Estornado',
    ChargedBack: 'Chargeback'
};

const PROVIDER_PT = {
    Mock: 'Mock',
    MercadoPago: 'Mercado Pago'
};

export default class PixQrPanel extends LightningElement {
    @api recordId;

    charge;
    provider = 'Mock';
    busy = false;
    error;
    oppAmount;
    oppClosed = false;

    @wire(getActiveProvider)
    wiredProvider({ data, error }) {
        if (data) {
            this.provider = data;
        } else if (error) {
            this.provider = 'Mock';
        }
    }

    @wire(getRecord, { recordId: '$recordId', fields: [AMOUNT_FIELD, IS_CLOSED_FIELD] })
    wiredOpp({ data }) {
        if (data) {
            this.oppAmount = data.fields.Amount.value;
            this.oppClosed = data.fields.IsClosed.value === true;
        }
    }

    connectedCallback() {
        this.refreshCharge();
    }

    get hasCharge() {
        return !!this.charge;
    }

    get isMock() {
        return (this.charge?.Provider__c || this.provider) === 'Mock';
    }

    get isPaid() {
        return this.charge?.Status__c === 'Paid';
    }

    get isPending() {
        return this.charge?.Status__c === 'Pending';
    }

    get providerLabel() {
        const key = this.charge?.Provider__c || this.provider;
        return PROVIDER_PT[key] || key;
    }

    get statusLabel() {
        const s = this.charge?.Status__c;
        return STATUS_PT[s] || s || '';
    }

    get statusBadgeClass() {
        const s = this.charge?.Status__c;
        if (s === 'Paid') return 'badge badge-paid';
        if (s === 'Pending') return 'badge badge-pending';
        if (s === 'Failed' || s === 'Divergent' || s === 'Refunded' || s === 'ChargedBack') {
            return 'badge badge-error';
        }
        return 'badge badge-neutral';
    }

    get amountLabel() {
        const amt = this.charge?.Amount__c;
        if (amt === undefined || amt === null) return '';
        return new Intl.NumberFormat('pt-BR', {
            style: 'currency',
            currency: 'BRL'
        }).format(amt);
    }

    get qrSrc() {
        const raw = this.charge?.QrBase64__c;
        if (!raw) return null;
        if (raw.startsWith('data:')) return raw;
        return `data:image/png;base64,${raw}`;
    }

    get showQr() {
        return this.isPending && !!this.qrSrc;
    }

    /** QR / copia e cola só enquanto a cobrança ainda pode ser paga. */
    get showPayCode() {
        return this.isPending && !!this.charge?.CopyPaste__c;
    }

    get showPendingHint() {
        return this.isPending && !this.isPaid;
    }

    get showSync() {
        return this.hasCharge;
    }

    get showGenerate() {
        if (this.oppClosed || !this.hasCharge) {
            return !this.oppClosed;
        }
        return this.charge.Status__c === 'Expired' || this.charge.Status__c === 'Failed';
    }

    get generateLabel() {
        return this.hasCharge ? 'Gerar novo' : 'Gerar PIX';
    }

    get generateVariant() {
        return this.hasCharge ? 'neutral' : 'brand';
    }

    get copyVariant() {
        return 'brand';
    }

    get hasValidAmount() {
        return this.oppAmount != null && Number(this.oppAmount) > 0;
    }

    get oppAmountLabel() {
        if (!this.hasValidAmount) return '';
        return new Intl.NumberFormat('pt-BR', {
            style: 'currency',
            currency: 'BRL'
        }).format(this.oppAmount);
    }

    get generateDisabled() {
        return this.busy || !this.hasValidAmount || this.oppClosed;
    }

    get showSimulate() {
        return this.isMock && this.isPending;
    }

    get showActions() {
        return this.showPayCode || this.showGenerate || this.showSync || this.showSimulate;
    }

    get paidAtLabel() {
        const raw = this.charge?.PaidAt__c;
        if (!raw) return '';
        const d = new Date(raw);
        if (Number.isNaN(d.getTime())) return '';
        const when = new Intl.DateTimeFormat('pt-BR', {
            dateStyle: 'short',
            timeStyle: 'short'
        }).format(d);
        return `Pago em ${when}`;
    }

    async refreshCharge() {
        if (!this.recordId) return;
        this.busy = true;
        this.error = undefined;
        try {
            this.charge = await getLatestCharge({ opportunityId: this.recordId });
        } catch (e) {
            this.error = this.messageFrom(e);
        } finally {
            this.busy = false;
        }
    }

    async handleGenerate() {
        this.busy = true;
        this.error = undefined;
        try {
            this.charge = await generateCharge({ opportunityId: this.recordId });
            this.toast('PIX gerado', 'Cobrança criada com sucesso.', 'success');
            getRecordNotifyChange([{ recordId: this.recordId }]);
        } catch (e) {
            this.error = this.messageFrom(e);
            this.toast('Erro ao gerar PIX', this.error, 'error');
        } finally {
            this.busy = false;
        }
    }

    async handleSync() {
        if (!this.charge?.Id) return;
        this.busy = true;
        this.error = undefined;
        try {
            this.charge = await syncCharge({ chargeId: this.charge.Id });
            if (this.charge?.LastError__c) {
                this.toast('Erro ao sincronizar', this.charge.LastError__c, 'error');
            } else {
                this.toast('Status atualizado', this.statusLabel, 'success');
            }
            getRecordNotifyChange([{ recordId: this.recordId }]);
        } catch (e) {
            this.error = this.messageFrom(e);
            this.toast('Erro ao sincronizar', this.error, 'error');
        } finally {
            this.busy = false;
        }
    }

    async handleSimulate() {
        if (!this.charge?.Id) return;
        this.busy = true;
        this.error = undefined;
        try {
            this.charge = await simulatePayment({ chargeId: this.charge.Id });
            this.toast('Pagamento simulado', 'Oportunidade marcada como Closed Won.', 'success');
            getRecordNotifyChange([{ recordId: this.recordId }]);
        } catch (e) {
            this.error = this.messageFrom(e);
            this.toast('Erro', this.error, 'error');
        } finally {
            this.busy = false;
        }
    }

    async handleCopy() {
        const text = this.charge?.CopyPaste__c;
        if (!text) return;
        try {
            await navigator.clipboard.writeText(text);
            this.toast('Copiado', 'Código PIX copiado.', 'success');
        } catch (e) {
            // fallback: seleção manual no bloco EMV
            const emv = this.template.querySelector('.emv');
            if (emv && window.getSelection) {
                const range = document.createRange();
                range.selectNodeContents(emv);
                const sel = window.getSelection();
                sel.removeAllRanges();
                sel.addRange(range);
                document.execCommand('copy');
                this.toast('Copiado', 'Código PIX copiado.', 'success');
            }
        }
    }

    messageFrom(e) {
        return e?.body?.message || e?.message || 'Erro inesperado';
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
