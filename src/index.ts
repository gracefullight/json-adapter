/**
 * JsonAdapter
 * EKShin (GracefulLight)
 *
 * A tiny database adapter for legacy frontends: query PHP, Classic ASP,
 * JSP and .NET backends from a single JavaScript file through the global
 * `db` namespace. The promise API: configure, query, mutate, upload and JsonAdapterError.
 */

export type { ProblemDetails } from './error';
export { JsonAdapterError } from './error';
export type { LogLevel } from './logger';
export { getLogLevel, setLogLevel } from './logger';
export type {
  BatchExpect,
  BatchOptions,
  BatchParams,
  BatchParamValue,
  BatchStep,
  InsertIdRef,
  QueryAllEntry,
  QueryAllOptions,
  QueryAllResult,
  QueryParams,
  QueryParamValue,
} from './query';
export {
  batch,
  createIdempotencyKey,
  mutate,
  query,
  queryAll,
  queryKeysetPages,
  where,
} from './query';
export { configure } from './settings';
export type {
  JsonAdapterQueryDef,
  JsonAdapterQueryTable,
  TypedFilter,
  TypedJsonAdapter,
  TypedRow,
} from './typed';
export { createTypedClient } from './typed';
export type {
  Filter,
  FilterOp,
  JsonAdapterHeaders,
  JsonAdapterOptions,
  JsonAdapterSettings,
  MutateOptions,
  MutateResult,
  Page,
  Paged,
  QueryOptions,
  RequestOptions,
  UploadOptions,
  UploadResult,
} from './types';
export { upload } from './upload';
