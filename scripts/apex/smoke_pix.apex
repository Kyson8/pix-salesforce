Opportunity opp = new Opportunity(
    Name = 'Smoke PIX Mock',
    StageName = 'Prospecting',
    CloseDate = Date.today().addDays(10),
    Amount = 99.90
);
insert opp;
Pix_Charge__c charge = PixChargeService.createForOpportunity(opp.Id);
System.debug('Created ' + charge.Name + ' status=' + charge.Status__c);
Pix_Charge__c paid = PixReconcileService.simulateMockPayment(charge.Id);
System.debug('Paid status=' + paid.Status__c);
Opportunity updated = [SELECT StageName FROM Opportunity WHERE Id = :opp.Id];
System.debug('Opportunity stage=' + updated.StageName);
System.assertEquals('Paid', paid.Status__c);
System.assertEquals('Closed Won', updated.StageName);
