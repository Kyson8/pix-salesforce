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
    ChargedBack: 'Chargeback',
    PartiallyRefunded: 'Estorno parcial'
};

const PROVIDER_PT = {
    Mock: 'Mock',
    MercadoPago: 'Mercado Pago'
};

export default class PixQrPanel extends LightningElement {
    _recordId;
    _loadVersion = 0;
    charge;
    provider = 'Mock';
    busy = false;
    error;
    oppAmount;
    oppClosed = false;

    @api
    get recordId() {
        return this._recordId;
    }

    set recordId(value) {
        if (value === this._recordId) return;
        this._recordId = value;
        this._loadVersion += 1;
        this.charge = undefined;
        this.oppAmount = undefined;
        this.oppClosed = false;
        this.error = undefined;
        if (this.isConnected) {
            this.refreshCharge();
        }
    }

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

    disconnectedCallback() {
        this._loadVersion += 1;
    }

    get hasCharge() {
        return !!this.charge;
    }

    get isPaid() {
        return this.charge?.Status__c === 'Paid';
    }

    get isExpiredByTime() {
        const raw = this.charge?.ExpiresAt__c;
        if (!raw) return false;
        const expiresAt = new Date(raw).getTime();
        return !Number.isNaN(expiresAt) && expiresAt <= Date.now();
    }

    get isPending() {
        return this.charge?.Status__c === 'Pending' && !this.isExpiredByTime;
    }

    get providerLabel() {
        const key = this.charge?.Provider__c || this.provider;
        return PROVIDER_PT[key] || key;
    }

    get statusLabel() {
        if (this.charge?.Status__c === 'Pending' && this.isExpiredByTime) {
            return 'Expirado';
        }
        const s = this.charge?.Status__c;
        return STATUS_PT[s] || s || '';
    }

    get statusBadgeClass() {
        const s = this.charge?.Status__c;
        if (s === 'Paid') return 'badge badge-paid';
        if (s === 'Pending' && !this.isExpiredByTime) return 'badge badge-pending';
        if (
            s === 'Failed' ||
            s === 'Divergent' ||
            s === 'Refunded' ||
            s === 'ChargedBack' ||
            s === 'PartiallyRefunded'
        ) {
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
        return this.isPending;
    }

    get showSync() {
        return this.hasCharge;
    }

    get showGenerate() {
        if (this.oppClosed) return false;
        if (!this.hasCharge) return true;
        const status = this.charge.Status__c;
        return (
            status === 'Expired' ||
            status === 'Failed' ||
            (status === 'Pending' && (this.isExpiredByTime || this.charge.Provider__c === 'Mock'))
        );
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
        return (
            this.provider === 'Mock' &&
            this.charge?.Provider__c === 'Mock' &&
            this.isPending
        );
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
        if (!this.recordId) {
            this.charge = undefined;
            this.busy = false;
            return;
        }
        const opportunityId = this.recordId;
        const version = this._loadVersion;
        this.busy = true;
        this.error = undefined;
        try {
            const charge = await getLatestCharge({ opportunityId });
            if (version !== this._loadVersion) return;
            this.charge = charge;
        } catch (e) {
            if (version !== this._loadVersion) return;
            this.charge = undefined;
            this.error = this.messageFrom(e);
        } finally {
            if (version === this._loadVersion) {
                this.busy = false;
            }
        }
    }

    async handleGenerate() {
        if (!this.recordId) return;
        const opportunityId = this.recordId;
        const previousId = this.charge?.Id;
        const version = this._loadVersion;
        this.busy = true;
        this.error = undefined;
        try {
            const charge = await generateCharge({ opportunityId });
            if (version !== this._loadVersion) return;
            this.charge = charge;
            if (charge?.Status__c === 'Failed') {
                this.toast(
                    'Erro ao gerar PIX',
                    charge.LastError__c || 'Falha ao gerar a cobrança.',
                    'error'
                );
            } else if (previousId && charge?.Id === previousId) {
                this.toast('Cobrança já existe', 'A cobrança atual foi mantida.', 'info');
            } else {
                this.toast('PIX gerado', 'Cobrança criada com sucesso.', 'success');
            }
            getRecordNotifyChange([{ recordId: opportunityId }]);
        } catch (e) {
            if (version !== this._loadVersion) return;
            this.error = this.messageFrom(e);
            this.toast('Erro ao gerar PIX', this.error, 'error');
        } finally {
            if (version === this._loadVersion) {
                this.busy = false;
            }
        }
    }

    async handleSync() {
        if (!this.charge?.Id) return;
        const recordId = this.recordId;
        const version = this._loadVersion;
        this.busy = true;
        this.error = undefined;
        try {
            const charge = await syncCharge({ chargeId: this.charge.Id });
            if (version !== this._loadVersion) return;
            this.charge = charge;
            if (this.charge?.LastError__c) {
                this.toast('Erro ao sincronizar', this.charge.LastError__c, 'error');
            } else {
                this.toast('Status atualizado', this.statusLabel, 'success');
            }
            getRecordNotifyChange([{ recordId }]);
        } catch (e) {
            if (version !== this._loadVersion) return;
            this.error = this.messageFrom(e);
            this.toast('Erro ao sincronizar', this.error, 'error');
        } finally {
            if (version === this._loadVersion) {
                this.busy = false;
            }
        }
    }

    async handleSimulate() {
        if (!this.charge?.Id) return;
        const recordId = this.recordId;
        const version = this._loadVersion;
        this.busy = true;
        this.error = undefined;
        try {
            const charge = await simulatePayment({ chargeId: this.charge.Id });
            if (version !== this._loadVersion) return;
            this.charge = charge;
            if (this.charge?.Status__c !== 'Paid' || this.charge?.LastError__c) {
                this.toast(
                    'Pagamento não confirmado',
                    this.charge?.LastError__c || this.statusLabel,
                    'error'
                );
            } else {
                this.toast('Pagamento simulado', 'Oportunidade marcada como Closed Won.', 'success');
            }
            getRecordNotifyChange([{ recordId }]);
        } catch (e) {
            if (version !== this._loadVersion) return;
            this.error = this.messageFrom(e);
            this.toast('Erro', this.error, 'error');
        } finally {
            if (version === this._loadVersion) {
                this.busy = false;
            }
        }
    }

    async handleCopy() {
        const text = this.charge?.CopyPaste__c;
        if (!text) return;
        try {
            await navigator.clipboard.writeText(text);
            this.toast('Copiado', 'Código PIX copiado.', 'success');
        } catch (e) {
            const emv = this.template.querySelector('.emv');
            if (!emv || !window.getSelection) {
                this.toast('Não foi possível copiar', 'Selecione o código e copie manualmente.', 'error');
                return;
            }
            try {
                const range = document.createRange();
                range.selectNodeContents(emv);
                const sel = window.getSelection();
                sel.removeAllRanges();
                sel.addRange(range);
                if (document.execCommand('copy')) {
                    this.toast('Copiado', 'Código PIX copiado.', 'success');
                    return;
                }
            } catch (copyError) {
                // The text remains selected for manual copy.
            }
            this.toast('Não foi possível copiar', 'Selecione o código e copie manualmente.', 'error');
        }
    }

    messageFrom(e) {
        return e?.body?.message || e?.message || 'Erro inesperado';
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
