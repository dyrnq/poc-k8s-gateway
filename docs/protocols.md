# 协议：TLS、CONNECT、gRPC 与 UDP

[← README](../README.md) · [文档索引](README.md)

这一页讲的用例，以及每个用例的对象由哪个清单文件部署（全量对照见 [manifests.md](manifests.md)）：

| 清单 | 用例 |
|---|---|
| [`22-gateway.yaml`](../tests/e2e/gateway/manifests/22-gateway.yaml) | T15 |
| [`27-tlsroute.yaml`](../tests/e2e/gateway/manifests/27-tlsroute.yaml) | T25 |
| [`43-client-cert-frontend.yaml`](../tests/e2e/gateway/manifests/43-client-cert-frontend.yaml) | T43 |
| [`51-client-traffic-policy.yaml`](../tests/e2e/gateway/manifests/51-client-traffic-policy.yaml) | T51 |
| [`71-securitypolicy-authorization.yaml`](../tests/e2e/gateway/manifests/71-securitypolicy-authorization.yaml) | T71 |
| [`117-udproute-securitypolicy.yaml`](../tests/e2e/gateway/manifests/117-udproute-securitypolicy.yaml) | T117 |
| [`118-securitypolicy-client-cidr.yaml`](../tests/e2e/gateway/manifests/118-securitypolicy-client-cidr.yaml) | T118 |
| [`124-clienttrafficpolicy-tls.yaml`](../tests/e2e/gateway/manifests/124-clienttrafficpolicy-tls.yaml) | T124 |
| [`125-tcp-tls-termination.yaml`](../tests/e2e/gateway/manifests/125-tcp-tls-termination.yaml) | T125 |
| [`126-http-connect-tunnel.yaml`](../tests/e2e/gateway/manifests/126-http-connect-tunnel.yaml) | T126 |
| [`127-grpc-timeouts.yaml`](../tests/e2e/gateway/manifests/127-grpc-timeouts.yaml) | T127 |
| [`132-http3-alt-svc.yaml`](../tests/e2e/gateway/manifests/132-http3-alt-svc.yaml) | T132 |
| [`133-http3-off.yaml`](../tests/e2e/gateway/manifests/133-http3-off.yaml) | T133 |

---

## 前端 TLS 的版本与密码套件

`ClientTrafficPolicy.spec.tls` 有三个旋钮：`minVersion`、`maxVersion`、`ciphers`
—— nginx 那边的对应物是 `ssl-protocols` 和 `ssl-ciphers`（服务端那一侧）。

这一条量的是**握手**：版本和套件都是**握手时**的东西，光看配置不够 —— 配置说
的是"要了什么"，握手说的是"服务器照办了没有"。

五个变体放在**同一个网关**上：策略可以挂在 **listener** 上（targetRef 的
`sectionName` 就是 listener 的名字），所以一个代理服务五个 listener。

**没有策略的 listener，配置里连 `tls_params` 都没有。** 这不是"空的版本范围"，
是这个键**不存在**：

```json
"common_tls_context": {
  "alpn_protocols": ["h2", "http/1.1"],
  "tls_certificate_sds_secret_configs": [{"name": "eg-poc/eg-poc-tls", ...}]
}
```

版本范围**不是网关自己写进配置的**，是 `ClientTrafficPolicy` 写进去的。所以
这一条只能靠**握手**去证：默认范围是 Envoy 自己的（TLS 1.2 到 TLS 1.3）。

**但只要有策略碰这个 listener，范围就会被写进去 —— 哪怕那份策略的 `tls` 一节
一个字都没有。** 这一条 listener（`tlsnotls`）挂的策略不谈 TLS，config_dump 里
却是：

```json
"tls_params": {"tls_minimum_protocol_version": "TLSv1_2",
               "tls_maximum_protocol_version": "TLSv1_3"}
```

Envoy Gateway 的源码里写着为什么（`internal/gatewayapi/clienttrafficpolicy.go`）：
*"Make sure that the negotiated TLS protocol version is as expected if TLS is
used, regardless of if TLS parameters were used in the ClientTrafficPolicy or
not"* —— 它先把范围写成 TLS 1.2 到 1.3，策略里说了再改。**所以"配置里写着
TLSv1_2/TLSv1_3"说明不了"有策略管着 TLS"** —— 只说明"有策略碰着这个
listener"。

密码套件那一栏**空的** —— 空的意思是"用 Envoy 自己那一份"（配置里不写），
**不是**"不许用"。CRD 里写着非 FIPS 版的默认列表是
`ECDHE-ECDSA-AES128-GCM-SHA256`、`ECDHE-ECDSA-CHACHA20-POLY1305`、
`ECDHE-RSA-AES128-GCM-SHA256`、`ECDHE-RSA-CHACHA20-POLY1305`、
`ECDHE-ECDSA-AES256-GCM-SHA384`、`ECDHE-RSA-AES256-GCM-SHA384`。

**minVersion 和 maxVersion 各管一头。** 写 `minVersion: "1.3"` 是**升地板**
（天花板不动，还是 1.3）；写 `maxVersion: "1.2"` 是**降天花板**（地板不动，
还是 1.2）。

**被拒的客户端没有答复** —— 握手没走完，所以是状态码 **000**（不是 403、不是
错误页）：

| listener | 策略 | 客户端 | 结果 |
|---|---|---|---|
| default | 无 | TLS 1.2 | 200，TLSv1.2 |
| default | 无 | 默认 | 200，TLSv1.3 |
| tlsnotls | 无 `tls` 一节 | TLS 1.2 | 200，TLSv1.2 |
| tlsnotls | 无 `tls` 一节 | 默认 | 200，TLSv1.3 |
| tls13 | `minVersion: "1.3"` | TLS 1.2 | **000**（alert protocol version） |
| tls13 | `minVersion: "1.3"` | 默认 | 200，TLSv1.3 |
| tls12only | `maxVersion: "1.2"` | TLS 1.3 | **000** |
| tls12only | `maxVersion: "1.2"` | TLS 1.2 | 200，TLSv1.2 |

**密码套件列表是收窄，不是替换 —— 而且它管不到 TLS 1.3。** 策略写
`ciphers: [ECDHE-RSA-AES128-GCM-SHA256]`：

- 只提供这个套件的 TLS 1.2 客户端 → 200，协商出来的**就是它**；
- 只提供**另一个默认列表里的**套件（`ECDHE-RSA-CHACHA20-POLY1305`）的客户端 →
  **000**（没有共同套件）—— 说明列表确实**收窄**了；
- **TLS 1.3 的客户端照样通** —— TLS 1.3 有自己的一套密码套件，CRD 里写着
  *"This setting has no effect for TLS 1.3"*。

列表落在 listener 的 **TLS 参数**里（不是 TLS 上下文上）：

```json
"tls_params": {"tls_minimum_protocol_version": "TLSv1_2",
               "tls_maximum_protocol_version": "TLSv1_3",
               "cipher_suites": ["ECDHE-RSA-AES128-GCM-SHA256"]}
```

**两种组合 API 服务器直接拒了**（CRD 里的 CEL 校验）—— 策略**根本不会被创建**，
不是"创建了但不生效"：

| 写法 | API 服务器的拒绝理由 |
|---|---|
| `minVersion: "1.3"` + `ciphers` | setting ciphers has no effect if the minimum possible TLS version is 1.3 |
| `minVersion: "1.3"` + `maxVersion: "1.2"` | minVersion must be smaller or equal to maxVersion |

## TCP 上的 TLS 终止：网关解密，还是把密文原样搬过去

nginx 那边的对应物是 stream 模块的 `listen 443 ssl`（代理握手，后端收到明文）和
`listen 443`（后端自己握手，代理只把密文搬过去）。Gateway API 里这是
`listener.tls.mode` 的两个值：**Terminate** 和 **Passthrough**。

这一条钉死三件事：

- **Terminate：网关握手，后端收到明文。** 后端是一个**只会说 HTTP** 的应用 ——
  它能答，就说明它收到的是**明文的 HTTP 请求**。
- **Passthrough：密文原样过去，后端自己终止 TLS。** 后端是一个裸 TCP 的回声
  （`socat -v`），它的**日志**里就是它收到的东西：能看到客户端 ClientHello 里的
  SNI（明文），**看不到** `GET /` 这样的请求行。
- **两种路由选后端的方式不一样。** 手册里写得很直白（*"TCPRoute does not inspect
  SNI, so each backend needs its own listener"* / *"one listener fans out to multiple
  backends, dispatched by the client's SNI"*）：`TCPRoute` **不看 SNI**，一个
  listener 只能有一个后端；`TLSRoute` **看 SNI**，一个 listener 可以挂很多
  `TLSRoute`，客户端要的名字决定去哪一个。`TLSRoute` 两种模式都能用。

| listener | mode | 路由 | 客户端 | 结果 |
|---|---|---|---|---|
| tls-terminate | Terminate | TCPRoute | `term.poc.local` | 200，后端收到**明文** HTTP（`proto` 是 HTTP/1.1） |
| tls-sni | Terminate | TLSRoute × 2 | `sni-a.poc.local` | 200，落在 `echo-sni-a` 那个 Pod |
| tls-sni | Terminate | TLSRoute × 2 | `sni-b.poc.local` | 200，落在 `echo-sni-b` 那个 Pod |
| tls-passthrough | Passthrough | TLSRoute | `pass.poc.local` | **000**（后端答不了密文），但连接**确实到了后端** |

**"后端收到了"不能只看答复。** Passthrough 那一条的客户端**没有答复**（000）——
后端收到的是密文，它答不了。而"没有答复"跟"请求根本没过去"长得一模一样。所以
这一条用**集群的计数器**（`upstream_cx_total` 前后对比）证明连接确实到了后端，
再用**后端自己的日志**证明它收到的是密文（里面有 SNI，没有请求行）。

**那个 cluster 的名字以 `rule/-1` 结尾。** Envoy Gateway 按路由来命名 cluster
（`<种类>/<命名空间>/<路由>/rule/<序号>`），而 `HTTPRoute` 有规则、序号是 `0`，
**`TCPRoute` 和 `TLSRoute` 没有规则** —— 它们的 cluster 是
`tcproute/eg-poc/eg-poc-tls-term/rule/-1`、
`tlsroute/eg-poc/eg-poc-tls-term-pass/rule/-1`。按名字找 cluster 的正则要是只认
数字，就永远找不到它们。

**Passthrough 的 listener 连传输套接字都没有。** config_dump 里那个 listener
**没有** `transport_socket`（也就没有 `common_tls_context`）—— 网关手上没有证书，
它没有东西可以握手。Terminate 的那个 listener 的证书是 `eg-poc/eg-poc-tls`
（SDS 名字）。

**证书要盖住所有被服务的名字。** 手册里写着：listener 的证书必须覆盖挂在它上面
的路由的主机名（通配符或者 SAN 列表），路由的主机名也必须匹配 listener 的
主机名模式，否则**路由会被拒绝**（状态条件里写着）。这一条用的还是 POC 运行时
生成的那张证书，它的 SAN 列表里有 `term.poc.local`、`sni-a.poc.local`、
`sni-b.poc.local`、`pass.poc.local`。

## HTTP CONNECT 隧道：网关转发 CONNECT，还是网关终结 CONNECT

nginx 那边的对应物是 `proxy_connect`（把 CONNECT 请求原样转给上游，让上游终结
隧道），Envoy Gateway 里是 `BackendTrafficPolicy.spec.httpUpgrade`。CRD 里写着
这个字段的意思：*"HTTPUpgrade defines the configuration for HTTP protocol upgrades.
If not specified, the default upgrade configuration (websocket) will be used"* ——
**不写策略的那条路由，只有默认的 websocket 升级**。手册上的例子就是一个 CONNECT
代理：`httpUpgrade: [{type: CONNECT}]`。

Envoy 自己的文档把 CONNECT 分成两种（*"Envoy can handle CONNECT in one of two
ways, either proxying the CONNECT headers through as if they were any other request,
and letting the upstream terminate the CONNECT request, or by terminating the CONNECT
request, and forwarding the payload as raw TCP data"*）：

| | 谁终结 CONNECT | 客户端看到 | 后端看到 |
|---|---|---|---|
| 转发 CONNECT（默认） | **后端** | **200**（后端给的，Envoy 转手） | **CONNECT 请求**（连请求头一起） |
| 网关终结 CONNECT | **网关** | **200**（网关自己编出来的） | 只有**负载**（裸 TCP） |

CRD 里 `httpUpgrade[].connect.terminate` 写得很直白：*"Terminate the CONNECT
request, and forwards the payload as raw TCP data."* 而且它**只允许**配在
`type: CONNECT` 上（CEL 规则：*"The connect configuration is only allowed when the
type is CONNECT"*）。

这一条钉死四件事：

- **默认（转发）模式下，CONNECT 请求确实穿过网关到了后端。** 后端是个
  `socat -v` 的裸 TCP 服务：**它自己的日志**里有 CONNECT 请求行
  （`CONNECT target.poc.local:8080 HTTP/1.1`）。
- **网关终结的时候，后端看不见 CONNECT 请求。** 同一个后端换成裸回声（它根本
  不懂 CONNECT），网关把请求头剥掉、把负载当裸 TCP 转过去 —— 后端的日志里
  **只有负载**，没有请求行。
- **两种模式下客户端都拿到 200，但不是一个 200。** 转发模式那个 200 是**后端**给的
  （Envoy 等的是上游的答复，等到了才把连接当成隧道）；终结模式那个 200 是**网关**
  自己编出来的（Envoy 文档：*"On receipt of initial TCP data from upstream, the
  router will synthesize 200 response headers"*）。所以**光看客户端分不出来** ——
  分辨的办法在下面那条。
- **没有策略的那条路由，压根匹配不上 CONNECT 请求。** 它的 match 还是 path
  match，而 HTTP/1.1 的 CONNECT 请求**没有路径** —— 客户端拿到的是 **404**（路由
  没匹配上），后端什么都没收到。Envoy 文档里那个"CONNECT 支持**默认是关的**、
  网关自己编一个 **403**"（*"Envoy CONNECT support is off by default (Envoy will
  send an internally generated 403 in response to CONNECT requests)"*）是**另一样
  东西**：那是"路由匹配上了、但那条路由不许升级"时的答复 —— 这里**没走到那一步**。

还有四处容易看错：

- **有 CONNECT 升级的那条路由，match 不是 path match，是 `connect_matcher`。**
  HTTP/1.1 的 CONNECT 请求**没有路径**（Envoy 文档：*"for HTTP/1.1 CONNECT
  requests do not have a path, and can only be matched using a connect_matcher"*）。
  对照组（没有策略的那条）还是普通的 path match。
- **`terminate: true` 在 xDS 里是个空对象。** 别去找 `terminate` 这个字段 ——
  Envoy 的 `ConnectConfig` 里只有 `proxy_protocol_config` 和 `allow_post`；
  **空的 `connect_config: {}` 在不在**才是"网关终结"和"转给后端"的区别。
- **CONNECT 的匹配看的是目标，不是 Host 头。** Envoy 文档：*"When doing
  non-wildcard domain matching for CONNECT requests, the CONNECT target is matched
  rather than the Host/Authority header. You may need to include the port (e.g.
  hostname:port) to successfully match"*。这一条的路由没有主机名（通配符），
  所以不受影响；但要按名字分流的集群，得把 `host:port` 整个写进 CONNECT 目标里。
- **上游那头得答一个 2xx，隧道才起得来。** 转发模式是**后端**终结 CONNECT，Envoy
  等的是**后端的答复**：只有 **2xx** 才把这条连接当成隧道（Envoy 的 HTTP/1 客户端
  编解码器：状态码在 200 到 300 之间、而且答的是 CONNECT 请求，才"进升级模式"）。
  **101 不算**：1xx 是**临时答复**（informational），Envoy 把它当临时答复转给
  客户端，隧道**根本没起来** —— 负载也就回不来。
- **后端的答复得是 2xx，而 socat 的参数里写不出这个答复。** socat 自己把参数拆开
  （`SYSTEM:` 后面那一串交给 shell），`printf` 的引号和换行撑不过去 —— shell 拿到
  的是一条坏命令，直接死了，后端**一个字节也不答**，网关拿到的是 **503**
  （*"upstream connect error or disconnect/reset before headers"*）。所以答复是一段
  **脚本**，从 ConfigMap 挂进去：脚本里的字就是它字面的样子。

| listener | 策略 | 客户端 | 后端看到 | 状态码 |
|---|---|---|---|---|
| connect | `httpUpgrade: [{type: CONNECT}]` | CONNECT + 负载 | **CONNECT 请求** + 负载 | **200**（后端给的） |
| connect-term | `httpUpgrade: [{type: CONNECT, connect: {terminate: true}}]` | CONNECT + 负载 | 只有**负载** | **200**（网关给的） |
| connect-plain | 没有策略 | CONNECT + 负载 | 什么都没有 | **404**（路由没匹配上） |

**"隧道通了"不能只看客户端。** 转发和终结两种模式下，客户端都能拿到一个答复，
负载也都能穿过去 —— 差别在**后端看见的是什么**。所以这一条用**后端自己的日志**
（`socat -v`）当证据：转发那条的日志里有 CONNECT 请求行，终结那条的日志里
**只有负载**，对照那条的日志里**什么都没有**。

**负载不能带 `Content-Length`。** Envoy 的 HTTP/1 编解码器对 CONNECT 请求是
挑的：带了一个不是 0 的 `Content-Length` 就直接 **400**（*"a payload with a
CONNECT request has no defined semantics, and may be rejected"*），带
`Transfer-Encoding` 是 **501**。CONNECT 的请求头一过，后面连接上剩下的字节就
是**隧道里的数据**了（不是 body，也不是再来一个请求）—— 所以客户端可以不等答复
就先发负载（终结模式里必须这样：网关要等**上游先有数据**才编得出那个 200）。

## gRPC 的三个超时：请求超时、流的最长时长、空闲超时

GRPCRoute **自己没有超时字段** —— 手册开头就写着：*"Unlike HTTPRoute, the Gateway
API GRPCRoute resource does not (yet) expose a native timeouts field"*（上游的跟踪
issue 叫 "Support Request Timeouts for GRPCRoute"）。所以 gRPC 的超时只能走
`BackendTrafficPolicy`，而且是**挂在 GRPCRoute 上**（`targetRefs` 里写
`kind: GRPCRoute`）。

三个字段，测出来是三件不同的事：

| 字段 | 管的是 | 手册的说法 |
|---|---|---|
| `requestTimeout` | **整个答复** | *"the maximum duration for the entire response to be received from the upstream. This bounds unary RPCs. Set it to 0s to disable it for streaming RPCs, which otherwise would be cut off once the timeout elapses"* |
| `maxStreamDuration` | **整条流**（从请求发出到答复读完） | *"the maximum duration of a stream... It does not apply to non-streaming requests. Set it to 0s to allow streams to run indefinitely"* |
| `streamIdleTimeout` | **流里没动静的那段时间** | *"the amount of time a stream may exist with no upstream or downstream activity. Use this to reclaim idle streams without capping a healthy long-lived stream's total duration"* |

**默认的请求超时是 15 秒，而且它盖的是整个上游答复。** Envoy 自己的路由文档写得很
清楚：*"This spans between the point at which the entire downstream request (i.e.
end-of-stream) has been processed and when the upstream response has been completely
processed"* —— 它**不是**"等答复头的超时"，而是**整条流**的时限。手册开头那句
*"The default request timeout is 15 seconds in Envoy Proxy, which will terminate
long-lived streaming RPCs"* 就是这个意思。

**一条 GRPCRoute 只能挂一条 BackendTrafficPolicy。** 手册：*"A GRPCRoute can have at
most one BackendTrafficPolicy attached to it; a second policy targeting the same route
is rejected as Conflicted"* —— 所以这条用例是**三条路由三条策略**，而不是在一条路由
上写三个旋钮。

用例的做法：一个**自己会拖时间**的后端（`tests/e2e/gateway/grpc-timeout-server`，
三种慢法：**答复来得很晚**、**每几秒一个帧**、**一个帧之后就不吭声了**）和一个
**会报告结果**的客户端（**帧数、耗时、gRPC 状态、HTTP 状态**）。

| 路由 | 策略 | 这次调用 | 结果 |
|---|---|---|---|
| control | 没有策略 | 答复晚 20 秒 | **15 秒被砍**：**200**（trailers-only），gRPC 状态 **14**（UNAVAILABLE） |
| request | `requestTimeout: 0s` | 答复晚 20 秒 | **通了**：200，gRPC 状态 0，**20 秒** |
| stream | `maxStreamDuration: 5s` | 每 2 秒一个帧，10 个 | **5 秒被砍**：来了 3 个帧，然后流重置 |
| idle | `streamIdleTimeout: 2s` | 一个帧之后沉默 10 秒 | **2 秒被砍**：1 个帧，然后流重置 |
| idle | `streamIdleTimeout: 2s` | 每 1 秒一个帧，10 个 | **通了**：10 个帧，**9 秒** —— **流在动就不算空闲** |

配置这一侧也钉死了：**策略里的超时写进了路由的动作里** —— `timeout: 0s`、
`max_stream_duration: {max_stream_duration: 5s}`、`idle_timeout: 2s`；而**对照那条
路由的 config_dump 里连超时都没有**（没有策略就没有这些字段，用的是 Envoy 的默认
值 15 秒）。

还有四处容易看错：

- **空闲超时不是"流的最长时长"。** Envoy 的 `idle_timeout` 文档：*"Each time an
  encode/decode event for headers or data is processed for the stream, the timer will
  be reset"* —— **流在动，计时器就一直被重置**。上表最后一行就是证据：每 1 秒一个帧
  的流活了 9 秒（比空闲超时 2 秒长得多），**照样通**。
- **被砍的时候客户端看到什么，取决于答复头到没到。** Envoy 的 `idle_timeout` 文档：
  *"If the timeout fires, the stream is terminated with a 408 Request Timeout error
  code if no upstream response header has been received, otherwise a stream reset
  occurs"*。这条用例里被砍的流**答复头早就到了**（第一个帧一来就带上了头），所以
  客户端看到的是**流重置**，不是 408；而**请求超时**那一次（后端 20 秒后才答复）拿到
  的是**网关自己编的答复**。两种情况别当成同一个。
- **网关自己编的那个答复是 gRPC 的答复，状态在 trailer 里。** 答复头还没到就被砍
  的时候，Envoy 编的是一条 **trailers-only** 的 gRPC 答复：**HTTP 200**、
  `content-type: application/grpc`、**状态在 trailer 里**、**正文一个字也没有**
  （Envoy 的 `prepareLocalReply`：gRPC 的请求一律把状态码改成 200，把 gRPC 状态放进
  trailer）。所以客户端读到的是 **0 个帧**、**没有错误**，状态得从 trailer 里读 ——
  HTTP 状态码在这里**什么也说明不了**。
- **请求超时给的是 UNAVAILABLE，不是 DEADLINE_EXCEEDED。** Envoy 内部那个答复是
  **504**（*"upstream request timeout"*），而 gRPC 的对照表（*"the HTTP to gRPC
  status code mapping"*）里 **504 → UNAVAILABLE（14）** —— 手册在验证那一节里写的
  是 *"a unary call that exceeds requestTimeout returns gRPC status DEADLINE_EXCEEDED
  (HTTP 504)"*，**实测不是这样**（DEADLINE_EXCEEDED 是 `maxStreamDuration` 那条路
  的状态：Envoy 的 `onStreamMaxDurationReached` 明确写死了
  `DeadlineExceeded`）。别照着手册写断言，也别照着手册理解客户端看到的东西。
- **`maxStreamDuration` 只管流式的请求。** 手册：*"It does not apply to non-streaming
  requests"* —— 一次性到齐的答复由 `requestTimeout` 管。

还有一处**配置上的连带**：那条把请求超时刻成 `0s` 的路由，**空闲超时也变成了
`0s`**（也就是关掉）。Envoy Gateway 怕**空闲超时比请求超时短**（流先被空闲超时
砍掉，请求超时还没到），所以没有策略写空闲超时时，它拿请求超时来当空闲超时；
请求超时被关掉了，空闲超时也就一起关掉（`idle_timeout: 0s`）。

## UDP 上的授权：被拒的数据报是"没有回答"，不是 403

HTTP 侧的授权规则（T71）是一套 RBAC 过滤器，拒绝了会回 **403**。UDP 这边
（T117）**不是**那一套：被拒的数据报是**悄悄丢掉**的 —— 不报错、不回话，
客户端只能等到超时。

用例需要**两个不同的源地址**才看得出区别，所以这个网关自己有一份
EnvoyProxy，Service 是 **LoadBalancer**（k3s 的 ServiceLB 把地址开在节点
上，那是集群外唯一走得通的路），另外带一个自己的客户端 Pod。

**先得说清楚"网关看到的源地址"是谁** —— 这是这个用例最难的地方，也是它在
CI 里翻过一次车的地方：

- **集群里的客户端 Pod**：源地址就是它的 Pod IP（Pod 发出的数据报**不被伪
  装**），在 Pod 网段 `10.42.0.0/16` 里 → 放行，数据报**原样回来**（后端是
  个 socat，读到什么写回什么）；
- **集群外的 runner**：**看环境**。

在**本地**（k3s 跑在 Docker 里，测试脚本在容器外面）runner 的源地址是
`172.17.0.1`（docker0），**不在**那个网段里 → 数据报**被丢掉**，**什么都没有**。

在 **CI** 里不一样：k3s **就装在跑测试的那台机器上**，runner 就是那台机器本
身。它发给 LoadBalancer 地址（节点自己的地址）的数据报，是**节点自己发出来
的**；kube-proxy 对"本机发出的"流量（`--src-type LOCAL`）做伪装，源地址变成
节点的 cni0 地址（`10.42.0.1`）—— **落在 Pod 网段里**。于是"放行 Pod 网段"
这条规则**把 runner 放进来了**，数据报回得来。用例第一次跑 CI 就死在这儿：
期望"什么都没有"，实际拿到了回音。

**所以规则不能是"一个网段"，得是"一个具体的地址"。** 用例在跑的时候把规则改
窄，用**同一个**客户端、**同一个**监听器、**同一条**路径，只换规则里的那个地
址，看结论怎么翻：

1. 先改成一个**谁都不拥有**的地址（`192.0.2.1/32`）—— 用例自己建的那个客
   户 Pod（`poc-udp-policy-client-probe`）的数据报**被丢掉**，它自己的日志里
   写着 `attempt 0: no reply`；
2. 再改成**那个客户端自己的**地址（`10.42.0.x/32`）—— **同一个** Pod 的下
   一个数据报就**原样回来**了（日志里 `reply=[poc-udp-policy]`）。

规则改窄之后，runner 就**一定**在规则外面 —— 不管它的地址在路上被改写成什
么 —— 它的数据报**被丢掉**。跑完用例再把规则改回清单里的样子。

**计数器说得很直白**。被拒的那一个：

| 计数器 | 变化 |
|--------|------|
| `udp.service.downstream_sess_no_route` | **+1** |
| `udp.service.downstream_sess_rx_datagrams` | 不动 |
| `udp.service.downstream_sess_tx_datagrams` | 不动 |
| `udp.service.downstream_sess_total` | 不动 |
| `cluster.udproute/eg-poc/eg-poc-udp-policy/rule/-1.udp.sess_rx_datagrams` | 不动 |

也就是说：**被拒的数据报连会话都没建**。不是"建了会话再把数据报丢掉"，是
**根本没有会话** —— 后端那边什么也没看见（后端集群的计数器不动），访问
日志里也**没有它**（UDP 的访问日志是会话结束（空闲 60 秒）时才写的，没有会
话就没有日志）。

**UDP 的授权不是 RBAC 过滤器，是 UDP 代理自己的匹配器**。config_dump 里，
8111 那个 listener 的 `udp_proxy_config` 是这样的（网段是清单里那条规则的；用
例跑的时候它会变成 `192.0.2.1/32`、客户端自己的那个 `/32`，最后再变回来）：

```json
"matcher": {"matcher_list": {"matchers": [{
  "predicate": {"single_predicate": {
    "input": {"name": "client_ip",
              "typed_config": {"@type": ".../network.v3.SourceIPInput"}},
    "custom_match": {"name": "ip_matcher",
      "typed_config": {"@type": ".../input_matchers.ip.v3.Ip",
                       "cidr_ranges": [{"address_prefix": "10.42.0.0", "prefix_len": 16}]}}}},
  "on_match": {"action": {"name": "route",
    "typed_config": {"cluster": "udproute/eg-poc/eg-poc-udp-policy/rule/-1"}}}}]}}
```

**没有 `on_no_match`** —— 匹配不上就没有路由，数据报到此为止。

**规则只能用 `clientCIDRs`**。拿请求头做 principal 的策略在 UDP 上是**配不
出来**的：数据报里没有请求头。用例故意留了这样一份策略挂在另一条路由
（8112）上，看**谁**会拒绝它：

- **API 服务器收**。`kubectl apply --dry-run=server` 建的出来（"created
  (server dry run)"）—— CRD 里没有"这个 principal 用在 UDP 上不行"的校验。
- **控制面拒**。策略的状态是 `Accepted=False`、`reason=Invalid`、消息是
  `Invalid SecurityPolicy for UDP route: rule 0: headers not supported for UDP.`。

**被拒的策略不等于"这条路被关上了"** —— 恰恰相反：那条路由**完全没有授权**。
config_dump 里 8112 那个 listener 的 `udp_proxy_config` 里**一个匹配器都没有**，
只有一句 `on_no_match`（直接路由到后端）：

```json
"matcher": {"on_no_match": {"action": {"name": "route",
  "typed_config": {"cluster": "udproute/eg-poc/eg-poc-udp-policy-l4/rule/-1"}}}}
```

于是**同一个客户端**（同一个源地址、同一个网关）：数据报发到 8111 → **被丢
掉**；发到 8112 → **原样回来**。策略被拒的时候，Envoy Gateway 站在**放行**
的那一侧，不是拒绝的那一侧 —— 想要"配不出来就关上"，得自己在清单里保证每
条 UDP 路由都有配得出来的策略。

**最后量一次："放行 Pod 网段"这条规则本身是什么效果，取决于环境。** 用例把
规则改回清单里的样子（`10.42.0.0/16`），再发一个数据报，然后**照着计数器核
对**它到底是哪一种：

| 环境 | runner 的数据报 | 计数器 |
|------|-----------------|--------|
| **CI**（runner 就是节点） | **回得来** | 后端集群的 `udp.sess_rx_datagrams` **+1** |
| **本地**（runner 是另一台机器） | **被丢掉** | `udp.service.downstream_sess_no_route` **+1** |

这不是策略的问题，是"网关看到的源地址"的问题：CI 里那个地址落在 Pod 网段
里，本地它落在外面。所以用例断言的是**计数器跟答案一致**，而不是某一种答
案 —— 哪种答案取决于环境，哪种都不该判失败。

## 客户端 IP 黑白名单：先得知道 Envoy 看到的是谁

`principal.clientCIDRs` 是授权规则的另一半：**"谁能连进来"**（另一半是 T71
用的请求头）。

**第一个坑：Envoy 看到的"客户端地址"不是外面那台机器的地址。** k3s 的
ServiceLB 在 **TCP** 上是**用户态代理**（klipper-lb 里的 socat），它从**自
己的 Pod IP** 去连 Envoy —— 所以 Envoy 看到的对端地址是 ServiceLB 那个 Pod
的地址（`10.42.0.x`，**在 Pod 网段里**），跟客户端是谁没关系。用例量的就是
这个：不带 `X-Forwarded-For` 的请求，规则里那个放行 Pod 网段的策略**放行
了**（200）—— 外面那台机器的地址是 `172.17.0.1`，**不在**网段里。

也就是说：**在这条路上，IP 黑白名单分不出"集群里的"和"集群外的"**。

**线索只有 `X-Forwarded-For`**，而它**是客户端自己写的**。主网关上的
`ClientTrafficPolicy`（T51 那个）把客户端地址取自这个头，所以用例就用这个
头扮演不同的来源：

| 来源（头里的地址） | `/client-cidr` | `/client-cidr/shadow` | `/client-cidr/default` | `/client-cidr/implicit` |
|---|---|---|---|---|
| `10.42.0.81`（在放行的网段里） | 200 | **403** | 200 | 200 |
| `198.51.100.9`（哪条规则都不匹配） | **403** | 403 | **200** | **403** |
| `192.0.2.7`（在 `/client-cidr/default` 规则拒绝的网段里） | 403 | 403 | **403** | 403 |
| 不带头 | 200 | 403 | 200 | 200 |

四条路由**两两之间只差一个变量**：

- `/client-cidr`：`defaultAction: Deny`，规则放行 Pod 网段；
- `/client-cidr/shadow`：同样的网段写两遍，**先 Deny 后 Allow** → 403
  （**第一条命中的说了算**，跟 T71 用请求头时一个规矩）；
- `/client-cidr/default`：`defaultAction: Allow`，规则拒绝一个网段；
- `/client-cidr/implicit`：**没有 `defaultAction`**。

**没写 `defaultAction` 的兜底是 Deny，不是 Allow**。这一点值得再说一遍，
因为容易读反；实测和 config_dump 都一样：没写的时候，Envoy 那边落下来的是
`on_no_match` → **DENY**。

config_dump 里 `/client-cidr/shadow` 那条策略长这样：

```json
"matcher_list": {"matchers": [
  {"predicate": {... "cidr_ranges": [{"address_prefix": "10.42.0.0", "prefix_len": 16}]},
   "on_match": {"action": {"name": "deny-cluster-pods",
                           "typed_config": {"action": "DENY"}}}},
  {"predicate": {... 同一个网段 ...},
   "on_match": {"action": {"name": "allow-cluster-pods",
                           "typed_config": {"name": "ALLOW"}}}}]},
"on_no_match": {"action": {"name": "default", "typed_config": {"action": "DENY"}}}
```

两条规则**网段完全一样**，顺序不一样，答案就反过来。

**头里的哪一条算数？最后一条。** 主网关的客户端地址检测落成 config_dump 里
的 `use_remote_address: false` + `skip_xff_append: true`（**没有**
`xff_num_trusted_hops`），于是客户端地址 = 头里的**最后一条**。实测：头是
`198.51.100.9, 10.42.0.81` → 放行（200）；头是 `10.42.0.81, 198.51.100.9`
→ 拒绝（403）。

**这是"客户端自己写的头"的另一面**：IP 黑白名单挂在一个**相信客户端所写的
X-Forwarded-For** 的网关后面，等于让客户端自己决定要不要被放行 —— 策略再
严，客户端只要把头写成放行的网段就进去了。真正的黑白名单得靠**连接的对端
地址**（TCP 代理那条路上不可得），或者 PROXY 协议那种**由代理写**的来源信
息。

---

## HTTP/3 的通告：`alt-svc` 头说的是哪个端口

`ClientTrafficPolicy.spec.http3` 让网关在自己的 HTTPS listener 端口上**听
QUIC**，并且用一个 `alt-svc` **响应头**告诉客户端这件事 —— 就是 CDN 用来
指向自己那个 HTTP/3 端点的那个头（RFC 7838）。客户端看到它，下次就用
HTTP/3 来。

这一条量的是**那个头**：它写了什么端口，以及**哪些头不该到客户端**。

### 通告是 listener 的属性

策略可以挂在**一个 listener** 上（`targetRefs[].sectionName` 就是 listener 的
名字），所以一个网关上有三个 listener，三种结果：

| listener | 策略 | 客户端看到的 `alt-svc` |
|---|---|---|
| `http3`（8453） | `http3: {}` | `h3=":8453"` —— **listener 自己的端口** |
| `http3port`（8454） | `http3: {advertisedPort: 443}` | `h3=":443"` —— **前面那台负载均衡器的端口** |
| `plain`（8455） | 没有策略 | **没有这个头** |

`advertisedPort` 只改**头里的端口**，listener 和 Service 的端口**不动** —— 这
正是这个旋钮的用处：网关前面有一台把 443 暴露出去的负载均衡器时，头里必须写
443，哪怕代理自己听的是 8454。

**没有策略的 listener 连头都不写**，客户端只能退回 HTTP/1.1 或 HTTP/2。

### 后端通告的那个，到不了客户端

后端**自己**也可以通告 HTTP/3。但那个通告写的是**后端**的端口，客户端会
当成**网关**的端口去读 —— 所以 Envoy Gateway 把它**记下来**（这就是网关
以后能跟那个后端说 HTTP/3 的原因）**再摘掉**：

| 路由 | 客户端看到的 `alt-svc` |
|---|---|
| 到 `echo-v1` 的那条（后端什么都不说） | 没有头 |
| 到那个会通告的后端，**网关这一头有** HTTP/3 | `h3=":8453"` —— **网关自己的** |
| 到那个会通告的后端，**网关这一头没有** HTTP/3 | **没有头**（后端那个被摘了，网关自己也没有可补的） |

"**被记下来了**"这一半不是从响应头看出来的 —— 响应头只能证明它**没**到客户
端。记下来的证据在**集群配置**里：那个集群带一个 `auto_config`，里面有
`http3_protocol_options` 和一个 **alt-svc 缓存**：

```json
"auto_config": {
  "http_protocol_options": {},
  "http3_protocol_options": {},
  "alternate_protocols_cache_options": {"name": "Service-eg-poc-echo-http3-alt-0beaa43f"}
}
```

到 `echo-v1` 的那个集群**连 `typed_extension_protocol_options` 都没有** ——
它不需要 alt-svc 缓存，因为后端从来没有通告过。

### 端口必须是 Envoy 拨号的那个端口

Envoy 只认**端口对得上、又不带主机名**的通告（手册：*"Envoy only honors an
alt-svc entry whose port is the port it dials the backend on, and that names
no host"*）。Service 后端的那个端口是 **Pod IP + targetPort**，**不是**
Service 端口 —— 所以后端通告 `h3=":443"`、而 Service 把 443 转到 8443 的
话，这条通告**根本不会被记下来**（Auto 模式就一直走 TCP）。用例里那个后端
通告的正是 `h3=":8443"`，也就是它的 targetPort。

### 用例量的是通告，不是 QUIC 本身

集群里那个客户端是 `curlimages/curl`，**它不会说 HTTP/3**。所以这一条证明
的是"**客户端被正确地告知了**"，不是"QUIC 真的通了" —— 后者要么在
Kubernetes 里做（UDP 没法 port-forward，issue 47862），要么用带 HTTP/3 的
curl 从集群外面打。

**一个自己踩到的坑**：`alt-svc` 头里的协议名是 **`h3`** —— 里面的 `3` 不是
端口。按 `h3="..."` 整个 token 抓数字的话，客户端会拿到两个"端口"：一个 3，
一个真的端口。断言"没有通告"（头一个都没有）就会**永远失败**。端口要从
冒号**后面**取。

---

## HTTP/3 不开的五种情形：警告还是拒绝

`BackendTrafficPolicy.spec.http3` 让网关跟后端说 HTTP/3。这个字段**不是说什么都行**
—— v1.10 的手册把它的边界画得很清楚，而且这些边界分成**两类**：一类是**警告**，
一类是**准入拒绝**。

| # | 情形 | 结果 |
|---|---|---|
| 1 | 后端**没有 TLS** | **警告** |
| 2 | 后端**不验证证书**（`insecureSkipVerify`） | **警告** |
| 3 | 后端声明 HTTP/2 或 gRPC 的 `appProtocol` | **警告** |
| 4 | 同一个策略里还设了 `useClientProtocol` | **拒绝** |
| 5 | 同一个策略里还设了 `proxyProtocol` | **拒绝** |

**警告**那一类：策略**被接受**（`Accepted=True`），**其余部分照样生效**，策略自己在
状态里报一个 `Warning` 条件（reason `UnsupportedHTTP3Backend`），消息里**点名那条
路由**。

**拒绝**那一类：API 服务器**根本不收**这个对象 —— 它**到不了控制面**，连"这个策略
被接受了没有"这句话都不用说。

### 警告：策略还在，只是 HTTP/3 没了

手册的原话是 *"HTTP/3 is left off for that route, **the rest of the policy still
applies**, and the policy reports a Warning condition naming the route"*。

三条警告的**说法**各不相同，但**形状一样**：先说为什么关掉，再说是哪几条路由。

| 情形 | 消息里的那句 |
|---|---|
| 没有 TLS | `HTTP/3 is disabled because HTTP/3 requires TLS to the backend, configured with a BackendTLSPolicy or the Backend's spec.tls` |
| 不验证证书 | `HTTP/3 is disabled because insecureSkipVerify cannot be used together with http3, configure the backend's CA certificate instead` |
| HTTP/2 或 gRPC | `HTTP/3 is disabled because backends with an HTTP/2 or gRPC appProtocol cannot be used together with http3` |

消息的**尾巴**是一样的：`for these routes: [eg-poc/<路由名>]` —— 一个策略挂在好几条
路由上的时候，名字是**一串**。

**为什么后端没有 TLS 就不行**：QUIC **永远跑在 TLS 上**（手册：*"QUIC always runs over
TLS"*）。明文的后端没有 QUIC 可说。

### 一个警告，两个理由

h2c（HTTP/2 明文）的后端**撞上两条**：它既是**明文**的（没有 TLS），又声明了
**HTTP/2** 的 `appProtocol`。两个理由**在同一条消息里**，用 `; ` 连着：

```
HTTP/3 is disabled because HTTP/3 requires TLS to the backend, ...; HTTP/3 is disabled because backends with an HTTP/2 or gRPC appProtocol cannot be used together with http3, for these routes: [eg-poc/eg-poc-http3-off-h2c]
```

**只查其中一条**的断言会漏掉另一半 —— 用例断言的是**两条都在**。

**`appProtocol` 有两个地方可以写，两处都认**：

- Backend 资源的 `spec.appProtocols`；
- Service **端口**上的 `appProtocol`（`kubernetes.io/h2c`）。

两条路由指向**同一个 Service**：一条在 Backend 里写 `appProtocols`，另一条不写
（让 Service 端口的那个说了算）。**两条都拿到了同一条警告**。

### 「其余部分照样生效」怎么证明

策略里除了 `http3`，还写了 `loadBalancer: {type: Random}`。HTTP/3 被关掉了，
**负载均衡算法还在集群配置里**：

```
the cluster of eg-poc-http3-off-notls balances with envoy.load_balancing_policies.random
```

**证人得挑一个不是默认值的设置** —— v1.10 里没有负载均衡策略的路由**默认就是
`LeastRequest`**，拿 `LeastRequest` 当证人等于什么都没证明（拿"默认值"去证明
"默认值"，两边一样）。

### 拒绝：那两条 CEL 规则

`http3` 和 `useClientProtocol` / `proxyProtocol` **不能共存**。手册给的理由是
*"the first would have Envoy pick the upstream protocol from the downstream
request, and PROXY protocol is a TCP preamble with no QUIC equivalent"* ——
一个是**上游协议跟着下游走**，一个是**TCP 的前导语，QUIC 没有对应的东西**。

这不是 webhook 拦的，是 **CRD 里的一条 CEL 规则**，API 服务器在**存之前**就拒了：

```
spec: Invalid value: useClientProtocol cannot be used together with http3
spec: Invalid value: proxyProtocol cannot be used together with http3
```

规则本身挂在 CRD 的 `spec` 上（**不在** `http3` 字段上）：

```
!has(self.http3) || !has(self.useClientProtocol) || !self.useClientProtocol
!has(self.http3) || !has(self.proxyProtocol)
```

**看的是 `http3` 这个字段在不在**，跟 `mode` 设成了什么无关 —— `http3: {}` 也算。

### 数据面：HTTP/3 真的是关的

控制面说了不算，数据面得看。四条路由的四个集群，**一个 HTTP/3 设置都没有**：
`http3_protocol_options` 和 `alternate_protocols_cache_options` **都是 0**。

到那个不验证证书的后端的集群**有** `auto_config`，但**里面没有 HTTP/3 的那一档**
—— 它是 TLS 后端，所以 Envoy 走的是 `auto_config` 里的 HTTP/1.1 和 HTTP/2，
只是**没有第三档**。

**路由照旧通**：那条"HTTP/3 被关掉"的路由**回 200** —— 策略没有被扔掉，只是
HTTP/3 被留在外面了。
