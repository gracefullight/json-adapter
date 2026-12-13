package com.jsonadapter;

import jakarta.servlet.http.HttpServletRequest;
import java.util.Map;

/**
 * Three-value authentication hook the integrating site implements.
 *
 * <p>The contract (docs/backend-contract.md B.8) needs three outcomes, so this
 * hook returns an {@link AuthResult}: {@link AuthResult#ALLOW} lets the request
 * proceed, {@link AuthResult#DENY} answers 403 forbidden, and
 * {@link AuthResult#UNAUTHENTICATED} answers 401 unauthenticated. This is the
 * Java equivalent of the PHP hook's true / false / null. Use it instead of the
 * boolean {@link JsonAdapterAuth} when the adapter must be able to answer 401.
 *
 * <p>The context map contains:
 * <ul>
 *   <li>{@code method}: HTTP method</li>
 *   <li>{@code operation}: {@code read}, {@code write} or {@code upload}</li>
 *   <li>{@code name}: query name for read/write, absent for upload</li>
 *   <li>{@code headers}: request headers</li>
 *   <li>{@code requestId}: the request id of this request (contract B.8)</li>
 *   <li>{@code isWrite} / {@code is_write}: whether the operation writes</li>
 *   <li>{@code server}: server information (empty map)</li>
 * </ul>
 */
public interface JsonAdapterAuthorizer {
    AuthResult authorize(Map<String, Object> context, HttpServletRequest request);
}
