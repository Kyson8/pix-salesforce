import { createElement } from 'lwc';
import PixQrPanel from 'c/pixQrPanel';
import { getRecord } from 'lightning/uiRecordApi';
import getActiveProvider from '@salesforce/apex/PixChargeController.getActiveProvider';
import getLatestCharge from '@salesforce/apex/PixChargeController.getLatestCharge';
import syncCharge from '@salesforce/apex/PixChargeController.syncCharge';
import simulatePayment from '@salesforce/apex/PixChargeController.simulatePayment';

jest.mock(
    '@salesforce/apex/PixChargeController.getLatestCharge',
    () => ({ default: jest.fn() }),
    { virtual: true }
);
jest.mock(
    '@salesforce/apex/PixChargeController.generateCharge',
    () => ({ default: jest.fn() }),
    { virtual: true }
);
jest.mock(
    '@salesforce/apex/PixChargeController.getActiveProvider',
    () => {
        const { createApexTestWireAdapter } = require('@salesforce/sfdx-lwc-jest');
        return { default: createApexTestWireAdapter(jest.fn()) };
    },
    { virtual: true }
);
jest.mock('@salesforce/apex/PixChargeController.syncCharge', () => ({ default: jest.fn() }), {
    virtual: true
});
jest.mock('@salesforce/apex/PixChargeController.simulatePayment', () => ({ default: jest.fn() }), {
    virtual: true
});
jest.mock(
    'lightning/uiRecordApi',
    () => {
        const { createLdsTestWireAdapter } = require('@salesforce/sfdx-lwc-jest');
        return {
            getRecord: createLdsTestWireAdapter(jest.fn()),
            getRecordNotifyChange: jest.fn()
        };
    },
    { virtual: true }
);

async function flushPromises() {
    await Promise.resolve();
    await Promise.resolve();
}

function clearDocument() {
    while (document.body.firstChild) {
        document.body.removeChild(document.body.firstChild);
    }
}

function charge(status, extra = {}) {
    return {
        Id: 'a01bm0000000001AAA',
        Name: 'PIX-00001',
        Amount__c: 10,
        Status__c: status,
        Provider__c: 'MercadoPago',
        CopyPaste__c: '000201pix-test',
        QrBase64__c: 'abc',
        ...extra
    };
}

async function render({ chargeData, status = 'Pending', oppClosed = false, amount = 10 } = {}) {
    clearDocument();
    getLatestCharge.mockResolvedValue(
        chargeData !== undefined ? chargeData : status ? charge(status) : null
    );
    const element = createElement('c-pix-qr-panel', { is: PixQrPanel });
    element.recordId = '006bm000000000000001AAA';
    document.body.appendChild(element);
    getActiveProvider.emit('Mock');
    getRecord.emit({
        fields: {
            Amount: { value: amount },
            IsClosed: { value: oppClosed }
        }
    });
    await flushPromises();
    return element;
}

function button(element, label) {
    return [...element.shadowRoot.querySelectorAll('lightning-button')].find(
        (candidate) => candidate.label === label
    );
}

describe('pixQrPanel payment states', () => {
    afterEach(() => {
        clearDocument();
        jest.clearAllMocks();
    });

    it('shows QR and copy code only while Pending', async () => {
        const pending = await render();
        expect(pending.shadowRoot.querySelector('.qr')).not.toBeNull();
        expect(pending.shadowRoot.querySelector('.emv')).not.toBeNull();
        expect(button(pending, 'Copiar código')).toBeTruthy();

        const hiddenStates = ['Failed', 'Expired', 'Divergent', 'Refunded', 'ChargedBack', 'Paid'];
        for (const status of hiddenStates) {
            // eslint-disable-next-line no-await-in-loop
            const element = await render({ status });
            expect(element.shadowRoot.querySelector('.qr')).toBeNull();
            expect(element.shadowRoot.querySelector('.emv')).toBeNull();
            expect(button(element, 'Copiar código')).toBeFalsy();
        }
    });

    it('offers a new charge only after Expired or Failed, on an open Opportunity', async () => {
        expect(button(await render({ status: null }), 'Gerar PIX')).toBeTruthy();
        expect(button(await render({ status: 'Expired' }), 'Gerar novo')).toBeTruthy();
        expect(button(await render({ status: 'Failed' }), 'Gerar novo')).toBeTruthy();

        const blockedStates = ['Pending', 'Divergent', 'Paid', 'Refunded', 'ChargedBack'];
        for (const status of blockedStates) {
            // eslint-disable-next-line no-await-in-loop
            expect(button(await render({ status }), 'Gerar novo')).toBeFalsy();
        }
        expect(button(await render({ status: null, oppClosed: true }), 'Gerar PIX')).toBeFalsy();
        expect(
            button(await render({ status: 'Failed', oppClosed: true }), 'Gerar novo')
        ).toBeFalsy();
    });

    it('shows Simulate only for a Pending Mock charge', async () => {
        const element = await render({ chargeData: charge('Pending', { Provider__c: 'Mock' }) });
        expect(button(element, 'Simular pagamento')).toBeTruthy();
        expect(button(await render(), 'Simular pagamento')).toBeFalsy();

        expect(
            button(await render({ chargeData: charge('Failed', { Provider__c: 'Mock' }) }), 'Simular pagamento')
        ).toBeFalsy();
    });

    it('allows checking a Paid charge for a refund', async () => {
        expect(button(await render({ status: 'Paid' }), 'Sincronizar')).toBeTruthy();
    });

    it('clears an old error after a successful sync', async () => {
        const element = await render();
        syncCharge.mockRejectedValueOnce({ body: { message: 'falha antiga' } });
        button(element, 'Sincronizar').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('.banner-error').textContent).toContain(
            'falha antiga'
        );

        syncCharge.mockResolvedValue(charge('Paid'));
        button(element, 'Sincronizar').click();
        await flushPromises();

        expect(syncCharge).toHaveBeenLastCalledWith({ chargeId: charge('Paid').Id });
        expect(element.shadowRoot.querySelector('.banner-error')).toBeNull();
        expect(element.shadowRoot.querySelector('.paid-block')).not.toBeNull();
    });

    it('keeps the backend reconciliation error visible', async () => {
        const element = await render();
        syncCharge.mockResolvedValue(charge('Pending', { LastError__c: 'HTTP 503' }));

        button(element, 'Sincronizar').click();
        await flushPromises();

        expect(element.shadowRoot.querySelector('.banner-error').textContent).toContain('HTTP 503');
        expect(element.shadowRoot.querySelector('.emv')).not.toBeNull();
    });

    it('clears an old error after a successful simulation', async () => {
        const element = await render({ chargeData: charge('Pending', { Provider__c: 'Mock' }) });
        simulatePayment.mockRejectedValueOnce({ body: { message: 'falha antiga' } });
        button(element, 'Simular pagamento').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('.banner-error').textContent).toContain(
            'falha antiga'
        );

        simulatePayment.mockResolvedValue(charge('Paid', { Provider__c: 'Mock' }));
        button(element, 'Simular pagamento').click();
        await flushPromises();

        expect(element.shadowRoot.querySelector('.banner-error')).toBeNull();
        expect(element.shadowRoot.querySelector('.paid-block')).not.toBeNull();
    });
});
