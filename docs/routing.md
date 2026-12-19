# 路由：拓扑、路径改写、L4 与 PROXY 协议

[← README](../README.md) · [文档索引](README.md)

这一页讲的用例，以及每个用例的对象由哪个清单文件部署（全量对照见 [manifests.md](manifests.md)）：

| 清单 | 用例 |
|---|---|
| [`23-httproute.yaml`](../tests/e2e/gateway/manifests/23-httproute.yaml) | T06、T07、T08、T09、T11、T12、T13、T14、T19、T20 |
| [`24-httproute-host.yaml`](../tests/e2e/gateway/manifests/24-httproute-host.yaml) | T10 |
| [`25-tcproute.yaml`](../tests/e2e/gateway/manifests/25-tcproute.yaml) | T21、T22、T23 |
| [`26-grpcroute.yaml`](../tests/e2e/gateway/manifests/26-grpcroute.yaml) | T24 |
| [`32-backendtrafficpolicy-timeout.yaml`](../tests/e2e/gateway/manifests/32-backendtrafficpolicy-timeout.yaml) | T32 |
| [`41-dynamic-resolver.yaml`](../tests/e2e/gateway/manifests/41-dynamic-resolver.yaml) | T41、T82 |
| [`53-proxy-protocol.yaml`](../tests/e2e/gateway/manifests/53-proxy-protocol.yaml) | T53 |
| [`61-rewrite-path.yaml`](../tests/e2e/gateway/manifests/61-rewrite-path.yaml) | T61 |
| [`62-strip-prefix.yaml`](../tests/e2e/gateway/manifests/62-strip-prefix.yaml) | T62 |
| [`63-prefix-path.yaml`](../tests/e2e/gateway/manifests/63-prefix-path.yaml) | T63 |
| [`64-set-path.yaml`](../tests/e2e/gateway/manifests/64-set-path.yaml) | T64 |
| [`65-strip-context-path.yaml`](../tests/e2e/gateway/manifests/65-strip-context-path.yaml) | T65 |
| [`66-envoy-patch-policy.yaml`](../tests/e2e/gateway/manifests/66-envoy-patch-policy.yaml) | T66 |
| [`73-client-traffic-policy-proxy-protocol.yaml`](../tests/e2e/gateway/manifests/73-client-traffic-policy-proxy-protocol.yaml) | T73 |
| [`74-client-traffic-policy-headers.yaml`](../tests/e2e/gateway/manifests/74-client-traffic-policy-headers.yaml) | T74 |
| [`97-envoyproxy-merge-gateways.yaml`](../tests/e2e/gateway/manifests/97-envoyproxy-merge-gateways.yaml) | T97 |
| [`98-envoyproxy-merge-backends.yaml`](../tests/e2e/gateway/manifests/98-envoyproxy-merge-backends.yaml) | T98 |
| [`106-httproute-timeouts.yaml`](../tests/e2e/gateway/manifests/106-httproute-timeouts.yaml) | T106、T107、T108 |
| [`109-httproute-query-params.yaml`](../tests/e2e/gateway/manifests/109-httproute-query-params.yaml) | T109 |
| [`110-httproutefilter-cookie-match.yaml`](../tests/e2e/gateway/manifests/110-httproutefilter-cookie-match.yaml) | T110 |
| [`111-udproute.yaml`](../tests/e2e/gateway/manifests/111-udproute.yaml) | T111 |

---

## 路由拓扑

Gateway 上挂了七个 listener，每条路由用 `sectionName` **显式**指定自己服务
哪个 listener：

| listener | 协议/端口 | 路由 | 后端 |
|---|---|---|---|
| `http` | HTTP 80 | HTTPRoute eg-poc / eg-poc-host | echo-v1 / echo-v2 / echo-hdr |
| `https` | HTTPS 443（TLS 终止） | 同上 | 同上 |
| `tcp` | TCP 8443 | TCPRoute eg-poc-tcp | echo-tcp（2 副本） |
| `grpc` | HTTP 8081 | GRPCRoute eg-poc-grpc | echo-grpc-v1 / v2 |
| `tls-passthrough` | TLS 8444（透传） | TLSRoute eg-poc-tls | echo-tls |
| `mtls-client` | HTTPS 8445（TLS 终止 + 要客户端证书） | HTTPRoute eg-poc-client-cert | echo-v1 |
| `patch` | HTTP 8082 | HTTPRoute eg-poc-patch | echo-v1（专供 T66 的 xDS 补丁） |

这张表是**主** Gateway（`eg-poc`）的 listener。有些用例得另开一个 Gateway（各有
各的代理集群）：认 PROXY 头的 listener 吃不下普通 HTTP（T73），合网关/合后端
要按**类**来分（T97、T98），UDP 的代理跟 HTTP 的根本不是一回事（T111）。

**`sectionName` 不能省**：`parentRefs` 不带它的路由会挂到 Gateway 上所有
允许该 kind 的 listener——HTTP listener 默认允许 GRPCRoute，于是 gRPC 的
兜底规则会连 HTTP 请求一起接走（表现为 415）。

`tests/e2e/gateway/manifests/23-httproute.yaml` 里每条 rule 对应一个能力点：

```
/v1/*     PathPrefix      → echo-v1
/v2/*     PathPrefix      → echo-v2
/split/*  weighted 1:1    → echo-v1 / echo-v2
/hdr/*    header match    → echo-v2（带 x-route: v2）否则 echo-v1
/rewrite  URLRewrite      → echo-hdr，路径改写为 /v1
/old      RequestRedirect → 301 → /v1
```

**刻意没有兜底 `/` 规则**，这样"无匹配 → 404"才能成为一条真实断言。

## 路径改写：Spring Cloud Gateway 的五个路径过滤器

Spring Cloud Gateway 内置了五个路径过滤器，用来应付不同复杂度的路径处理
需求：**RewritePath**、**StripPrefix**、**PrefixPath**、**SetPath**、
**StripContextPath**。Envoy Gateway 这边有两套机制覆盖同一片需求。

| SCG 过滤器 | SCG 写法 | Envoy Gateway 对应物 | 用例 |
|---|---|---|---|
| RewritePath | `RewritePath=/api/(?<rest>.*), /v2/${rest}` | `HTTPRouteFilter` 的 `urlRewrite.path`（`ReplaceRegexMatch`） | T61 |
| StripPrefix | `StripPrefix=1` | 标准 `URLRewrite` 的 `ReplacePrefixMatch` | T62 |
| PrefixPath | `PrefixPath=/api` | `ReplacePrefixMatch` 换前缀 / 正则改写在整条路径前面加 | T63 |
| SetPath | `SetPath=/fixed/path` | 标准 `URLRewrite` 的 `ReplaceFullPath` | T64 |
| StripContextPath | `StripContextPath` | `HTTPRouteFilter` 的 `ReplaceRegexMatch`（按位置砍掉第一段） | T65 |

分界线在**标准 API 够不够用**：

- 标准 Gateway API 的 `URLRewrite` 只有两种改写：整条路径换掉
  （`ReplaceFullPath`）、把匹配到的前缀换成另一个（`ReplacePrefixMatch`）。
  前缀是固定的活儿它都能干。
- 凡是"得先看看路径长什么样才能决定"的活儿——正则替换、砍掉不知道名字的
  第几段、在整条路径前面加东西——标准 API 表达不了，要用 Envoy Gateway 自
  己的 `HTTPRouteFilter`（`urlRewrite.path.type: ReplaceRegexMatch`，RE2 正
  则 + 捕获组替换）。SCG 的 `RewritePath` 正好对得上这个。

T62/T63 里两种机制都露了面：剥一段前缀标准 API 就够，剥两段得上正则。

两个坑：

- `ReplacePrefixMatch` 换成 `/` 时，Envoy 那边是**字符串替换**匹配到的前缀，
  网关得为"带斜杠的前缀"和"不带的"各生成一条路由。官方 conformance 用例
  （`/strip-prefix/three` → `/three`）钉的就是这个行为，Envoy Gateway 必
  须过它。
- `StripContextPath` 砍掉的是**第一段**，路由并不知道它叫什么名字。T65 的
  路由因此是条兜底路由，但**只挂在 `ctx.example.com` 这一个 hostname 上**
  —— 否则它会把主路由"无匹配 → 404"那条断言一起吞掉。

五条用例都打到 `echo-hdr`：它把收到的 path 原样反射出来，断言读到的就是
**改写之后**的路径。T61 顺带证明查询串不受改写影响（`?page=2` 原样到后端）。

## L4：TCPRoute

HTTP 之外还验证了一条 TCP 路径，用来确认 Envoy 的 L4 代理能力：

```
Gateway listener tcp :8443 (protocol: TCP)  →  TCPRoute eg-poc-tcp  →  echo-tcp (2 副本)
```

后端用 `alpine/socat` 的 `SYSTEM:echo $POD_NAME; cat`——每个连接先回一行
Pod 名，再把收到的字节原样吐回来。于是：

- **T21**：负载经过 Envoy 后字节不变（回显），且响应第一行指明是哪个副本
- **T22**：查 Envoy admin 的 `/clusters?format=json`，TCPRoute 对应的 L4
  cluster 必须列出**两个** endpoint——这才是"负载均衡已就位"的证据
  （cluster 名按 Envoy Gateway 的规则是 `<route kind>/<ns>/<name>/rule/<n>`）
- **T23**：集群外用 bash 的 `/dev/tcp` 直连节点主机端口，同样完成回环

TCP listener 选 8443 而不是 9000，是因为 k3s ServiceLB 默认的端口范围是
`80-443`：落在范围内才能像 HTTP 那样从集群外访问。

## 下游 PROXY 协议与请求头处理

`ClientTrafficPolicy` 管的是"连接进来之后、路由之前"这一段。POC 里补了两个方向。

**T73 下游 PROXY 协议**。T53 测的是**上游**方向（网关 → 后端，网关*写* PROXY
头）；这次是**下游**（客户端 → 网关，网关*读*）。四层负载均衡器把真实客户端
地址写进 PROXY 头，Envoy 从里面取出客户端地址放进 `X-Forwarded-For`：

```
Gateway eg-poc-proxydown     :8080  →  ClientTrafficPolicy.proxyProtocol.optional: false
Gateway eg-poc-proxydown-opt :8083  →  ClientTrafficPolicy.proxyProtocol.optional: true
```

断言：带 PROXY 头的请求照常 200，而且后端看到的 `xff=` 是 PROXY 头里那个地址
（192.0.2.10），不是发请求那个 Pod 的地址；不带 PROXY 头的请求在 `optional:
false` 那个 listener 上被掐掉（连接直接被关掉，客户端拿到的是空回复），在
`optional: true` 那个上照常 200。

这类 listener 必须单开一个 Gateway —— 一旦 listener 认 PROXY 头，普通 HTTP
请求就不再是 HTTP 请求了。三个新 Gateway 都带自己的 EnvoyProxy（1 副本、
ClusterIP Service），跟别的用例完全隔开。

**T74 请求头处理**。`ClientTrafficPolicy.spec.headers` 整组配置，每一项都跟
"没配的 listener"对照：

| 设置 | 默认 | 配了之后 |
|---|---|---|
| `withUnderscoresAction` | 拒绝（400） | `Allow`：头名带下划线的请求放行，头照常到后端 |
| `requestID` | 不配：客户端的 `X-Request-ID` 原样到后端 | `Generate`：换成网关自己的 UUID；`Preserve` 跟不配一样，客户端的 id 留着 |
| `enableEnvoyHeaders` | 关：Envoy 自己的 `x-envoy-*` 头一律不发 | 开：响应里带上 `x-envoy-upstream-service-time` |
| `host.stripTrailingHostDot` | 关：`example.com.` 匹配不到 `example.com` 那条路由（404） | 开：末尾的点是 DNS 根的残留，去掉 |
| `maxRequestHeaderLimit` | 60 KiB | 1 KiB：超了回 **431**（不是 400，也不是 413） |

两个坑：

- **默认值得自己确认**。"下划线头默认拒绝"是 Envoy 的默认值
  （`with_underscores_action`），EG 只是没改它 —— 所以断言里专门跟没配的
  listener 对照了一次，不然"放行了"可能只是因为默认值本来就是放行。
  `requestID` 更明显：CRD 的注释写着"不配就是 `Generate`"（客户端的
  `X-Request-ID` 会被换掉），但 v1.10.1 实测**不配就是原样透传** —— 只有
  显式写 `Generate` 才会换成网关自己的 UUID。
- **nginx 自己也会丢下划线头**。`underscores_in_headers` 默认是 off，头就算
  过了 Envoy 也到不了后端 —— 回显后端里得先把它打开（`10-backends.yaml`）。

## 标准 API 的缺口：超时、查询参数、cookie 匹配和 UDP

这一批（T106–T111）是标准 Gateway API 里这个 POC 之前没覆盖到的六处。

**`timeouts.request` 是"整个请求"的超时**（T106）。用户手册的
[HTTP Timeouts](https://gateway.envoyproxy.io/docs/tasks/traffic/http-timeouts/)
写得很清楚：`request` 是"网关应答一个 HTTP 请求的最长时间"，`backendRequest`
是"网关到后端的**一次**请求的时限"，而且 **`request` 必须 ≥ `backendRequest`**。
Envoy 自己的默认是 15 秒。

用例的后端是慢的那个（要 5 秒）：路由限 2 秒 → 网关 2 秒后自己回 **504**
（响应体是 `upstream request timeout`）。同一条路由的第二条规则把超时写成
`"0s"` —— 那是**把超时关掉**，不是"立刻超时"：请求一路等到后端答完（200，
用了 5 秒）。config_dump 里写的就是 `timeout: 0s`：Envoy 收到一个零秒的路由
超时，意思是"这一条没有超时"。

**`timeouts.backendRequest` 看有没有重试**（T107）。GEP-1742 那个字段，同一个
名字两种意思：

| 规则 | 字段落到哪 | 请求为什么 504 | 动的计数器 |
|------|------------|----------------|------------|
| 没有 `retry` | 路由的 `timeout` | 整个请求超时 | `upstream_rq_timeout` |
| 有 `retry` | 重试策略的 `per_try_timeout` | **单次尝试**超时 | `upstream_rq_per_try_timeout` |

config_dump 里也是这两个地方：第一条规则 `timeout: 2s`、没有重试策略；第二条
规则**没有** `timeout`，只有 `retry_policy.per_try_timeout: 2s`。

**一次尝试超时了不会自动重试**。Envoy 只有在重试策略里写了 `5xx` 或者
`gateway-error` 的时候才会重试一次超时的尝试（源码 `retry_state_impl.cc` 里
`shouldHedgeRetryPerTryTimeout` 上面那段注释写着这件事）；默认触发条件里的
`retriable-status-codes` 管的是**状态码** —— 超时没有状态码，所以不重试。
用例里那条路由写了 `attempts: 2` 和 `codes: [504]`，实测只有一次尝试
（`upstream_rq_retry` 不动）。

**标准 API 的超时压过策略的超时**（T108）。`timeouts.request` 和
`BackendTrafficPolicy.spec.timeout.http.requestTimeout` 抢的是同一个 Envoy
设置，Envoy Gateway 定的规矩是**标准 API 的赢**。所以路由写 2 秒、策略写
30 秒的时候，请求 2 秒后就 504；路由自己不写的时候策略的 30 秒生效（后端
5 秒就答完了，200）。config_dump 里是 `timeout: 2s` 和 `timeout: 30s`。

**按查询参数选路**（T109）。`matches[].queryParams` 落到 Envoy 的
`match.query_parameters`（名字加一个精确匹配）。路由有两条规则、路径一样：
第一条要 `team=blue`，第二条是兜底。Envoy Gateway 排规则的时候**匹配条件多
的排前面**（路径类型 → 路径长度 → 头 → cookie → 查询参数），所以
`?team=blue` 走第一条（backend-v1），别的走第二条（backend-v2）。

**过滤器只对带某个 cookie 的请求生效**（T110）。`HTTPRouteFilter.spec.matches`
是 Envoy Gateway 自己的扩展，给过滤器挂一个条件。这个条件**只能匹配
cookie** —— 字段类型里就只有 `cookies` 一项（`Exact` 或者
`RegularExpression`，默认 `Exact`）。带 `Cookie: session=v1` 的请求被过滤器
接管（418，body 是过滤器自己的），别的请求走兜底规则（backend-v2）。
Envoy 那边是 `match.cookies`。

**UDP 路由**（T111）。标准 API 的第四种路由类型，用户手册的
[UDP Routing](https://gateway.envoyproxy.io/docs/tasks/traffic/udp-routing/)
有专门的章节：Gateway 要有一个 `protocol: UDP` 的 listener，路由的类型写成
`UDPRoute`。UDP 的代理**不是** HTTP 代理：数据报进来、按会话记着、原样发
出去，所以用例用 socat 发一个数据报，后端再把它原样写回来 —— 回来的就是发
过去的那串字节。

三点要注意：

- **UDP 代理不透明**。手册上写着"UDPRoute 让 Envoy Gateway 在 UDP 客户端和
  服务端之间做一个**非透明**代理"：后端看到的是**网关**的源 IP 和端口，不是
  客户端的。
- **手册里的例子写的是 `v1alpha2`**，CRD 里存的是 `v1`（experimental 通道
  同时提供两个版本），清单里直接写 `v1` 就行。
- UDP 的 Service 端口是 **`protocol: UDP`** —— Envoy Gateway 自己会建好，
  不用手写。

用例里的 UDP 客户端是 `poc-tcp-client`（只有它装了 socat），网关的 Service
是 ClusterIP 的 —— 客户端在集群里，不需要 LoadBalancer。
