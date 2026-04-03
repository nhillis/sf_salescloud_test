/**
 * AgiloftService
 *
 * Handles outbound REST API calls to Agiloft for:
 *   1. Creating a contract record (POST /ewws/{kb}/{table})
 *   2. Uploading a file attachment to an existing Agiloft contract
 *      (POST /ewws/{kb}/{table}/{id}/files)
 *
 * Configuration:
 *   - Named Credential "Agiloft_API" stores the base URL and Basic-auth credentials.
 *     Update Setup > Named Credentials > Agiloft API with your server URL,
 *     Agiloft username, and password before deploying to production.
 *   - Custom Metadata "Agiloft_Settings__mdt" (record "Default") stores the
 *     knowledge-base name and contract table name.
 */
public with sharing class AgiloftService {

    // Named credential label — drives both the endpoint base URL and Basic auth header
    private static final String NAMED_CREDENTIAL = 'callout:Agiloft_API';

    // -------------------------------------------------------------------------
    // Inner classes
    // -------------------------------------------------------------------------

    /** Represents the result of a contract-creation call to Agiloft. */
    public class ContractResult {
        /** True if the HTTP call succeeded and Agiloft returned a record ID. */
        public Boolean success { get; set; }
        /** The Agiloft-assigned record ID for the newly created contract. */
        public String  agiloftId { get; set; }
        /** Human-readable error message when success = false. */
        public String  errorMessage { get; set; }

        public ContractResult() {
            this.success = false;
        }
    }

    /** Represents the result of a file-upload call to Agiloft. */
    public class AttachmentResult {
        public Boolean success      { get; set; }
        public String  errorMessage { get; set; }

        public AttachmentResult() {
            this.success = false;
        }
    }

    // -------------------------------------------------------------------------
    // Public API
    // -------------------------------------------------------------------------

    /**
     * createContract
     *
     * Sends contract fields to Agiloft and returns the new Agiloft record ID.
     *
     * API call 1 of 2:
     *   POST {namedCredential}/{kbName}/{contractTable}
     *   Content-Type: application/json
     *   Body: JSON object mapping Agiloft field names to values
     *
     * @param contract  The Salesforce Agiloft_Contract__c record to send.
     * @return          ContractResult with success flag and Agiloft record ID.
     */
    public static ContractResult createContract(Agiloft_Contract__c contract) {
        ContractResult result = new ContractResult();

        try {
            Agiloft_Settings__mdt settings = getSettings();
            String endpoint = buildEndpoint(settings.KB_Name__c, settings.Contract_Table_Name__c);

            String body = buildContractPayload(contract);

            HttpRequest req = new HttpRequest();
            req.setEndpoint(endpoint);
            req.setMethod('POST');
            req.setHeader('Content-Type', 'application/json');
            req.setHeader('Accept', 'application/json');
            req.setBody(body);

            HttpResponse res = new Http().send(req);

            if (res.getStatusCode() == 200 || res.getStatusCode() == 201) {
                Map<String, Object> responseMap =
                    (Map<String, Object>) JSON.deserializeUntyped(res.getBody());

                // Agiloft REST API returns the record under key "id" or inside a "result" wrapper
                Object idValue = responseMap.containsKey('id')
                    ? responseMap.get('id')
                    : getNestedId(responseMap);

                if (idValue != null) {
                    result.success    = true;
                    result.agiloftId  = String.valueOf(idValue);
                } else {
                    result.errorMessage = 'Contract created but no ID returned. Response: ' + res.getBody();
                }
            } else {
                result.errorMessage = 'HTTP ' + res.getStatusCode() + ': ' + res.getBody();
            }
        } catch (Exception ex) {
            result.errorMessage = ex.getMessage();
        }

        return result;
    }

    /**
     * uploadAttachment
     *
     * Uploads a single file to an existing Agiloft contract record.
     *
     * API call 2 of 2:
     *   POST {namedCredential}/{kbName}/{contractTable}/{agiloftContractId}/files
     *   Content-Type: multipart/form-data; boundary={boundary}
     *   Body: multipart body containing the file bytes
     *
     * @param agiloftContractId  The Agiloft record ID returned by createContract().
     * @param fileName           Original file name (e.g. "contract_draft.pdf").
     * @param fileBody           Raw file bytes as a Blob.
     * @param contentType        MIME type (e.g. "application/pdf", "image/png").
     * @return                   AttachmentResult with success flag.
     */
    public static AttachmentResult uploadAttachment(
        String agiloftContractId,
        String fileName,
        Blob   fileBody,
        String contentType
    ) {
        AttachmentResult result = new AttachmentResult();

        try {
            Agiloft_Settings__mdt settings = getSettings();
            String endpoint = buildEndpoint(settings.KB_Name__c, settings.Contract_Table_Name__c)
                + '/' + EncodingUtil.urlEncode(agiloftContractId, 'UTF-8')
                + '/files';

            // Build multipart/form-data body manually
            String boundary = '----SalesforceBoundary' + String.valueOf(DateTime.now().getTime());
            String bodyStr  = buildMultipartBody(boundary, fileName, fileBody, contentType);
            Blob   bodyBlob = Blob.valueOf(bodyStr);

            HttpRequest req = new HttpRequest();
            req.setEndpoint(endpoint);
            req.setMethod('POST');
            req.setHeader('Content-Type', 'multipart/form-data; boundary=' + boundary);
            req.setHeader('Accept', 'application/json');
            req.setBodyAsBlob(bodyBlob);

            HttpResponse res = new Http().send(req);

            if (res.getStatusCode() == 200 || res.getStatusCode() == 201) {
                result.success = true;
            } else {
                result.errorMessage = 'HTTP ' + res.getStatusCode() + ': ' + res.getBody();
            }
        } catch (Exception ex) {
            result.errorMessage = ex.getMessage();
        }

        return result;
    }

    // -------------------------------------------------------------------------
    // Private helpers
    // -------------------------------------------------------------------------

    /** Loads the single "Default" Agiloft_Settings__mdt record. */
    private static Agiloft_Settings__mdt getSettings() {
        Agiloft_Settings__mdt settings =
            Agiloft_Settings__mdt.getInstance('Default');

        if (settings == null) {
            throw new AgiloftException(
                'Agiloft_Settings__mdt record "Default" not found. '
                + 'Please configure the KB Name and Contract Table Name.'
            );
        }
        return settings;
    }

    /** Constructs the full REST endpoint for a given KB and table. */
    private static String buildEndpoint(String kbName, String tableName) {
        // Named credential base URL already ends with /ewws/
        return NAMED_CREDENTIAL + EncodingUtil.urlEncode(kbName, 'UTF-8')
            + '/' + EncodingUtil.urlEncode(tableName, 'UTF-8');
    }

    /**
     * Serialises the Salesforce contract record into the JSON payload expected
     * by Agiloft's REST API.
     *
     * Field mapping — update these keys to match your Agiloft field names:
     *   Salesforce field             → Agiloft field name
     *   Name                         → "Title"
     *   Contract_Start_Date__c       → "Start Date"
     *   Contract_End_Date__c         → "Expiration Date"
     *   Contract_Value__c            → "Contract Value"
     *   Status__c                    → "Status"
     *   Contract_Type__c             → "Type"
     *   Contract_Owner_Name__c       → "Responsible Party"
     *   Description__c               → "Description"
     *   Notes__c                     → "Notes"
     *   Renewal_Date__c              → "Renewal Date"
     */
    private static String buildContractPayload(Agiloft_Contract__c c) {
        Map<String, Object> fields = new Map<String, Object>();

        fields.put('Title',              c.Name);
        fields.put('Start Date',         c.Contract_Start_Date__c != null
                                            ? String.valueOf(c.Contract_Start_Date__c) : null);
        fields.put('Expiration Date',    c.Contract_End_Date__c != null
                                            ? String.valueOf(c.Contract_End_Date__c) : null);
        fields.put('Renewal Date',       c.Renewal_Date__c != null
                                            ? String.valueOf(c.Renewal_Date__c) : null);
        fields.put('Contract Value',     c.Contract_Value__c);
        fields.put('Status',             c.Status__c);
        fields.put('Type',               c.Contract_Type__c);
        fields.put('Responsible Party',  c.Contract_Owner_Name__c);
        fields.put('Description',        c.Description__c);
        fields.put('Notes',              c.Notes__c);

        // Remove null values to avoid overwriting Agiloft defaults
        Map<String, Object> cleanFields = new Map<String, Object>();
        for (String key : fields.keySet()) {
            if (fields.get(key) != null) {
                cleanFields.put(key, fields.get(key));
            }
        }

        return JSON.serialize(cleanFields);
    }

    /**
     * Builds a minimal multipart/form-data body for binary file upload.
     * Uses base64 encoding of the file to keep the body within Apex string limits.
     * The file part is named "file" — adjust if Agiloft expects a different part name.
     */
    private static String buildMultipartBody(
        String boundary,
        String fileName,
        Blob   fileBody,
        String contentType
    ) {
        String CRLF = '\r\n';
        String base64Data = EncodingUtil.base64Encode(fileBody);

        String body = '--' + boundary + CRLF
            + 'Content-Disposition: form-data; name="file"; filename="'
                + fileName.replace('"', '') + '"' + CRLF
            + 'Content-Type: ' + contentType + CRLF
            + 'Content-Transfer-Encoding: base64' + CRLF
            + CRLF
            + base64Data + CRLF
            + '--' + boundary + '--' + CRLF;

        return body;
    }

    /**
     * Attempts to extract a record ID from a nested Agiloft response structure,
     * e.g. { "result": { "id": 42, ... } }
     */
    private static Object getNestedId(Map<String, Object> responseMap) {
        if (responseMap.containsKey('result')) {
            Object resultObj = responseMap.get('result');
            if (resultObj instanceof Map<String, Object>) {
                Map<String, Object> resultMap = (Map<String, Object>) resultObj;
                if (resultMap.containsKey('id')) {
                    return resultMap.get('id');
                }
            }
        }
        return null;
    }

    // -------------------------------------------------------------------------
    // Custom exception
    // -------------------------------------------------------------------------
    public class AgiloftException extends Exception {}
}
