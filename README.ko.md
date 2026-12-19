# JsonAdapter

**[English](README.md) | 한국어**

하나의 JavaScript 파일으로 프론트엔드에서 데이터베이스까지 조회합니다. 클라이언트와
요청 규격은 하나이고, 백엔드 어댑터는 PHP·Classic ASP·JSP·.NET을 대상으로 합니다.

- **데모 사이트:** <https://gracefullight.dev/json-adapter/> — 모든 클라이언트 호출을
  편집하고 실행해 볼 수 있는 예시로 보여 줍니다. 뒤에는 실제 데이터베이스가 없는
  시뮬레이션 백엔드가 명확히 표시되어 있습니다. 소스는 [`site/`](site/)에 있습니다.
- **빠른 시작:** [`examples/quickstart-php/`](examples/quickstart-php/) — 두 명령으로
  실행할 수 있는 최소 PHP + SQLite 사이트입니다.

- [설치](#설치)
- [API](#api)
- [옛 API에서 옮기기](#옛-api에서-옮기기)
- [바로 쓰기](#바로-쓰기)
- [요청이 향하는 경로](#요청이-향하는-경로)
- [요청 규격](#요청-규격)
- [백엔드 어댑터](#백엔드-어댑터)
- [Node와 SSR](#node와-ssr)
- [브라우저 지원](#브라우저-지원)
- [저장소의 파일](#저장소의-파일)
- [개발](#개발)

## 이건 뭐죠?

* Client단에서 Backend Language에 종속되지 않고 하나의 JavaScript 소스만으로 Database까지를 다룰 수 있습니다.
* legacy php나 asp 코드들은 아주 중구난방하게 되어있는데 (개발 기간보다 분석이 더 오래걸리는) 이걸 해결할 수 있습니다.
* ES5 이하의 자잘한 홈페이지 튜닝 이슈를 빠르게 쳐낼 수 있습니다.
* Frontend - Backend를 디자이너도 혼자 처리할 수 있게 하는 게 목적입니다.
* 템플릿 엔진과 함께라면 더 빠른 개발 속도를 낼 수 있습니다.
* Mybatis의 형식을 차용해 XML에 쿼리만 넣고 JS의 메소드 호출하면 됩니다.

JsonAdapter는 jQuery를 요구하지 않습니다. 요청은 `fetch`와 native promise로
처리됩니다.

## 설치

npm에서 설치합니다:

``` bash
npm install @gracefullight/json-adapter
```

GitHub에서 직접 설치할 수도 있습니다. 패키지의 `prepare` 스크립트가 설치 중에
`npm run build`를 실행하므로 그 후에는 `dist/`가 있습니다:

``` bash
npm install github:gracefullight/json-adapter
```

번들러도 npm도 쓰지 않는다면 최신 GitHub 릴리스에서 IIFE 빌드
[`json-adapter.js`](https://github.com/gracefullight/json-adapter/releases/latest/download/json-adapter.js)를
다운로드해 자신의 origin에서 서빙해도 됩니다(같은 origin이어야 하는 이유는
[요청이 향하는 경로](#요청이-향하는-경로)를 참고하세요). 같은 릴리스에
`json-adapter.mjs`, `json-adapter.cjs`, 타입 선언(`json-adapter-types-<tag>.tar.gz`),
`SHA256SUMS`도 함께 실립니다.

ESM / 번들러:

``` js
import * as db from '@gracefullight/json-adapter';

// 필요한 메소드만 가져와도 됩니다
import { query, mutate } from '@gracefullight/json-adapter';
```

CommonJS:

``` js
const db = require('@gracefullight/json-adapter');
```

스크립트 태그 (번들러 없이). IIFE 빌드가 전역 `db`를 노출합니다:

``` html
<script src="/common/adapter/json-adapter.js"></script>
<script>
  db.query('getUser', { id: 1 }).then(function (rows) {
    console.log(rows);
  });
</script>
```

`dist/`는 `npm run build`가 생성하며 패키지에 함께 배포됩니다. 저장소에는
커밋되지 않습니다.

CDN 빌드도 같은 방식으로 동작하지만, 요청 경로는 스크립트 자신의 디렉터 기준으로
정해집니다([요청이 향하는 경로](#요청이-향하는-경로)). CDN에 올려두면 백엔드에
도달할 수 없으므로 own origin에서 서빙하세요.

## API

클라이언트는 모든 어댑터가 지금 제공하는 하나의 프로토콜을 말합니다.
`X-JA-Version` 헤더가 없거나 `X-JA-Version: 3`이면 서빙되고, 모든 요청이
`X-JA-Version: 3`을 싣습니다. 요청 규격은
[docs/backend-contract.md](docs/backend-contract.md)의 Part B를 참고하세요.

``` js
import * as db from '@gracefullight/json-adapter';

db.configure({
  endpoint: '/common/adapter/json_adapter.php',
  uploadEndpoint: '/common/adapter/upload.php', // 선택
  headers: () => ({ 'X-CSRF-Token': document.querySelector('meta[name=csrf]').content }),
  credentials: 'same-origin',   // 기본값
  timeout: 10000,              // 선택, ms
  logLevel: 'warn',            // 선택
});

// 일반 조회: row 배열로 resolve됩니다
const user = await db.query('getUser', { id: 7 });

// filter와 페이징을 쓰는 조회: { data, page }로 resolve됩니다
const { data, page } = await db.query(
  'listUsers',
  { status: 'active' },
  {
    filter: [db.where('age', 'gte', 18), { column: 'name', op: 'like', value: 'A%' }],
    page: 1,
    size: 20,
  },
);

// 본문 조회: 쿼리 문자열 대신 POST 본문으로 같은 조회를 보냅니다 — URL에
// 들어가지 않는 긴 filter 목록용이고, 파라미터 값이 접근 로그에 남지 않습니다.
// 명시적인 opt-in이며 응답은 변하지 않습니다.
const big = await db.query('listUsers', {}, { body: true, filter: manyFilters, page: 1, size: 20 });

// 배치 조회: 여러 조회를 한 번의 왕복으로 실행합니다. 항목은 서로 독립적이며
// (항목 간 트랜잭션 없음) 각 결과마다 자체 status를 가집니다
const [userResult, listResult] = await db.queryAll([
  { name: 'getUser', params: { id: 7 } },
  { name: 'listUsers', params: {}, page: 1, size: 20 },
]);

// 쓰기
const { affected, insertId } = await db.mutate('updateUser', { id: 7, name: 'Grace' });

// 배치: 여러 쓰기를 하나의 데이터베이스 트랜잭션으로 실행 — 전부 아니면 전무
const [order, line] = await db.batch([
  { name: 'insertOrder', params: { customer: 'Ada', total: 42 } },
  {
    name: 'insertLine',
    // $insertId는 이전 단계의 insert id에 바인딩되고, expect는 영향받는 행 수가
    // 다르면 배치 전체를 롤백합니다
    params: { orderId: { $insertId: 0 }, sku: 'A1', qty: 2 },
    expect: { affected: 1 },
  },
]);

// 멱등 쓰기: 같은 키로 재시도하면 두 번째 행을 만들지 않고 저장된 결과를 받습니다
// (결과에 `replayed`가 붙습니다)
const key = db.createIdempotencyKey();
const created = await db.mutate('insertOrder', { customer: 'Ada' }, { idempotencyKey: key });

// File, Blob 또는 <input type="file"> 요소 업로드
const stored = await db.upload(fileInput, {
  folder: 'images',
  type: 'image',
  onProgress: ({ percent }) => console.log(percent + '%'),
});

// 에러 처리
try {
  await db.query('missing');
} catch (error) {
  if (error instanceof db.JsonAdapterError) {
    // error.status, error.code, error.title, error.detail, error.response
  }
}
```

| 호출 | 용도 |
| --- | --- |
| `db.configure(options)` | 설정을 병합하고 현재 값을 반환: `endpoint`, `uploadEndpoint`, `headers`(객체 또는 요청마다 실행되는 함수), `credentials`, `timeout`, `logLevel`, `fetch` |
| `db.query<T>(name, params?, options?)` | 조회; `options`: `filter`, `page`, `size`, `total`, `body`, `signal`, `timeout`. `body: true`는 조회를 POST 본문으로 보내며(자동 전환 없음) |
| `db.queryAll(entries, options?)` | 1–20개 조회를 한 번의 왕복으로 실행; 항목별 `{ status, body }` 결과 배열로 순서대로 resolve. 항목: `{ name, params?, filter?, page?, size?, total? }` |
| `db.mutate(name, params?, options?)` | 쓰기; `options`: `signal`, `timeout`, `idempotencyKey` |
| `db.batch(steps, options?)` | 1–50개의 쓰기 단계를 하나의 트랜잭션으로 실행; 단계별 결과 배열로 resolve. 단계: `{ name, params?, expect? }`; 파라미터 값은 `{ $insertId: k }` 가능. `options`에 같은 `idempotencyKey` 가능 |
| `db.createIdempotencyKey()` | `options.idempotencyKey`용 새 난수 멱등 키(`crypto.randomUUID()`에 fallback 포함) |
| `db.upload(file, { folder, type?, signal?, onProgress? })` | multipart 업로드 |
| `db.where(column, op, value)` | filter 객체 하나를 만듭니다 |
| `db.JsonAdapterError` | 모든 호출의 rejection 타입 |

페이징(`page`/`size`)은 `{ data, page }`로 resolve됩니다. 기본값에서는 `page`에
`total`(쿼리와 필터에 맞는 전체 행 수)도 함께 오며, 페이지 행과 같은 트랜잭션에서 계산되어
동시 쓰기가 행과 어긋나게 만들 수 없습니다(MySQL/MariaDB, PostgreSQL, SQLite에서는
snapshot 격리 수준; SQL Server 등 다른 데이터베이스에서는 기본 격리 수준을 유지하므로
동시 쓰기 아래에서 `total`이 여전히 어긋날 수 있습니다). COUNT 자체를 건너뛰려면
`total: false`를 넘기세요. 어댑터가 `size + 1`행을 가져와 최대 `size`행만 반환하고,
`page`에는 `total` 대신 `hasMore`가 실립니다. 다음 페이지 존재 여부만 알면 될 때 사용하고,
정확한 합계가 필요 없으면 SQL Server에서도 이 쪽을 권장합니다. `Page` 타입은 두 필드를
그에 맞게 optional로 표시하며, 기본 요청은 변하지 않습니다.

페이지 없는 조회는 서버에서 제한할 수도 있습니다. 어댑터 페이징 설정의
`max_rows`는 쿼리별 `max_rows`가 덮어쓰며(계약 B.3/B.6, 각 어댑터 README
참고), 상한보다 많은 행이 나오면 테이블 전체 대신 `400 too_many_rows`
(제목 `Too many rows`)가 돌아오므로 페이징해서 읽어야 합니다. 페이지
페이징과 키셋 페이징에는 적용되지 않고, 설정하지 않으면 제한이 없습니다.

`configure` 없이도 엔드포인트는 스크립트가 서빙된 디렉터리에서 정해지므로 IIFE
빌드는 이전처럼 동작합니다. ESM/CJS 번들에는 감지할 script 디렉터리가 없으므로 먼저
엔드포인트를 설정해야 하며, 그렇지 않으면 `query`, `mutate`, `batch`, `upload`가 이를 설명하는
`JsonAdapterError`로 reject합니다.

`JsonAdapterError`는 `status`, `code`, `title`, `detail`, `requestId`, `response`를
가집니다. non-2xx 응답이면 RFC 9457 problem details 본문에서 이 값들을 채우고,
전송 실패는 `status` `0`에 `network_error`, `timeout`, `aborted`, `bad_response`
중 하나의 `code`를 사용합니다.

모든 응답은 `X-Request-Id` 헤더를 포함하고, 결과와 오류는 이를
`requestId`로 노출합니다(일반 조회에서는 행 배열에 붙습니다). 어느 호출의
옵션에든 `requestId`를 넘기면 자신의 값을 보낼 수 있습니다(1~64자,
`A-Z a-z 0-9 . _ -`): 서버는 유효한 값을 응답 헤더와 해당 요청의 모든 서버
로그 라인에 그대로 에코하므로 실패한 요청을 로그 줄과 id만으로 매칭할 수
있고, 그 외 값은 무시하고 생성된 id를 답합니다. 헤더를 읽을 수 없으면
`requestId`는 `undefined`입니다. 다른 origin인 경우 응답 헤더를
`Access-Control-Expose-Headers: X-Request-Id`로 노출하고 `X-Request-Id`도
`X-JA-Version`과 함께 `Access-Control-Allow-Headers`에 허용해야 합니다.

`mutate`/`batch`의 `idempotencyKey` 옵션은 `Idempotency-Key` 헤더를 보냅니다:
서버가 이미 커밋한 뒤 클라이언트가 시간 초과로 실패했다면, 호출자가 같은 키로
재시도해 두 번째 삽입 대신 저장된 결과를 받습니다(결과에 `replayed: true`가
붙습니다). 서버 쪽에서는 쓰기 연결에 멱등 테이블이 설정되어 있어야 하며
(계약 B.2.4 참고), 클라이언트는 자동으로 재시도하지 않습니다. 다른 origin인
경우 `Idempotency-Key`도 `X-JA-Version`과 함께
`Access-Control-Allow-Headers`에 허용해야 합니다.

조회는 POST 본문으로 보낼 수도 있고(`query`의 `body: true`, 계약 B.2.5),
여러 조회를 한 번의 왕복으로 묶을 수도 있습니다(`queryAll`, 계약 B.2.6).
본문 조회는 명시적인 opt-in입니다. 클라이언트가 스스로 전환하지 않으므로
호출자가 본문 조회를 요청하지 않는 한 이전 서버에서도 계속 동작하고, 응답은
GET 조회와 정확히 같습니다. `queryAll` 항목은 서로 독립적입니다(항목 간
트랜잭션 없음). 각 항목은 `{ status, body }`로 resolve되며 — 200이면 성공
본문, 그 외에는 해당 항목의 problem 본문 — 한 항목이 실패해도 다른 항목은
계속 실행됩니다. 인증 훅은 이제 GET뿐 아니라 POST로 도착하는 조회도 보게
됩니다. 훅은 operation이 `read`로 호출되므로, 훅은 HTTP 메서드가 아니라
operation을 기준으로 키를 잡아야 합니다.

### 공용 쿼리 매니페스트와 타입이 정해진 조회

둘 이상의 어댑터를 쓰거나(또는 어댑터를 옮기는 사이트가) 같은 쿼리를
각 어댑터의 설정 문법으로 다시 쓸 필요는 없습니다. **쿼리 매니페스트**
(계약 B.3.2)는 쿼리 정의만 담는 하나의 중립 JSON 파일입니다(`queries`:
각 쿼리의 `kind`, `connection`, `sql`, `params`, `server_params`,
`array_params`, `filters`, `keyset`, `timeout`, `max_rows`).
[docs/query-manifest.schema.json](docs/query-manifest.schema.json)의 JSON
Schema로 검증합니다. 비밀 정보는 담지 않습니다. connection은 이름으로
지정하고, connection string과 자격 증명, 업로드와 멱등 설정은 지금처럼
각 어댑터의 설정에 둡니다. 어댑터마다 하나의 설정(PHP 최상위 `manifest`,
.NET `JsonAdapter:Manifest`, JSP `queryManifest`, Classic ASP `query_manifest`)으로
파일을 가리키면 그 어댑터가 쿼리를 거기서 불러옵니다. 인라인 쿼리는
매니페스트와 함께 계속 동작합니다. 양쪽에 모두 선언된 이름은 설정 검사가
보고하고 `500 server_error`로 답합니다. 매니페스트가 없거나 파싱할 수
없으면 검사가 보고하고 매니페스트 쿼리만 사용할 수 없게 됩니다.

```sh
# 매니페스트에서 TypeScript 타입을 생성합니다(런타임 의존성 없음)
npx json-adapter-gen-types queries.manifest.json queries.d.ts
# 또는: node bin/json-adapter-gen-types.mjs queries.manifest.json queries.d.ts
```

생성기는 쿼리마다 항목 하나를 씁니다. kind, 클라이언트 파라미터 이름
(서버 파라미터 제외, 배열 파라미터는 배열로 타입 지정), 필터 수용 여부와
그 컬럼, keyset 페이징 지원 여부를 담습니다. 매니페스트 쿼리는 선택적으로
**타입 힌트**를 선언할 수 있습니다. `param_types`(파라미터 이름 →
단순 스칼라 타입 이름 `string`, `number`, `boolean`)와 조회용 `row`
(결과 컬럼 → 같은 타입)이고, 생성된 타입이 이를 사용합니다. 힌트가
없으면 파라미터는 스칼라, 행은 레코드입니다. 어댑터는 힌트를 런타임에
무시합니다.

생성된 테이블이 있으면 타입이 정해진 진입점이 잘못된 쿼리 이름, 빠진
파라미터, 여분의 파라미터, 배열 파라미터에 보낸 스칼라를 컴파일타임에
거부하고, 행 모양이 선언됐을 때 조회 행에 타입을 붙입니다.

```ts
import * as db from '@gracefullight/json-adapter';
import type { JsonAdapterQueries } from './queries.d.ts';

const typed = db.createTypedClient<JsonAdapterQueries>();
const users = await typed.query('getUser', { id: 7 }); // 행은 { id: number; name: string; ... }
await typed.mutate('insertUser', { name: 'Ada', age: 36, status: 'active' });
await typed.batch([{ name: 'insertUser', params: { name: 'Ada', age: 36, status: 'active' } }]);
await typed.queryAll([{ name: 'getUser', params: { id: 7 } }]);
const filter = typed.where('listUsers', 'age', 'gte', 18); // 선언된 컬럼만 허용
```

| 호출 | 용도 |
| --- | --- |
| `db.createTypedClient<Q>()` | 생성된 테이블에 대한 타입 진입점: `query`, `mutate`, `batch`, `queryAll`, `queryKeysetPages`, `where`가 선언된 이름/파라미터/컬럼만 받음 |
| `json-adapter-gen-types <manifest> [<out.d.ts>]` | 위의 Node 명령. 출력 경로가 없으면 stdout에 씀 |

생성된 타입이 없으면 모든 동작과 타입은 오늘과 똑같습니다. 타입 클라이언트는
같은 호출들에 대한 컴파일타임 관점일 뿐이며 런타임 동작은 바꾸지 않습니다.

## 옛 API에서 옮기기

옛 클라이언트 API는 3.4.0에서 제거되었습니다. `db.get`/`db.post`/`db.put`/`db.delete`,
`db.filter`, `db.promise`, `db.file.upload`, `db.fill`, `db.format.innerJoin`,
`db.debug` 또는 `db.log`를 여전히 호출하는 페이지는 업그레이드 전에
`db.query`/`db.mutate`/`db.upload`로 옮겨야 하고, 그렇지 않으면 3.3.0에 머물러야
합니다. 클라이언트 호출과 어댑터별 서버 설정은
[docs/migration-2-to-3.md](docs/migration-2-to-3.md)를 참고하세요.

`db.batch(steps)`는 1~50개의 쓰기 단계를 하나의 데이터베이스 트랜잭션으로
실행합니다: 모든 단계는 같은 연결의 쓰기 쿼리여야 하고, auth hook은 실행 전에
단계마다 실행되며, 중간 실패는 전부 롤백합니다 — rejection의 `step` 필드가
실패한 단계를 알려줍니다. 단계에는 `expect: { affected: n }`을 선언할 수 있고
(다르면 배치 전체가 `409 batch_failed`로 롤백), 파라미터 값으로 이전 단계의
insert id에 바인딩되는 `{ $insertId: k }`를 쓸 수 있습니다(배치 안에서만 허용되는
유일한 객체 값). 암시적으로 커밋되는 문장(예: MySQL DDL)은 롤백할 수 없으므로
원자성이 필요하면 배치에 넣지 마세요. 자세한 내용은
[docs/backend-contract.md](docs/backend-contract.md)의 B.2.3을 참고하세요.

## 바로 쓰기

``` js
db.configure({ endpoint: '/common/adapter/json_adapter.php' });

try {
  const rows = await db.query('getUser', { id: 1 });
  console.log(rows);
} catch (error) {
  // error.status, error.code, error.title, error.detail
  console.log(error.code, error.title);
}
```

## 요청이 향하는 경로

어댑터 엔드포인트는 클라이언트가 로드될 때 한 번 정해집니다.

* 어댑터: `<JsonAdapter 스크립트가 서빙된 디렉터리>/json_adapter.php`
* 업로드: `<JsonAdapter 스크립트가 서빙된 디렉터리>/upload.php`

빌드한 파일을 어댑터와 같은 디렉터리에서 서빙해야 한다는 뜻입니다.
`/common/adapter/json-adapter.js`는 `/common/adapter/json_adapter.php`를
호출합니다. `<script>` 요소를 찾지 못하는 경우(로드 후 실행되는 번들 등)에는
`/common/adapter`가 기본값으로 쓰입니다.

엔드포인트는 `db.configure({ endpoint, uploadEndpoint })`로 런타임에
바꿀 수 있습니다. `uploadEndpoint`를 지정하지 않으면 query 엔드포인트의 확장자를
유지한 채 유도합니다: `json_adapter.php` -> `upload.php`, `json_adapter.jsp` ->
`upload.jsp`, `json_adapter.asp` -> `upload.asp`, .NET 라우트인 `/json_adapter` ->
`/upload`.

## 요청 규격

모든 요청이 `X-JA-Version: 3`를 실습니다. 조회는 `body: true`를 넘기지 않는 한 GET
쿼리 스트링으로 보내고, 넘기면 POST 본문으로 보냅니다. 쓰기와 배치 쓰기는 POST JSON
본문을 보냅니다. `X-JA-Version` 헤더가 없거나 `X-JA-Version: 3`이면 서빙되고, 그 외의
값이 있으면 `400 bad_request`로 거부됩니다. 전체 규격은
[docs/backend-contract.md](docs/backend-contract.md)의 Part B를 참고하세요.

## 백엔드 어댑터

| Backend | 비고 |
| --- | --- |
| PHP | 쿼리, filter, 페이징, 쓰기, upload |
| .NET (`src/adapters/cs/`) | 쿼리, filter, 페이징, 쓰기, upload |
| Classic ASP | 쿼리 호출과 filter |
| JSP (`src/adapters/jsp/`) | Jakarta Servlet 6 / Java 21 어댑터: 쿼리, filter, 페이징, 쓰기, upload ([src/adapters/jsp/README.md](src/adapters/jsp/README.md) 참고) |

서버 설정은 어댑터마다 하나의 모양을 가집니다.

- **PHP** (`config.php`): 최상위의 `queries`, `manifest`, `query_timeout`.
  연결은 `hosts.<name>` 아래에 둡니다 (`dsn`, `user`, `password`, 선택적 연결별 `idempotency_table`).
- **.NET** (`JsonAdapter` 섹션): `Connections`, `Queries`, `Manifest`, `QueryTimeout`이 `JsonAdapter` 바로 아래에 있습니다.
- **JSP**: 허용 목록은 `hosts.<name>.queries`, `queryManifest`와 `queryTimeout`은 최상위입니다.
- **Classic ASP**: `cfg("queries")`(`JaQueryDef` 항목), `cfg("connections")`, 최상위 `query_manifest` / `query_timeout`.

PHP와 .NET 어댑터는 이 저장소에 포함되어 있습니다. 요청 규격과 모든 어댑터가 따르는
보안 규칙은 [docs/backend-contract.md](docs/backend-contract.md)에서, PHP 어댑터
설치는 [src/adapters/php/README.md](src/adapters/php/README.md)에서, .NET 어댑터 설치는
[src/adapters/cs/README.md](src/adapters/cs/README.md)에서 확인하세요. 같은 API는
[docs/openapi.yaml](docs/openapi.yaml)에 OpenAPI 3.1 문서로 정리되어 있고,
.NET(`src/adapters/cs/`), JSP, Classic ASP 어댑터를 포함한 모든 어댑터는 이 문서를 따라야
합니다. 이 저장소가 버전 관리하는 것은 클라이언트, 요청 규격, PHP 어댑터,
.NET 어댑터입니다.

## Node와 SSR

ESM과 CommonJS 빌드는 `document`, `window`, `location`, `XMLHttpRequest`가 없는
일반 Node(18 이상)와 서버 렌더링 앱(Next.js 등)에서도 동작합니다. `query`,
`mutate`, `batch`, `queryAll`, `queryKeysetPages`, 진행률 없는 `upload`,
`createTypedClient`, `createIdempotencyKey`, `configure`, `JsonAdapterError`를
전역(또는 설정한) `fetch`로 사용할 수 있고, `AbortSignal`과 `timeout` 처리도
그대로 동작합니다.

절대 URL인 `endpoint`를 설정하세요. 브라우저 밖에서는 상대 엔드포인트를 해석할
페이지도, 스크립트 디렉터리를 감지할 대상도 없으므로, 상대 경로나 누락된
엔드포인트는 `fetch` 안에서 모호하게 실패하는 대신 절대 URL을 설정하라고
알려 주는 `JsonAdapterError`(`code: 'config_error'`)로 거부됩니다.

```js
import * as db from '@gracefullight/json-adapter';

db.configure({ endpoint: 'https://api.example.com/common/adapter/json_adapter.php' });
const rows = await db.query('getUser', { id: 7 });
```

브라우저 전용인 것은 IIFE 스크립트 태그 빌드, 스크립트 디렉터리 기반
엔드포인트 감지, `<input type="file">` 요소 업로드, `XMLHttpRequest`가 필요한
업로드 진행률 보고(`onProgress`)입니다. 브라우저 밖에서는 `upload`가 진행률 없이
`fetch`로 계속 동작하고, `onProgress`를 넘기면 명확한 `JsonAdapterError`
(`code: 'config_error'`)로 거부됩니다.

## 브라우저 지원

`fetch`와 native `Promise`를 갖춘 브라우저: 현재 Chrome, Edge, Firefox, Safari와
그 webview. Internet Explorer 11은 지원하지 않습니다.

패키지는 브라우저에서 동작합니다. 이 저장소를 작업할 때만 Node.js 26(mise로
설치)이 필요합니다([개발](#개발)).

## 저장소의 파일

| 경로 | 내용 |
| --- | --- |
| `src/` | JsonAdapter TypeScript 소스 모듈(`index.ts`가 public API를 export) |
| `dist/json-adapter.mjs` | ESM 빌드, `npm run build`가 생성 |
| `dist/json-adapter.js` | IIFE 빌드(전역 `db`), `npm run build`가 생성 |
| `dist/types/index.d.ts` | public API에 대한 TypeScript declarations (IIFE 빌드가 만드는 전역 `db` 포함) |
| `test/` | vitest 스위트 (`npm test`) |
| `src/adapters/php/` | PHP backend adapter (`json_adapter.php`, `upload.php`, 테스트) |
| `src/adapters/asp/` | IIS용 Classic ASP (VBScript) 백엔드 어댑터 (**미검증**: 이 저장소에는 Classic ASP 자동 CI/런타임 테스트가 없으므로 `src/adapters/asp/README.md` 참고) |
| `src/adapters/jsp/` | Jakarta Servlet 6 / Java 21 어댑터 (`JsonAdapterServlet`, `UploadServlet`, 테스트) |
| `src/adapters/cs/` | .NET backend adapter (`JsonAdapter` 프로젝트, xUnit 테스트) |
| `examples/quickstart-php/` | 실행 가능한 PHP + SQLite 빠른 시작 (두 명령, 데이터베이스 서버 불필요) |
| `site/` | 데모 사이트 소스 (GitHub Pages; 시뮬레이션 백엔드, 패키지에는 포함되지 않음) |
| `docs/backend-contract.md` | 어댑터가 구현하는 요청 규격과 보안 규칙 |
| `docs/openapi.yaml` | 백엔드 어댑터 API의 OpenAPI 3.1 문서, 모든 어댑터가 공유 |
| `CHANGELOG.md` | 릴리스 노트 |

npm 패키지에는 `dist/`, `README.md`, `README.ko.md`, `CHANGELOG.md`가 포함됩니다.

## 개발

개발은 [mise](https://mise.jdx.dev/)를 통해 Node.js 26에서 이루어집니다. 도구와
git hook은 한 번만 설치하면 됩니다:

``` bash
mise install
mise run hooks
```

이후에는 평소처럼:

``` bash
npm ci
npm run lint
npx tsc --noEmit
npm test
npm run build
```

소스는 TypeScript(`tsc --noEmit`, TypeScript 7)로 작성하고 tsup으로 번들합니다(ESM `dist/json-adapter.mjs`, CommonJS `dist/json-adapter.cjs`, 전역 `db` IIFE `dist/json-adapter.js`). 선언 파일은 `tsc`가 `dist/types/`로 생성합니다.

`npm run lint`와 `npm run format`은 Biome(`biome check`)이고, 같은 검사가 hk
(`hk.pkl`)를 통해 pre-commit에서도 돕니다. 배포되는 패키지는 `engines.node`를
`>=18`로 선언하고 `fetch`만 있으면 동작합니다 — Node 26은 이 저장소를
개발·테스트하는 버전이지 라이브러리의 요구사항이 아닙니다. CI
(`.github/workflows/ci.yml`)는 hk 검사, 타입 검사, test suite, build를 Node 26에서
실행합니다.

### 릴리스

릴리스는 [release-please](https://github.com/googleapis/release-please)가
자동화합니다(`.github/workflows/release.yml`, 설정은
`release-please-config.json`과 `.release-please-manifest.json`). `main`에는
Conventional Commits로 커밋하면 됩니다. release-please가 다음 버전 범프
(`package.json`, `package-lock.json`, `CHANGELOG.md`)를 담은 릴리스 pull
request를 계속 갱신하고, 그 PR을 병합하면 릴리스가 만들어지며 워크플로가
번들을 빌드해 GitHub 릴리스에 첨부한 뒤 `@gracefullight/json-adapter`를 npm에도
배포합니다. npm 배포는 [trusted publishing](https://docs.npmjs.com/trusted-publishers)을
씁니다. 잡에 `id-token: write`를 주고 토큰이나 시크릿 없이 평범한 `npm publish`를
실행하며, 패키지가 공개이고 저장소가 공개이며 GitHub 호스티드 러너에서 돌기 때문에
provenance가 자동으로 붙습니다. 그 버전이 이미 npm에 있으면(예를 들어 잡을 다시
실행한 경우) 배포 단계는 그 사실을 알리고 실패하지 않습니다. 이 워크플로 파일의
이름을 바꾸면 npmjs.com에 설정된 trusted publisher를 맞춰 갱신하기 전까지 npm
배포가 중단됩니다. npm trusted publishing은 워크플로 파일명(`release.yml`)에
묶여 있습니다. 버전 범프 PR, 태그, 릴리스를 손으로 만드는 절차는 없습니다.

기본 `GITHUB_TOKEN`으로 열린 pull request는 다른 워크플로를 시작하지 않으므로
릴리스 PR에서는 CI가 혼자 실행되지 않습니다. 검사가 필요하면 그 PR을 사람으로
닫았다 다시 열거나, 그 브랜치에 빈 커밋을 푸시하세요
(`git commit --allow-empty -m "ci: trigger checks"`).

# TODO

* CSRF 공격에 대한 보안 => content-type json으로 처리

## JS

* Long polling
* `db.helper.dangerousHtml('element id,class', html)`처럼 html을 입력하는 함수를 분리하고, 나머지는 text만 기록하는 helper로 정리하는 작업 (이 작업으로 서버에서 xss replacer 부분을 제거할 수 있을 듯)
* pagination을 서버에선 `laravel`처럼 반환해주고 JS 단에서 처리가 가능하게 변경하기

``` json
{
  "total": 50,
  "per_page": 15,
  "current_page": 1,
  "last_page": 4,
  "from": 1,
  "to": 15,
  "data": [
    {
      // Result Object
    },
    {
      // Result Object
    }
  ]
}
```

## PHP

* mysql, mysqli, pdo 연결 모두 지원
* Classify

## ASP

* 기본 기능 추가
* 파일업로드 컴포넌트를 무료버전의 좋은 걸 찾아야한다
* Classify

## License

MIT + NO CLAUDE License (MITNC-1.0). [LICENSE](LICENSE)를 참고하세요.

2026-12-20 이전 버전(그 시점의 마지막 3.x 릴리스까지)은 Apache-2.0으로 배포되었습니다. [LICENSES/Apache-2.0.txt](LICENSES/Apache-2.0.txt)를 참고하세요.
