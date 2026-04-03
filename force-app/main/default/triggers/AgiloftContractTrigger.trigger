/**
 * AgiloftContractTrigger
 *
 * Fires on Agiloft_Contract__c insert/update.
 *
 * Sync rules:
 *   - On INSERT of a new contract, enqueue a sync job regardless of status.
 *   - On UPDATE, enqueue a sync job only when the Status changes to "Active"
 *     and the contract has not already been synced to Agiloft.
 *
 * Adjust the conditions below to match your business rules.
 */
trigger AgiloftContractTrigger on Agiloft_Contract__c (after insert, after update) {

    Set<Id> contractIdsToSync = new Set<Id>();

    for (Agiloft_Contract__c contract : Trigger.new) {
        if (Trigger.isInsert) {
            // Sync every new contract immediately
            contractIdsToSync.add(contract.Id);

        } else if (Trigger.isUpdate) {
            Agiloft_Contract__c oldContract = Trigger.oldMap.get(contract.Id);
            Boolean statusChangedToActive =
                contract.Status__c == 'Active' && oldContract.Status__c != 'Active';
            Boolean notYetSynced =
                String.isBlank(contract.Agiloft_Contract_Id__c);

            if (statusChangedToActive && notYetSynced) {
                contractIdsToSync.add(contract.Id);
            }
        }
    }

    // Enqueue one Queueable per contract so each gets its own callout context
    for (Id contractId : contractIdsToSync) {
        System.enqueueJob(new AgiloftContractSync(contractId));
    }
}
