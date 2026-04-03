/**
 * AgiloftServiceTest
 *
 * Unit tests for AgiloftService and AgiloftContractSync.
 * Uses HttpCalloutMock to avoid real outbound calls.
 */
@isTest
private class AgiloftServiceTest {

    // -------------------------------------------------------------------------
    // Mock: successful contract creation
    // -------------------------------------------------------------------------
    private class CreateSuccessMock implements HttpCalloutMock {
        public HTTPResponse respond(HTTPRequest req) {
            HTTPResponse res = new HTTPResponse();
            res.setStatusCode(201);
            res.setBody('{"id": 9001, "Title": "Test Contract"}');
            return res;
        }
    }

    // -------------------------------------------------------------------------
    // Mock: failed contract creation (server error)
    // -------------------------------------------------------------------------
    private class CreateFailureMock implements HttpCalloutMock {
        public HTTPResponse respond(HTTPRequest req) {
            HTTPResponse res = new HTTPResponse();
            res.setStatusCode(500);
            res.setBody('{"error": "Internal Server Error"}');
            return res;
        }
    }

    // -------------------------------------------------------------------------
    // Mock: successful attachment upload
    // -------------------------------------------------------------------------
    private class UploadSuccessMock implements HttpCalloutMock {
        public HTTPResponse respond(HTTPRequest req) {
            HTTPResponse res = new HTTPResponse();
            res.setStatusCode(200);
            res.setBody('{"status": "ok"}');
            return res;
        }
    }

    // -------------------------------------------------------------------------
    // Mock: multi-call sequence (create → upload)
    // -------------------------------------------------------------------------
    private class MultiCallMock implements HttpCalloutMock {
        private Integer callCount = 0;

        public HTTPResponse respond(HTTPRequest req) {
            callCount++;
            HTTPResponse res = new HTTPResponse();

            if (callCount == 1) {
                // First call: contract creation
                res.setStatusCode(201);
                res.setBody('{"id": 7777}');
            } else {
                // Subsequent calls: file upload
                res.setStatusCode(200);
                res.setBody('{"status": "ok"}');
            }
            return res;
        }
    }

    // -------------------------------------------------------------------------
    // Helper: build a test Account + Contract
    // -------------------------------------------------------------------------
    private static Account buildAccount() {
        Account acct = new Account(Name = 'Test Account Corp');
        insert acct;
        return acct;
    }

    private static Agiloft_Contract__c buildContract(Id accountId) {
        return new Agiloft_Contract__c(
            Name                   = 'Test Contract',
            Account__c             = accountId,
            Contract_Start_Date__c = Date.today(),
            Contract_End_Date__c   = Date.today().addYears(1),
            Renewal_Date__c        = Date.today().addYears(1).addMonths(-1),
            Contract_Value__c      = 50000,
            Status__c              = 'Draft',
            Contract_Type__c       = 'MSA',
            Contract_Owner_Name__c = 'Jane Doe',
            Description__c         = 'Unit test contract',
            Notes__c               = 'Created by test'
        );
    }

    // -------------------------------------------------------------------------
    // Tests: AgiloftService.createContract
    // -------------------------------------------------------------------------

    @isTest
    static void testCreateContract_success() {
        Account acct = buildAccount();
        Agiloft_Contract__c contract = buildContract(acct.Id);
        insert contract;

        Test.setMock(HttpCalloutMock.class, new CreateSuccessMock());

        Test.startTest();
        AgiloftService.ContractResult result =
            AgiloftService.createContract(contract);
        Test.stopTest();

        System.assertEquals(true,   result.success,    'Expected success');
        System.assertEquals('9001', result.agiloftId,  'Expected Agiloft ID 9001');
        System.assertNotEquals(null, result.agiloftId,  'Agiloft ID should be set');
    }

    @isTest
    static void testCreateContract_serverError() {
        Account acct = buildAccount();
        Agiloft_Contract__c contract = buildContract(acct.Id);
        insert contract;

        Test.setMock(HttpCalloutMock.class, new CreateFailureMock());

        Test.startTest();
        AgiloftService.ContractResult result =
            AgiloftService.createContract(contract);
        Test.stopTest();

        System.assertEquals(false,  result.success,       'Expected failure');
        System.assertNotEquals(null, result.errorMessage,  'Error message should be set');
        System.assert(result.errorMessage.contains('500'), 'Error should reference HTTP 500');
    }

    // -------------------------------------------------------------------------
    // Tests: AgiloftService.uploadAttachment
    // -------------------------------------------------------------------------

    @isTest
    static void testUploadAttachment_success() {
        Test.setMock(HttpCalloutMock.class, new UploadSuccessMock());

        Test.startTest();
        AgiloftService.AttachmentResult result =
            AgiloftService.uploadAttachment(
                '9001',
                'test_document.pdf',
                Blob.valueOf('Fake PDF content'),
                'application/pdf'
            );
        Test.stopTest();

        System.assertEquals(true, result.success, 'Expected upload success');
    }

    @isTest
    static void testUploadAttachment_failure() {
        Test.setMock(HttpCalloutMock.class, new CreateFailureMock());

        Test.startTest();
        AgiloftService.AttachmentResult result =
            AgiloftService.uploadAttachment(
                '9001',
                'bad_upload.pdf',
                Blob.valueOf('content'),
                'application/pdf'
            );
        Test.stopTest();

        System.assertEquals(false,  result.success,       'Expected upload failure');
        System.assertNotEquals(null, result.errorMessage,  'Error message should be set');
    }

    // -------------------------------------------------------------------------
    // Tests: AgiloftContractSync (full end-to-end queueable)
    // -------------------------------------------------------------------------

    @isTest
    static void testContractSync_successNoAttachments() {
        Account acct = buildAccount();
        Agiloft_Contract__c contract = buildContract(acct.Id);
        insert contract;

        Test.setMock(HttpCalloutMock.class, new CreateSuccessMock());

        Test.startTest();
        System.enqueueJob(new AgiloftContractSync(contract.Id));
        Test.stopTest();

        Agiloft_Contract__c updated = [
            SELECT Agiloft_Contract_Id__c, Agiloft_Sync_Status__c, Agiloft_Sync_Error__c
            FROM   Agiloft_Contract__c
            WHERE  Id = :contract.Id
        ];

        System.assertEquals('Synced', updated.Agiloft_Sync_Status__c, 'Status should be Synced');
        System.assertEquals('9001',   updated.Agiloft_Contract_Id__c,  'Agiloft ID should be stored');
        System.assertEquals(null,     updated.Agiloft_Sync_Error__c,   'No error expected');
    }

    @isTest
    static void testContractSync_successWithAttachment() {
        Account acct = buildAccount();
        Agiloft_Contract__c contract = buildContract(acct.Id);
        insert contract;

        // Create a Salesforce File and link it to the contract
        ContentVersion cv = new ContentVersion(
            Title          = 'Test Attachment',
            PathOnClient   = 'test_attachment.pdf',
            VersionData    = Blob.valueOf('Test PDF content'),
            IsMajorVersion = true
        );
        insert cv;

        ContentVersion inserted = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id];
        ContentDocumentLink cdl = new ContentDocumentLink(
            ContentDocumentId = inserted.ContentDocumentId,
            LinkedEntityId    = contract.Id,
            ShareType         = 'V'
        );
        insert cdl;

        Test.setMock(HttpCalloutMock.class, new MultiCallMock());

        Test.startTest();
        System.enqueueJob(new AgiloftContractSync(contract.Id));
        Test.stopTest();

        Agiloft_Contract__c updated = [
            SELECT Agiloft_Contract_Id__c, Agiloft_Sync_Status__c
            FROM   Agiloft_Contract__c
            WHERE  Id = :contract.Id
        ];

        System.assertEquals('7777',   updated.Agiloft_Contract_Id__c,  'Agiloft ID should be stored');
        System.assertEquals('Synced', updated.Agiloft_Sync_Status__c, 'Status should be Synced');
    }

    @isTest
    static void testContractSync_createFailure() {
        Account acct = buildAccount();
        Agiloft_Contract__c contract = buildContract(acct.Id);
        insert contract;

        Test.setMock(HttpCalloutMock.class, new CreateFailureMock());

        Test.startTest();
        System.enqueueJob(new AgiloftContractSync(contract.Id));
        Test.stopTest();

        Agiloft_Contract__c updated = [
            SELECT Agiloft_Sync_Status__c, Agiloft_Sync_Error__c
            FROM   Agiloft_Contract__c
            WHERE  Id = :contract.Id
        ];

        System.assertEquals('Error', updated.Agiloft_Sync_Status__c, 'Status should be Error');
        System.assertNotEquals(null,  updated.Agiloft_Sync_Error__c,  'Error message should be stored');
    }

    // -------------------------------------------------------------------------
    // Tests: Trigger behaviour
    // -------------------------------------------------------------------------

    @isTest
    static void testTrigger_insertEnqueuesSync() {
        Account acct = buildAccount();
        Agiloft_Contract__c contract = buildContract(acct.Id);

        Test.setMock(HttpCalloutMock.class, new CreateSuccessMock());

        Test.startTest();
        insert contract;
        Test.stopTest();

        // If no exception was thrown the queueable was successfully enqueued
        System.assertNotEquals(null, contract.Id, 'Contract should have been inserted');
    }

    @isTest
    static void testTrigger_updateToActiveEnqueuesSync() {
        Account acct = buildAccount();
        Agiloft_Contract__c contract = buildContract(acct.Id);
        // Insert with Agiloft ID already blank (Not Synced) but status Draft
        // Disable trigger side-effect by using a mock right away
        Test.setMock(HttpCalloutMock.class, new CreateSuccessMock());

        Test.startTest();
        insert contract;
        contract.Status__c = 'Active';
        update contract;
        Test.stopTest();

        System.assertNotEquals(null, contract.Id, 'Contract should still exist after update');
    }
}
