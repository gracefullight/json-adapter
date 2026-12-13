package com.jsonadapter;

import com.fasterxml.jackson.core.JsonFactory;
import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.core.json.JsonReadFeature;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Properties;

public final class AdapterConfig {
    public boolean debug;
    public String log;
    public String defaultHost = "main";
    public String authHookClass;
    public int pagingDefaultSize = 20;
    public int pagingMaxSize = 100;
    // Default row cap for an unpaged read (contract B.3/B.6): an unpaged
    // read yielding more rows than this answers 400 too_many_rows. A query's
    // own maxRows overrides it; null (unset) means no cap. An invalid
    // configured value is reported by the configuration check and treated
    // as unset at request time. Paged and keyset reads are never capped.
    public Integer pagingMaxRows;
    // Default per-statement time limit in whole seconds for every query
    // (contract B.3.1), applied with Statement.setQueryTimeout. A query's
    // own timeout overrides it; null (unset) means no limit. An invalid
    // configured value is reported by the configuration check and treated
    // as unset at request time.
    public Integer queryTimeout;
    public int filtersMaxInValues = 100;
    // Shared query manifest (contract B.3.2): path to one neutral JSON file
    // whose "queries" object holds the definitions (kind/connection/sql/
    // params/array_params/server_params/filters/keyset/timeout) every
    // adapter can load. Connections are named in the file, never
    // secret-bearing; this config keeps the DSNs and credentials. Null (the
    // default) reads no manifest, exactly as before. Inline queries keep
    // working alongside it; a name declared in both places is reported by
    // the configuration check and answers 500. A missing or unparsable
    // manifest is reported by the check and makes only the manifest queries
    // unavailable. When set, the manifest merges into the hosts at load
    // time (see loadManifest); manifestBroken remembers an unparsable file
    // for the check, and manifestDuplicates the names declared in both.
    public String queryManifest;
    public boolean manifestBroken;
    public final java.util.Set<String> manifestDuplicates = new java.util.LinkedHashSet<>();
    public final Map<String, HostConfig> hosts = new LinkedHashMap<>();
    // A leftover top-level "v3" block and recognisable legacy settings are
    // remembered here for the configuration check; neither is read.
    public boolean legacyV3Block;
    public final java.util.Set<String> legacySettings = new java.util.LinkedHashSet<>();
    public final Map<String, UploadFolder> uploadFolders = new LinkedHashMap<>();
    public final Map<String, UploadType> uploadTypes = new LinkedHashMap<>();
    public String uploadDefaultType = "document";
    // Opt-in upload tracking (contract B.9): the site creates the
    // table in the named connection's database. While set, a successful
    // upload inserts its row before answering 201 (the response gains a
    // "path" field a later write/batch claims), a write carrying "uploads"
    // claims those rows in its transaction, and each upload
    // opportunistically sweeps unclaimed files older than the TTL. Null
    // while unset: uploads behave exactly as before.
    public String uploadTrackingConnection;
    public String uploadTrackingTable;
    public double uploadTrackingTtlHours = 24;

    public static final class HostConfig {
        public String dsn;
        public String jndiDataSource;
        public String user;
        public String password;
        // Idempotency table for keyed writes on this connection (contract
        // B.2.4): the site creates it in this database and names it here; the
        // adapter never creates or cleans it. Null while unset.
        public String idempotencyTable;
        public final Map<String, QueryConfig> queries = new LinkedHashMap<>();
    }

    public static final class QueryConfig {
        public String sql;
        public final List<String> filters = new ArrayList<>();
        // Query fields (docs/backend-contract.md B.3)
        public String kind;
        public String connection;
        public final List<String> params = new ArrayList<>();
        // Array parameters (docs/backend-contract.md B.4): the subset of
        // params sent as a JSON array of scalars; each :name occurrence
        // expands into one bound placeholder per element.
        public final List<String> arrayParams = new ArrayList<>();
        // Server parameters (docs/backend-contract.md B.4): values come
        // only from the auth hook, never from the client.
        public final List<String> serverParams = new ArrayList<>();
        // keyset (cursor) paging (docs/backend-contract.md B.6): 1 to 3
        // ordered columns with a direction each. The columns must be NOT NULL
        // and together identify a row uniquely — end with a unique key.
        public final List<KeysetColumn> keyset = new ArrayList<>();
        public boolean hasKeyset;
        // per-statement time limit in whole seconds (contract B.3.1);
        // null falls back to the adapter-wide queryTimeout, both unset
        // means no limit.
        public Integer timeout;
        // Row cap for an unpaged read of this query (contract B.3/B.6);
        // null falls back to the adapter-wide pagingMaxRows, both unset
        // means no cap. A present-but-invalid value keeps the 0 sentinel.
        public Integer maxRows;

        public boolean hasKind() {
            return kind != null && !kind.isBlank();
        }

        public boolean isRead() {
            return "read".equalsIgnoreCase(kind);
        }

        public boolean isWrite() {
            return "write".equalsIgnoreCase(kind);
        }
    }

    /** One keyset column with its sort direction (contract B.6). */
    public static final class KeysetColumn {
        public String column;
        public String order;
    }

    public static final class UploadFolder {
        public String dir;
        public String url = "";
    }

    public static final class UploadType {
        public final List<String> extensions = new ArrayList<>();
        public final List<String> mimeTypes = new ArrayList<>();
        public long maxSize;
        public int maxWidth;
        public int maxHeight;
    }

    public static AdapterConfig load(String location) throws IOException {
        if (location == null || location.isBlank()) {
            throw new IOException("jsonadapter.config is not set");
        }
        Path path = Path.of(location);
        byte[] bytes = Files.readAllBytes(path);
        ObjectMapper mapper = new ObjectMapper(JsonFactory.builder()
                .enable(JsonReadFeature.ALLOW_JAVA_COMMENTS)
                .enable(JsonReadFeature.ALLOW_YAML_COMMENTS)
                .enable(JsonReadFeature.ALLOW_TRAILING_COMMA)
                .build());
        try {
            AdapterConfig cfg = fromJson(mapper.readTree(bytes));
            cfg.loadManifest(mapper);
            return cfg;
        } catch (JsonProcessingException e) {
            // Comments are accepted whatever the file extension is. Only content
            // that is not JSON at all falls back to the properties format.
            if (startsWithJsonToken(bytes)) {
                throw e;
            }
            Properties props = new Properties();
            props.load(new ByteArrayInputStream(bytes));
            return fromProperties(props);
        }
    }

    private static boolean startsWithJsonToken(byte[] bytes) {
        for (String line : new String(bytes, StandardCharsets.UTF_8).split("\n")) {
            String trimmed = line.trim();
            if (trimmed.isEmpty() || trimmed.startsWith("//") || trimmed.startsWith("#")) {
                continue;
            }
            return trimmed.startsWith("{") || trimmed.startsWith("[");
        }
        return false;
    }

    static AdapterConfig fromJson(JsonNode root) {
        AdapterConfig cfg = new AdapterConfig();
        cfg.debug = root.path("debug").asBoolean(false);
        cfg.log = textOrNull(root.get("log"));
        cfg.defaultHost = root.path("defaultHost").asText("main");
        JsonNode auth = root.get("auth");
        cfg.authHookClass = auth == null ? null : textOrNull(auth.get("hook"));
        cfg.pagingDefaultSize = Math.max(1, root.path("paging").path("defaultSize").asInt(20));
        cfg.pagingMaxSize = Math.max(1, root.path("paging").path("maxSize").asInt(100));
        cfg.pagingMaxRows = intOrNull(root.path("paging").get("maxRows"));
        cfg.filtersMaxInValues = Math.max(1, root.path("filters").path("maxInValues").asInt(100));
        cfg.queryTimeout = intOrNull(root.get("queryTimeout"));
        cfg.queryManifest = textOrNull(root.get("queryManifest"));
        cfg.legacyV3Block = root.has("v3");
        for (String key : java.util.List.of("ja_type", "ja_host")) {
            if (root.has(key)) {
                cfg.legacySettings.add(key);
            }
        }

        JsonNode hosts = root.path("hosts");
        if (hosts.isObject()) {
            hosts.fieldNames().forEachRemaining(hostName -> {
                JsonNode h = hosts.get(hostName);
                HostConfig host = new HostConfig();
                host.dsn = h.path("dsn").asText("");
                host.jndiDataSource = textOrNull(h.get("jndiDataSource"));
                host.user = textOrNull(h.get("user"));
                host.password = textOrNull(h.get("password"));
                host.idempotencyTable = textOrNull(h.get("idempotency_table"));
                JsonNode queries = h.path("queries");
                if (queries.isObject()) {
                    queries.fieldNames().forEachRemaining(qName -> {
                        JsonNode q = queries.get(qName);
                        QueryConfig qc = new QueryConfig();
                        qc.sql = q.path("sql").asText("");
                        if (q.has("write")) {
                            cfg.legacySettings.add("queries." + qName + ".write");
                        }
                        if (q.has("custom")) {
                            cfg.legacySettings.add("queries." + qName + ".custom");
                        }
                        JsonNode filters = q.get("filters");
                        if (filters != null && filters.isArray()) {
                            for (JsonNode f : filters) {
                                qc.filters.add(f.asText());
                            }
                        }
                        qc.kind = textOrNull(q.get("kind"));
                        qc.connection = textOrNull(q.get("connection"));
                        addStrings(qc.params, q.get("params"));
                        addStrings(qc.arrayParams, q.get("array_params"));
                        addStrings(qc.serverParams, q.get("server_params"));
                        JsonNode keyset = q.get("keyset");
                        if (keyset != null) {
                            qc.hasKeyset = true;
                            if (keyset.isArray()) {
                                for (JsonNode entry : keyset) {
                                    KeysetColumn column = new KeysetColumn();
                                    if (entry != null && entry.isObject()) {
                                        column.column = textOrNull(entry.get("column"));
                                        column.order = textOrNull(entry.get("order"));
                                    }
                                    qc.keyset.add(column);
                                }
                            }
                        }
                        qc.timeout = intOrNull(q.get("timeout"));
                        qc.maxRows = intOrNull(q.get("max_rows"));
                        if (!qc.hasKind()) {
                            cfg.legacySettings.add("queries." + qName);
                        }
                        host.queries.put(qName, qc);
                    });
                }
                cfg.hosts.put(hostName, host);
            });
        }

        JsonNode uploads = root.path("uploads");
        cfg.uploadDefaultType = uploads.path("defaultType").asText("document");
        JsonNode tracking = uploads.path("tracking");
        if (tracking.isObject()) {
            cfg.uploadTrackingConnection = textOrNull(tracking.get("connection"));
            cfg.uploadTrackingTable = textOrNull(tracking.get("table"));
            cfg.uploadTrackingTtlHours = tracking.hasNonNull("ttl_hours")
                    ? tracking.get("ttl_hours").asDouble(24) : 24;
        }
        JsonNode folders = uploads.path("folders");
        if (folders.isObject()) {
            folders.fieldNames().forEachRemaining(name -> {
                JsonNode f = folders.get(name);
                UploadFolder folder = new UploadFolder();
                folder.dir = f.path("dir").asText("");
                folder.url = f.path("url").asText("");
                cfg.uploadFolders.put(name, folder);
            });
        }
        JsonNode types = uploads.path("types");
        if (types.isObject()) {
            types.fieldNames().forEachRemaining(name -> {
                JsonNode t = types.get(name);
                UploadType type = new UploadType();
                addStrings(type.extensions, t.get("extensions"));
                addStrings(type.mimeTypes, t.get("mimeTypes"));
                type.maxSize = t.path("maxSize").asLong(0);
                type.maxWidth = t.path("maxWidth").asInt(0);
                type.maxHeight = t.path("maxHeight").asInt(0);
                cfg.uploadTypes.put(name, type);
            });
        }
        return cfg;
    }

    /**
     * Merges the shared query manifest (contract B.3.2) into this config's
     * hosts: every manifest query becomes a QueryConfig on the host its
     * connection names (created empty when the connection has no host entry
     * yet, so the check reports the missing connection through its ordinary
     * rule). A name already declared inline keeps the inline definition and
     * is remembered in manifestDuplicates (the check reports it, the engine
     * answers 500). A missing or unparsable manifest sets manifestBroken
     * and leaves the inline config untouched. This is the single reading of
     * the file; the properties fallback never carries a manifest (the
     * setting is read, but a properties file has no JSON to merge — only
     * the JSON form loads one, which is the form the manifest itself is).
     * The optional param_types/row type hints are generator-only and
     * ignored here.
     */
    void loadManifest(ObjectMapper mapper) {
        if (queryManifest == null || queryManifest.isBlank()) {
            return;
        }
        JsonNode root;
        try {
            root = mapper.readTree(Files.readAllBytes(Path.of(queryManifest)));
        } catch (IOException | RuntimeException e) {
            manifestBroken = true;
            return;
        }
        JsonNode queries = root == null ? null : root.get("queries");
        if (queries == null || !queries.isObject()) {
            manifestBroken = true;
            return;
        }
        // The inline names, before the merge: the duplicate surface.
        java.util.Set<String> inlineNames = new java.util.LinkedHashSet<>();
        for (HostConfig host : hosts.values()) {
            for (Map.Entry<String, QueryConfig> entry : host.queries.entrySet()) {
                if (entry.getValue() != null && entry.getValue().hasKind()) {
                    inlineNames.add(entry.getKey());
                }
            }
        }
        queries.fieldNames().forEachRemaining(qName -> {
            JsonNode q = queries.get(qName);
            QueryConfig qc = new QueryConfig();
            qc.kind = q == null ? null : textOrNull(q.get("kind"));
            qc.connection = q == null ? null : textOrNull(q.get("connection"));
            qc.sql = q == null ? "" : q.path("sql").asText("");
            if (q != null) {
                addStrings(qc.params, q.get("params"));
                addStrings(qc.arrayParams, q.get("array_params"));
                addStrings(qc.serverParams, q.get("server_params"));
                addStrings(qc.filters, q.get("filters"));
                JsonNode keyset = q.get("keyset");
                if (keyset != null) {
                    qc.hasKeyset = true;
                    if (keyset.isArray()) {
                        for (JsonNode entry : keyset) {
                            KeysetColumn column = new KeysetColumn();
                            if (entry != null && entry.isObject()) {
                                column.column = textOrNull(entry.get("column"));
                                column.order = textOrNull(entry.get("order"));
                            }
                            qc.keyset.add(column);
                        }
                    }
                }
                qc.timeout = intOrNull(q.get("timeout"));
                qc.maxRows = intOrNull(q.get("max_rows"));
            }
            if (inlineNames.contains(qName)) {
                manifestDuplicates.add(qName);
                return;
            }
            String connectionName = qc.connection == null || qc.connection.isBlank()
                    ? defaultHost : qc.connection;
            HostConfig host = hosts.get(connectionName);
            if (host == null) {
                host = new HostConfig();
                hosts.put(connectionName, host);
            }
            host.queries.put(qName, qc);
        });
    }

    static AdapterConfig fromProperties(Properties props) {
        AdapterConfig cfg = new AdapterConfig();
        cfg.debug = Boolean.parseBoolean(props.getProperty("debug", "false"));
        cfg.log = blankToNull(props.getProperty("log"));
        cfg.defaultHost = props.getProperty("defaultHost", "main");
        cfg.authHookClass = blankToNull(props.getProperty("auth.hook"));
        cfg.pagingDefaultSize = Integer.parseInt(props.getProperty("paging.defaultSize", "20"));
        cfg.pagingMaxSize = Integer.parseInt(props.getProperty("paging.maxSize", "100"));
        cfg.pagingMaxRows = parseIntOrNull(props.getProperty("paging.maxRows"));
        cfg.filtersMaxInValues = Integer.parseInt(props.getProperty("filters.maxInValues", "100"));
        cfg.queryTimeout = parseIntOrNull(props.getProperty("queryTimeout"));
        cfg.queryManifest = blankToNull(props.getProperty("queryManifest"));
        String hostName = props.getProperty("host.name", cfg.defaultHost);
        HostConfig host = new HostConfig();
        host.dsn = props.getProperty("host.dsn", "");
        host.jndiDataSource = blankToNull(props.getProperty("host.jndiDataSource"));
        host.user = blankToNull(props.getProperty("host.user"));
        host.password = blankToNull(props.getProperty("host.password"));
        host.idempotencyTable = blankToNull(props.getProperty("host.idempotency_table"));
        String names = props.getProperty("host.queries", "");
        for (String qName : names.split(",")) {
            String name = qName.trim();
            if (name.isEmpty()) {
                continue;
            }
            QueryConfig qc = new QueryConfig();
            qc.sql = props.getProperty("query." + name + ".sql", "");
            if (props.getProperty("query." + name + ".write") != null) {
                cfg.legacySettings.add("query." + name + ".write");
            }
            if (props.getProperty("query." + name + ".custom") != null) {
                cfg.legacySettings.add("query." + name + ".custom");
            }
            String filters = props.getProperty("query." + name + ".filters", "");
            for (String f : filters.split(",")) {
                String col = f.trim();
                if (!col.isEmpty()) {
                    qc.filters.add(col);
                }
            }
            qc.kind = blankToNull(props.getProperty("query." + name + ".kind"));
            qc.connection = blankToNull(props.getProperty("query." + name + ".connection"));
            addCsv(qc.params, props.getProperty("query." + name + ".params", ""));
            addCsv(qc.arrayParams, props.getProperty("query." + name + ".array_params", ""));
            addCsv(qc.serverParams, props.getProperty("query." + name + ".server_params", ""));
            // Properties form: query.<name>.keyset = created_at:desc,id:desc
            String keysetSpec = props.getProperty("query." + name + ".keyset", "");
            if (!keysetSpec.isBlank()) {
                qc.hasKeyset = true;
                for (String part : keysetSpec.split(",")) {
                    String item = part.trim();
                    if (item.isEmpty()) {
                        continue;
                    }
                    String[] pair = item.split(":", 2);
                    KeysetColumn column = new KeysetColumn();
                    column.column = pair[0].trim();
                    column.order = pair.length > 1 ? pair[1].trim() : null;
                    qc.keyset.add(column);
                }
            }
            qc.timeout = parseIntOrNull(props.getProperty("query." + name + ".timeout"));
            qc.maxRows = parseIntOrNull(props.getProperty("query." + name + ".max_rows"));
            if (!qc.hasKind()) {
                cfg.legacySettings.add("query." + name);
            }
            host.queries.put(name, qc);
        }
        cfg.hosts.put(hostName, host);
        cfg.uploadDefaultType = props.getProperty("uploads.defaultType", "document");
        cfg.uploadTrackingConnection = blankToNull(props.getProperty("uploads.tracking.connection"));
        cfg.uploadTrackingTable = blankToNull(props.getProperty("uploads.tracking.table"));
        String trackingTtl = props.getProperty("uploads.tracking.ttl_hours");
        if (trackingTtl != null && !trackingTtl.isBlank()) {
            try {
                cfg.uploadTrackingTtlHours = Double.parseDouble(trackingTtl.trim());
            } catch (NumberFormatException ignored) {
                cfg.uploadTrackingTtlHours = 0;
            }
        }
        String folderNames = props.getProperty("uploads.folders", "");
        for (String fn : folderNames.split(",")) {
            String name = fn.trim();
            if (name.isEmpty()) {
                continue;
            }
            UploadFolder folder = new UploadFolder();
            folder.dir = props.getProperty("upload.folder." + name + ".dir", "");
            folder.url = props.getProperty("upload.folder." + name + ".url", "");
            cfg.uploadFolders.put(name, folder);
        }
        String typeNames = props.getProperty("uploads.types", "");
        for (String tn : typeNames.split(",")) {
            String name = tn.trim();
            if (name.isEmpty()) {
                continue;
            }
            UploadType type = new UploadType();
            addCsv(type.extensions, props.getProperty("upload.type." + name + ".extensions", ""));
            addCsv(type.mimeTypes, props.getProperty("upload.type." + name + ".mimeTypes", ""));
            type.maxSize = Long.parseLong(props.getProperty("upload.type." + name + ".maxSize", "0"));
            type.maxWidth = Integer.parseInt(props.getProperty("upload.type." + name + ".maxWidth", "0"));
            type.maxHeight = Integer.parseInt(props.getProperty("upload.type." + name + ".maxHeight", "0"));
            cfg.uploadTypes.put(name, type);
        }
        return cfg;
    }

    private static void addStrings(List<String> target, JsonNode node) {
        if (node == null || !node.isArray()) {
            return;
        }
        for (JsonNode item : node) {
            target.add(item.asText());
        }
    }

    private static void addCsv(List<String> target, String csv) {
        for (String item : csv.split(",")) {
            String v = item.trim();
            if (!v.isEmpty()) {
                target.add(v);
            }
        }
    }

    // A present timeout that is not a whole number keeps the 0 sentinel:
    // the configuration check reports it, and the request path treats it
    // as unset (never enforced).
    private static Integer intOrNull(JsonNode node) {
        if (node == null || node.isNull() || node.isMissingNode()) {
            return null;
        }
        return node.isIntegralNumber() ? node.intValue() : 0;
    }

    private static Integer parseIntOrNull(String value) {
        if (value == null || value.isBlank()) {
            return null;
        }
        try {
            return Integer.parseInt(value.trim());
        } catch (NumberFormatException e) {
            return 0;
        }
    }

    private static String textOrNull(JsonNode node) {
        if (node == null || node.isNull()) {
            return null;
        }
        String value = node.asText();
        return value.isBlank() ? null : value;
    }

    private static String blankToNull(String value) {
        return value == null || value.isBlank() ? null : value;
    }
}
