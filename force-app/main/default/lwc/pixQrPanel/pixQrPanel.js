import { LightningElement, api, wire } from 'lwc';
import { getRecordNotifyChange } from 'lightning/uiRecordApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getLatestCharge from '@salesforce/apex/PixChargeController.getLatestCharge';
import generateCharge from '@salesforce/apex/PixChargeController.generateCharge';
import syncCharge from '@salesforce/apex/PixChargeController.syncCharge';
import simulatePayment from '@salesforce/apex/PixChargeController.simulatePayment';
import getActiveProvider from '@salesforce/apex/PixChargeController.getActiveProvider';

export default class PixQrPanel extends LightningElement {
    @api recordId;

    charge;
    provider = 'Mock';
    busy = false;
    error;

    @wire(getActiveProvider)
    wiredProvider({ data, error }) {
        if (data) {
            this.provider = data;
        } else if (error) {
            this.provider = 'Mock';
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

    get statusClass() {
        const s = this.charge?.Status__c;
        if (s === 'Paid') return 'slds-text-color_success';
        if (s === 'Failed' || s === 'Divergent') return 'slds-text-color_error';
        return 'slds-text-color_default';
    }

    get qrSrc() {
        const raw = this.charge?.QrBase64__c;
        if (!raw) return null;
        if (raw.startsWith('data:')) return raw;
        return `data:image/png;base64,${raw}`;
    }

    get showQr() {
        return !!this.qrSrc;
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
        try {
            this.charge = await syncCharge({ chargeId: this.charge.Id });
            this.toast('Status atualizado', this.charge.Status__c, 'success');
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
        try {
            this.charge = await simulatePayment({ chargeId: this.charge.Id });
            this.toast('Pagamento simulado', 'Opportunity marcada como Closed Won.', 'success');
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
            // fallback for non-secure contexts
            const area = this.template.querySelector('textarea');
            if (area) {
                area.select();
                document.execCommand('copy');
                this.toast('Copiado', 'Código PIX copiado.', 'success');
            }
        }
    }

    messageFrom(e) {
        return e?.body?.message || e?.message || 'Unexpected error';
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
