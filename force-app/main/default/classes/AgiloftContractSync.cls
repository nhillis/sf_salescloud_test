/**
 * AgiloftContractSync
 *
 * Queueable class that orchestrates the two-step Agiloft sync for one contract:
 *   Step 1 — Create the contract record in Agiloft and store the returned ID.
 *   Step 2 — For each Salesforce File (ContentVersion) linked to the contract,
 *             upload the file to the Agiloft contract via a second API call.
 *
 * Enqueue from a trigger or Apex like:
 *   System.enqueueJob(new AgiloftContractSync(contractId));
 */
public with sharing class AgiloftContractSync implements Queueable, Database.AllowsCallouts {

    private Id contractId;

    public AgiloftContractSync(Id contractId) {
        this.contractId = contractId;
    }

    public void execute(QueueableContext ctx) {
        // -----------------------------------------------------------------------
        // Load the contract record
        // -----------------------------------------------------------------------
        Agiloft_Contract__c contract = [
            SELECT Id, Name,
                   Contract_Start_Date__c, Contract_End_Date__c, Renewal_Date__c,
                   Contract_Value__c, Status__c, Contract_Type__c,
                   Contract_Owner_Name__c, Description__c, Notes__c,
                   Account__r.Name,
                   Agiloft_Contract_Id__c, Agiloft_Sync_Status__c
            FROM   Agiloft_Contract__c
            WHERE  Id = :contractId
            LIMIT  1
        ];

        // -----------------------------------------------------------------------
        // Step 1: Create contract in Agiloft
        // -----------------------------------------------------------------------
        AgiloftService.ContractResult createResult =
            AgiloftService.createContract(contract);

        if (!createResult.success) {
            markError(contract, 'Contract creation failed: ' + createResult.errorMessage);
            return;
        }

        contract.Agiloft_Contract_Id__c = createResult.agiloftId;
        contract.Agiloft_Sync_Status__c = 'Synced';
        contract.Agiloft_Sync_Error__c  = null;

        // -----------------------------------------------------------------------
        // Step 2: Upload all linked Salesforce Files to the Agiloft contract
        // -----------------------------------------------------------------------
        List<ContentVersion> files = getLinkedFiles(contractId);

        List<String> uploadErrors = new List<String>();
        for (ContentVersion cv : files) {
            AgiloftService.AttachmentResult uploadResult =
                AgiloftService.uploadAttachment(
                    createResult.agiloftId,
                    cv.PathOnClient,
                    cv.VersionData,
                    cv.FileType != null ? mimeType(cv.FileType) : 'application/octet-stream'
                );

            if (!uploadResult.success) {
                uploadErrors.add(cv.PathOnClient + ': ' + uploadResult.errorMessage);
            }
        }

        if (!uploadErrors.isEmpty()) {
            // Contract was created but some files failed — record partial success
            contract.Agiloft_Sync_Status__c = 'Error';
            contract.Agiloft_Sync_Error__c  =
                'Contract synced (ID: ' + createResult.agiloftId + ') but '
                + uploadErrors.size() + ' attachment(s) failed:\n'
                + String.join(uploadErrors, '\n');
        }

        // -----------------------------------------------------------------------
        // Persist sync status back to Salesforce (update without sharing check
        // so the system user running the queueable can always write)
        // -----------------------------------------------------------------------
        update contract;
    }

    // -------------------------------------------------------------------------
    // Private helpers
    // -------------------------------------------------------------------------

    /** Fetches all ContentVersion records (files) linked to the given contract. */
    private static List<ContentVersion> getLinkedFiles(Id recordId) {
        List<ContentDocumentLink> links = [
            SELECT ContentDocumentId
            FROM   ContentDocumentLink
            WHERE  LinkedEntityId = :recordId
        ];

        if (links.isEmpty()) {
            return new List<ContentVersion>();
        }

        Set<Id> docIds = new Set<Id>();
        for (ContentDocumentLink cdl : links) {
            docIds.add(cdl.ContentDocumentId);
        }

        return [
            SELECT Id, Title, PathOnClient, FileType, VersionData
            FROM   ContentVersion
            WHERE  ContentDocumentId IN :docIds
              AND  IsLatest = true
        ];
    }

    /** Marks a contract as errored and persists the reason. */
    private static void markError(Agiloft_Contract__c contract, String message) {
        contract.Agiloft_Sync_Status__c = 'Error';
        contract.Agiloft_Sync_Error__c  = message;
        update contract;
    }

    /**
     * Maps Salesforce FileType values to MIME types.
     * Extend this map as needed for other file types your org may use.
     */
    private static String mimeType(String fileType) {
        Map<String, String> mimeMap = new Map<String, String>{
            'PDF'  => 'application/pdf',
            'DOC'  => 'application/msword',
            'DOCX' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
            'XLS'  => 'application/vnd.ms-excel',
            'XLSX' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            'PNG'  => 'image/png',
            'JPG'  => 'image/jpeg',
            'JPEG' => 'image/jpeg',
            'TXT'  => 'text/plain',
            'CSV'  => 'text/csv',
            'ZIP'  => 'application/zip'
        };
        String upper = fileType.toUpperCase();
        return mimeMap.containsKey(upper) ? mimeMap.get(upper) : 'application/octet-stream';
    }
}
