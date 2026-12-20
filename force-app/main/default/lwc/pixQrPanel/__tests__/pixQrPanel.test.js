import { createElement } from "lwc";
import PixQrPanel from "c/pixQrPanel";
import { getRecord } from "lightning/uiRecordApi";
import getActiveProvider from "@salesforce/apex/PixChargeController.getActiveProvider";
import getLatestCharge from "@salesforce/apex/PixChargeController.getLatestCharge";
import generateCharge from "@salesforce/apex/PixChargeController.generateCharge";
import syncCharge from "@salesforce/apex/PixChargeController.syncCharge";
import simulatePayment from "@salesforce/apex/PixChargeController.simulatePayment";

jest.mock(
  "@salesforce/apex/PixChargeController.getLatestCharge",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PixChargeController.generateCharge",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PixChargeController.getActiveProvider",
  () => {
    const { createApexTestWireAdapter } = require("@salesforce/sfdx-lwc-jest");
    return { default: createApexTestWireAdapter(jest.fn()) };
  },
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PixChargeController.syncCharge",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PixChargeController.simulatePayment",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "lightning/uiRecordApi",
  () => {
    const { createLdsTestWireAdapter } = require("@salesforce/sfdx-lwc-jest");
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
    Id: "a01bm0000000001AAA",
    Name: "PIX-00001",
    Amount__c: 10,
    Status__c: status,
    Provider__c: "MercadoPago",
    CopyPaste__c: "000201pix-test",
    QrBase64__c: "abc",
    ...extra
  };
}

async function render({
  chargeData,
  status = "Pending",
  oppClosed = false,
  amount = 10,
  provider = "Mock",
  providerError = false,
  recordId = "006bm000000000000001AAA"
} = {}) {
  clearDocument();
  getLatestCharge.mockResolvedValue(
    chargeData !== undefined ? chargeData : status ? charge(status) : null
  );
  const element = createElement("c-pix-qr-panel", { is: PixQrPanel });
  element.recordId = recordId;
  document.body.appendChild(element);
  if (providerError) {
    getActiveProvider.error(new Error("provider lookup failed"));
  } else {
    getActiveProvider.emit(provider);
  }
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
  return [...element.shadowRoot.querySelectorAll("lightning-button")].find(
    (candidate) => candidate.label === label
  );
}

describe("pixQrPanel payment states", () => {
  afterEach(() => {
    clearDocument();
    jest.clearAllMocks();
  });

  it("shows QR and copy code only while Pending", async () => {
    const pending = await render();
    expect(pending.shadowRoot.querySelector(".qr")).not.toBeNull();
    expect(pending.shadowRoot.querySelector(".emv")).not.toBeNull();
    expect(button(pending, "Copiar código")).toBeTruthy();

    const hiddenStates = [
      "Failed",
      "Expired",
      "Divergent",
      "Refunded",
      "ChargedBack",
      "PartiallyRefunded",
      "Paid"
    ];
    for (const status of hiddenStates) {
      // eslint-disable-next-line no-await-in-loop
      const element = await render({ status });
      expect(element.shadowRoot.querySelector(".qr")).toBeNull();
      expect(element.shadowRoot.querySelector(".emv")).toBeNull();
      expect(button(element, "Copiar código")).toBeFalsy();
    }
  });

  it("offers a new charge only after Expired or Failed, on an open Opportunity", async () => {
    expect(button(await render({ status: null }), "Gerar PIX")).toBeTruthy();
    expect(
      button(await render({ status: "Expired" }), "Gerar novo")
    ).toBeTruthy();
    expect(
      button(await render({ status: "Failed" }), "Gerar novo")
    ).toBeTruthy();

    const blockedStates = [
      "Pending",
      "Divergent",
      "Paid",
      "Refunded",
      "ChargedBack",
      "PartiallyRefunded"
    ];
    for (const status of blockedStates) {
      // eslint-disable-next-line no-await-in-loop
      expect(button(await render({ status }), "Gerar novo")).toBeFalsy();
    }
    expect(
      button(await render({ status: null, oppClosed: true }), "Gerar PIX")
    ).toBeFalsy();
    expect(
      button(await render({ status: "Failed", oppClosed: true }), "Gerar novo")
    ).toBeFalsy();
  });

  it("replaces an expired Pending charge and hides its payment code", async () => {
    const expired = charge("Pending", {
      ExpiresAt__c: "2000-01-01T00:00:00.000Z"
    });
    const element = await render({ chargeData: expired });

    expect(element.shadowRoot.querySelector(".qr")).toBeNull();
    expect(element.shadowRoot.querySelector(".emv")).toBeNull();
    expect(element.shadowRoot.querySelector(".badge").textContent).toBe(
      "Expirado"
    );
    expect(button(element, "Gerar novo")).toBeTruthy();
    expect(button(element, "Simular pagamento")).toBeFalsy();
  });

  it("offers a new charge for a pending Mock after the active provider changes", async () => {
    const element = await render({
      chargeData: charge("Pending", { Provider__c: "Mock" }),
      provider: "MercadoPago"
    });

    expect(button(element, "Gerar novo")).toBeTruthy();
    expect(button(element, "Simular pagamento")).toBeFalsy();
  });

  it("does not label the active provider as Mock when its lookup fails", async () => {
    const element = await render({ status: null, providerError: true });

    expect(element.shadowRoot.querySelector(".meta-value").textContent).toBe(
      "Indisponível"
    );
    expect(button(element, "Simular pagamento")).toBeFalsy();
  });

  it("shows the active provider returned by Apex on an empty Opportunity", async () => {
    const element = await render({
      status: null,
      provider: "MercadoPago"
    });

    expect(element.shadowRoot.querySelector(".meta-value").textContent).toBe(
      "Mercado Pago"
    );
    expect(button(element, "Gerar PIX")).toBeTruthy();
    expect(button(element, "Simular pagamento")).toBeFalsy();
  });

  it("shows Simulate only for a Pending Mock charge", async () => {
    const element = await render({
      chargeData: charge("Pending", { Provider__c: "Mock" })
    });
    expect(button(element, "Simular pagamento")).toBeTruthy();
    expect(button(await render(), "Simular pagamento")).toBeFalsy();

    expect(
      button(
        await render({ chargeData: charge("Failed", { Provider__c: "Mock" }) }),
        "Simular pagamento"
      )
    ).toBeFalsy();
  });

  it("allows checking a Paid charge for a refund", async () => {
    expect(
      button(await render({ status: "Paid" }), "Sincronizar")
    ).toBeTruthy();
  });

  it("loads a new charge when recordId changes on the same component instance", async () => {
    const element = await render({ recordId: "006bm000000000000001AAA" });
    const chargeB = charge("Paid", { Id: "a01bm0000000002AAA", Name: "PIX-B" });
    getLatestCharge.mockImplementation(({ opportunityId }) =>
      Promise.resolve(
        opportunityId === "006bm000000000000002AAA"
          ? chargeB
          : charge("Pending", { Name: "PIX-A" })
      )
    );

    element.recordId = "006bm000000000000002AAA";
    await flushPromises();

    expect(getLatestCharge).toHaveBeenLastCalledWith({
      opportunityId: "006bm000000000000002AAA"
    });
    expect(
      element.shadowRoot.querySelector(".paid-meta").textContent
    ).toContain("PIX-B");
  });

  it("discards a late response from the previous Opportunity", async () => {
    let resolveA;
    let resolveB;
    const pendingA = new Promise((resolve) => {
      resolveA = resolve;
    });
    const pendingB = new Promise((resolve) => {
      resolveB = resolve;
    });
    clearDocument();
    getLatestCharge.mockImplementation(({ opportunityId }) => {
      return opportunityId === "006bm000000000000001AAA" ? pendingA : pendingB;
    });
    const element = createElement("c-pix-qr-panel", { is: PixQrPanel });
    element.recordId = "006bm000000000000001AAA";
    document.body.appendChild(element);
    getActiveProvider.emit("Mock");
    getRecord.emit({
      fields: { Amount: { value: 10 }, IsClosed: { value: false } }
    });
    await flushPromises();

    element.recordId = "006bm000000000000002AAA";
    await flushPromises();
    resolveB(charge("Paid", { Id: "a01bm0000000002AAA", Name: "PIX-B" }));
    await flushPromises();
    resolveA(charge("Pending", { Id: "a01bm0000000001AAA", Name: "PIX-A" }));
    await flushPromises();

    expect(
      element.shadowRoot.querySelector(".paid-meta").textContent
    ).toContain("PIX-B");
  });

  it("clears an old error after a successful sync", async () => {
    const element = await render();
    syncCharge.mockRejectedValueOnce({ body: { message: "falha antiga" } });
    button(element, "Sincronizar").click();
    await flushPromises();
    expect(
      element.shadowRoot.querySelector(".banner-error").textContent
    ).toContain("falha antiga");

    syncCharge.mockResolvedValue(charge("Paid"));
    button(element, "Sincronizar").click();
    await flushPromises();

    expect(syncCharge).toHaveBeenLastCalledWith({
      chargeId: charge("Paid").Id
    });
    expect(element.shadowRoot.querySelector(".banner-error")).toBeNull();
    expect(element.shadowRoot.querySelector(".paid-block")).not.toBeNull();
  });

  it("keeps the backend reconciliation error visible", async () => {
    const element = await render();
    syncCharge.mockResolvedValue(
      charge("Pending", { LastError__c: "HTTP 503" })
    );

    button(element, "Sincronizar").click();
    await flushPromises();

    expect(
      element.shadowRoot.querySelector(".banner-error").textContent
    ).toContain("HTTP 503");
    expect(element.shadowRoot.querySelector(".emv")).not.toBeNull();
  });

  it("clears an old error after a successful simulation", async () => {
    const element = await render({
      chargeData: charge("Pending", { Provider__c: "Mock" })
    });
    simulatePayment.mockRejectedValueOnce({
      body: { message: "falha antiga" }
    });
    button(element, "Simular pagamento").click();
    await flushPromises();
    expect(
      element.shadowRoot.querySelector(".banner-error").textContent
    ).toContain("falha antiga");

    simulatePayment.mockResolvedValue(charge("Paid", { Provider__c: "Mock" }));
    button(element, "Simular pagamento").click();
    await flushPromises();

    expect(element.shadowRoot.querySelector(".banner-error")).toBeNull();
    expect(element.shadowRoot.querySelector(".paid-block")).not.toBeNull();
  });

  it("does not report success when simulation returns Divergent", async () => {
    const element = await render({
      chargeData: charge("Pending", { Provider__c: "Mock" })
    });
    const toastHandler = jest.fn();
    element.addEventListener("lightning__showtoast", toastHandler);
    simulatePayment.mockResolvedValue(
      charge("Divergent", {
        Provider__c: "Mock",
        LastError__c: "Another PIX charge is already paid for this Opportunity."
      })
    );

    button(element, "Simular pagamento").click();
    await flushPromises();

    expect(toastHandler.mock.calls.at(-1)[0].detail.variant).toBe("error");
    expect(
      element.shadowRoot.querySelector(".banner-error").textContent
    ).toContain("already paid");
    expect(element.shadowRoot.querySelector(".paid-block")).toBeNull();
  });

  it("shows a persisted Failed charge and an error toast from Generate", async () => {
    const element = await render({ status: null });
    const toastHandler = jest.fn();
    element.addEventListener("lightning__showtoast", toastHandler);
    generateCharge.mockResolvedValue(
      charge("Failed", {
        Id: "a01bm0000000002AAA",
        Name: "PIX-FAIL",
        LastError__c: "HTTP 400: bad request"
      })
    );

    button(element, "Gerar PIX").click();
    await flushPromises();

    expect(toastHandler.mock.calls.at(-1)[0].detail.variant).toBe("error");
    expect(
      element.shadowRoot.querySelector(".banner-error").textContent
    ).toContain("HTTP 400");
    expect(element.shadowRoot.querySelector(".badge").textContent).toBe(
      "Falhou"
    );
    expect(button(element, "Gerar novo")).toBeTruthy();
  });
});
