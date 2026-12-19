# 请求：客户端侧与后端侧的旋钮

[← README](../README.md) · [文档索引](README.md)

这一页讲的用例，以及每个用例的对象由哪个清单文件部署（全量对照见 [manifests.md](manifests.md)）：

| 清单 | 用例 |
|---|---|
| [`26-grpcroute.yaml`](../tests/e2e/gateway/manifests/26-grpcroute.yaml) | T24 |
| [`30-httproutefilter-direct-response.yaml`](../tests/e2e/gateway/manifests/30-httproutefilter-direct-response.yaml) | T30 |
| [`31-httproute-response-headers.yaml`](../tests/e2e/gateway/manifests/31-httproute-response-headers.yaml) | T31 |
| [`39-response-override.yaml`](../tests/e2e/gateway/manifests/39-response-override.yaml) | T39 |
| [`51-client-traffic-policy.yaml`](../tests/e2e/gateway/manifests/51-client-traffic-policy.yaml) | T52 |
| [`54-grpc-json-transcoder.yaml`](../tests/e2e/gateway/manifests/54-grpc-json-transcoder.yaml) | T54 |
| [`55-credential-injection.yaml`](../tests/e2e/gateway/manifests/55-credential-injection.yaml) | T55 |
| [`83-client-traffic-policy-timeout.yaml`](../tests/e2e/gateway/manifests/83-client-traffic-policy-timeout.yaml) | T83 |
| [`84-client-traffic-policy-connection-limit.yaml`](../tests/e2e/gateway/manifests/84-client-traffic-policy-connection-limit.yaml) | T84 |
| [`85-client-traffic-policy-merge-slashes.yaml`](../tests/e2e/gateway/manifests/85-client-traffic-policy-merge-slashes.yaml) | T85 |
| [`86-client-traffic-policy-scheme.yaml`](../tests/e2e/gateway/manifests/86-client-traffic-policy-scheme.yaml) | T86 |
| [`87-client-traffic-policy-xfcc.yaml`](../tests/e2e/gateway/manifests/87-client-traffic-policy-xfcc.yaml) | T87 |
| [`88-backendtrafficpolicy-routing-type.yaml`](../tests/e2e/gateway/manifests/88-backendtrafficpolicy-routing-type.yaml) | T88 |
| [`89-backendtrafficpolicy-use-client-protocol.yaml`](../tests/e2e/gateway/manifests/89-backendtrafficpolicy-use-client-protocol.yaml) | T89 |
| [`90-backendtrafficpolicy-preconnect.yaml`](../tests/e2e/gateway/manifests/90-backendtrafficpolicy-preconnect.yaml) | T90 |
| [`91-backendtrafficpolicy-admission-control.yaml`](../tests/e2e/gateway/manifests/91-backendtrafficpolicy-admission-control.yaml) | T91 |
| [`92-httproutefilter-rewrite-hostname.yaml`](../tests/e2e/gateway/manifests/92-httproutefilter-rewrite-hostname.yaml) | T92 |
| [`93-httproutefilter-backend-priority.yaml`](../tests/e2e/gateway/manifests/93-httproutefilter-backend-priority.yaml) | T93 |
| [`94-envoyextensionpolicy-lua-filter-context.yaml`](../tests/e2e/gateway/manifests/94-envoyextensionpolicy-lua-filter-context.yaml) | T94 |
| [`95-envoyextensionpolicy-extproc-shadow.yaml`](../tests/e2e/gateway/manifests/95-envoyextensionpolicy-extproc-shadow.yaml) | T95 |
| [`104-backend-app-protocols.yaml`](../tests/e2e/gateway/manifests/104-backend-app-protocols.yaml) | T104 |
| [`119-backendtrafficpolicy-upstream-params.yaml`](../tests/e2e/gateway/manifests/119-backendtrafficpolicy-upstream-params.yaml) | T119 |
| [`120-clienttrafficpolicy-header-mutations.yaml`](../tests/e2e/gateway/manifests/120-clienttrafficpolicy-header-mutations.yaml) | T120 |

---

## 客户端侧的超时、连接上限、斜杠与 scheme

`ClientTrafficPolicy` 里还有一组设置是"网关跟客户端之间"的：请求要多久收齐、
连接能开多少、路径怎么归一化、`:scheme` 算什么、客户端证书怎么带下去。
这一组（T83–T87）每个用例都自带一个 Gateway —— 一个 Gateway 只挂得下一份
`ClientTrafficPolicy`，而这些设置都属于 listener。

| 用例 | 设置 | Gateway | 端口 |
|---|---|---|---|
| T83 | `timeout.http` | `eg-poc-ctimeout` | 8091 |
| T84 | `connection.connectionLimit` | `eg-poc-connlimit` | 8092 |
| T85 | `path.disableMergeSlashes` | `eg-poc-mergeslashes` | 8093 |
| T86 | `scheme` | `eg-poc-scheme`（两个 listener） | 8094 / 8095 |
| T87 | `headers.xForwardedClientCert` | `eg-poc-xfcc`（两个 listener） | 8096 / 8097 |

**T83 客户端侧的两个计时器**。`spec.timeout.http` 里这两个时限很容易混：

| 设置 | Envoy 的设置 | 什么时候算完 | 计数器 |
|---|---|---|---|
| `requestHeadersReceivedTimeout` | `request_headers_timeout` | 请求头的最后一个字节到达 | `downstream_rq_header_timeout` |
| `requestReceivedTimeout` | `request_timeout` | 整个请求（头 + body）收齐 | `downstream_rq_timeout` |

请求头收齐的那一刻，**请求头的计时器就解除武装了**（Envoy 在 `decodeHeaders()`
里把它 `disableTimer()` 掉）。所以"只发了一半的请求头"只会打在第一个计时器上，
"头齐了但 body 没发完"只会打在第二个上。两个计时器各由各的计数器作证，而且
还要断言**另一个没动** —— 只看到一个 408，说明不了是哪个计时器干的。

取计数器的时候得**点名 listener**：每个连接管理器有自己的一套计数器
（`http.<协议>-<端口>.<计数器>`），而 admin、readiness、stats 这些 listener
也各有一套 —— 不点名的话，第一个匹配上的往往是 **admin listener** 的那个，
它永远是 0，"动了"和"没动"读出来一模一样。

请求没收齐时网关回的是 **408**，不是 504：Envoy 走的是
`maybeRequestTimeoutCode()`，请求没收完就是 408，收完了还在等上游才是 504。

这两个计时器都是"客户端不发东西就等着"的，所以用例得用**裸 socket**分两次
写请求（`socat`）：curl 一次就把请求写完了，什么都证明不了。

还有一处容易写废：**后端必须比计时器慢**。后端要是立刻就答了，它的 200 会先
到，"没写完的请求"根本等不到网关的 408 —— 用例看着像过了，其实什么都没证明。
所以这个用例的后端用的是 conformance 的 echo 镜像（它认 `?delay=<时长>` 这个
查询参数）：慢的那条请求带 `?delay=30s`，后端三十秒才答，网关十秒就自己断了 ——
早二十秒。断开的那个时刻也一起断言了（十秒上下，不是两秒、更不是三十秒）。

**T84 连接数上限**。`connection.connectionLimit.value` 是 listener 同时接的
连接数，超出的那条**建连之后就被关掉** —— 客户端连回应都收不到（`EOF`），
因为 Envoy 是在 `onNewConnection()` 里数的，还没轮到请求。

数的是**连接**，不是请求：两条 keep-alive 连接（请求发完但不关）一直占着位置，
第三条就进不来了。所以用例把两条连接按住不放，第三条只断言"没有响应"和 Envoy
自己的 `limited_connections` 计数器涨了 —— 顺便还断言那两条**拿到了 200**
（上限之内是要正常服务的）。

两个坑：这个上限是**每个 Envoy 实例各算各的**（手册里明说了），所以这个
Gateway 的代理池是 1 副本；同一个 Gateway 上的多个 HTTP listener 则是
**共用**一个计数器。

**T85 相邻斜杠**。默认 Envoy 合并相邻斜杠（`/headers//x` → `/headers/x`），
而且合并发生在**路由匹配之前** —— 路由和后端看到的都是合并后的路径。
`path.disableMergeSlashes: true` 之后原样送到后端。对照组用的是主 Gateway：
同一个 `/headers` 路由、同一个回显后端，唯一的差别就是策略。

（T52 已经说过默认会合并 —— T85 补的是**把这个开关关掉**之后的样子，
所以两条用例里"默认"那一半是故意重复的：没有它就看不出差别。）

**T86 `:scheme`**。`spec.scheme` 只有两个值：`Preserve`（默认，客户端是什么
就是什么）和 `MatchBackend`（改成**上游连接用的传输协议** —— 后端走 TLS 就是
`https`）。

坑在于这个差别**在链路上看不见**：上游是 HTTP/1.1，没有伪头，`:scheme` 根本
不会发出去；`x-forwarded-proto` 也不会跟着变（那是 `scheme_to_overwrite` 的事）。
能看见它的地方是**代理自己的访问日志**：`%REQ(:SCHEME)%`。Envoy 的路由器是
**就地改**下游那张 header map（`setUpstreamScheme()`），访问日志读的就是它，
所以日志里的 scheme 是改过之后的值。

一个 Gateway 两个 listener、两份按 `sectionName` 挂上去的策略（`Preserve` /
`MatchBackend`），两个 listener 指向**同一个**走 TLS 的后端 —— 两条请求之间
只差策略这一个变量。

**T87 客户端证书往下带**。`headers.xForwardedClientCert` 把客户端证书的信息
放进 `x-forwarded-client-cert` 头带给后端。`mode: SanitizeSet` 的意思是"把
客户端自己发的这个头换成网关看到的证书信息"，`certDetailsToAdd` 说清楚带哪
几段（这里是 `Subject` 和 `Issuer`）。

头的**格式**是 Envoy 的文本格式（`Hash=...;Subject="CN=poc-client";Issuer="CN=poc-mtls-ca"`），
不是 JSON 格式 —— Envoy 的 JSON 格式不是默认的，而这份 CRD 也没有开关能换。
另外 `Hash` 总是带着的，`By` 那一段是**网关自己**证书上的 SAN：本 POC 的证书
没有 URI SAN，所以这一段是空的。

同一个 Gateway 的两个 listener：一个是 mTLS（客户端得交证书，8097 端口），
一个是普通 HTTP（没有证书）—— 同一份策略，没有证书的那个 listener 这个头
就是空的（Envoy 在连接不是 mTLS 时直接把头删掉）。

## 后端侧的路由方式、协议、预连接与准入控制

`BackendTrafficPolicy` 里还有四个设置是"网关跟后端之间"的：往哪个地址发、
用哪个 HTTP 版本、要不要提前把连接建好、后端开始报错时要不要自己拒。
这一组（T88–T91）每个用例都自带一个 Gateway —— 这四个设置都作用在
**cluster** 上（准入控制是网关这一侧的 HTTP 过滤器），一个 Gateway 只挂得下一份策略。

| 用例 | 设置 | Gateway | 端口 |
|---|---|---|---|
| T88 | `routingType` | `eg-poc-routing` | 8098 |
| T89 | `useClientProtocol` | `eg-poc-clientproto` | 8099 |
| T90 | `connection.preconnect` | `eg-poc-preconnect` | 8100 |
| T91 | `admissionControl` | `eg-poc-admission` | 8101 |

**T88 路由方式**。`spec.routingType` 有两个值：`Endpoint`（默认）和 `Service`。
前者 Envoy 自己把 Service 解析成 Pod，在 Pod 之间做负载均衡；后者 Envoy 连的是
**ClusterIP**，挑哪个 Pod 由 kube-proxy 决定。

默认值的来处值得说一句：CRD 里没写默认值，默认值在 **EnvoyProxy 层面**
（`EnvoyProxy.spec.routingType`，默认 `Endpoint`），而 `BackendTrafficPolicy`
上的这个字段是**覆盖**它。所以这个用例把两个值都**显式写出来**，比的是两份
明确的设置，而不是"默认 vs 明确"。

地址在代理的**访问日志**里：`upstream_host` 就是 Envoy 这次连的地址。
用例不靠网段区分（k3s 里 ClusterIP 是 `10.43.x.x`、Pod IP 是 `10.42.x.x`），
而是拿 `kubectl` 查出来的 ClusterIP 和 Pod IP 逐字比对。

**T89 上游协议**。默认往上游用哪个 HTTP 版本，是 backendRef 说了算：Service
端口上的 `appProtocol: kubernetes.io/h2c` 就是告诉 Envoy Gateway "这个后端说
h2c"。`useClientProtocol: true` 反过来：**跟着客户端**说。

后端用的是 conformance 的 echo 镜像：它在 3000 端口说 HTTP/1.1，在 **3001 端口
说 h2c**，而且 h2c 那个端口遇到不是 h2c 的请求会回一句
`400 Expected h2c request` —— 于是两条路由的差别一眼看得出来：没策略的那条
后端回 200（响应体里写着它看到的是 `HTTP/2.0`），有策略的那条后端回 400。

方向要注意：这里的客户端是**普通 curl**（HTTP/1.1）。客户端要是说 h2，
上下游就都是 h2，两条路由看不出差别了。

**T90 预连接**。`connection.preconnect.perEndpointPercent` 说"每条在途的流，
在每个 endpoint 上留几条连接等着"。`100` 是"不预连接"（默认值），`300` 就是
每条流对应三条连接：一条在用，两条等着。Envoy 自己的说法是"比例 2 的话，一条
进来的 HTTP/1.1 流会建两条连接：一条给它自己，一条给 presumed follow-up"。

两处容易写废：

- **比例是按在途的流算的**。请求答完了流就没了，比例回到 0，多出来的连接被
  回收。所以计数器得**在请求还在飞的时候**读 —— 这个用例的后端故意慢
  （`?delay=8s`），用例在请求进行当中就去读计数器。
- **连接池是每个工作线程一个**。默认的工作线程数是 CPU 数，同一条策略在不同
  机器上开的连接数就不一样。所以这个 Gateway 的代理池是 1 副本、1 工作线程
  （`concurrency: 1`）。

对照组的路由（没有策略的那条）只有一条连接 —— 这正是两条路由唯一的差别。

**T91 准入控制**。过滤器看的是**滑动窗口**里的成功率：低于 `minSuccessRate`
就开始按概率拒（503），概率上限是 `maxRejectionPercent`。Envoy 的公式：

```
P(拒绝) = ((n_total - s) / (n_total + 1)) ^ (1 / aggression)
```

`s = n_success / threshold`，`n_total` 是窗口里的请求数。全都失败时 `s = 0`，
概率就是 `n_total / (n_total + 1)`：第一次失败之后是 50%，九次之后是 90%。

难的是**怎么证明这个 503 是网关自己写的**：后端也在返 503。所以这个用例的后端
给自己的答复做了个记号（响应体 `backend-5xx`），网关自己拒的那些答复里没有
这个记号 —— 两类 503 就分开了。再加上过滤器自己的计数器
`admission_control.rq_rejected` 作证。

这个过滤器的计数器**前缀跟别的过滤器不一样**：Envoy Gateway 给它的是**策略所在
cluster 的名字**（`cluster.httproute/<ns>/<route>/rule/<i>.admission_control.*`），
而不是别的过滤器用的 listener 名（`http.<listener>.`）—— 按 listener 的名字去找
这个计数器，永远是 0。

还有一处：**成功率和失败是按工作线程分别算的**。线程越多，每个线程的历史越
浅，拒绝来得越慢。所以这个 Gateway 也是 1 工作线程。

## 改 Host、按优先级转移、参数化的脚本、影子模式

`HTTPRouteFilter` 和 `EnvoyExtensionPolicy` 这两个 CRD 还剩几块没碰过的地方：
一个能把 Host 改掉的过滤器（nginx 的 `proxy_set_header Host ...`）、一个按优先级
做故障转移的过滤器、给 Lua 脚本传参数的 filter context，还有外部处理器的影子
模式。这一组（T92–T95）四个用例都挂在主网关上。

**T92 改写 Host**。`urlRewrite.hostname` 有三种算法，`Header` 和 `PathRegex` 各
用一个用例：

| 类型 | 怎么算 | 用例里的请求 | 后端看到的 Host |
|---|---|---|---|
| `Header` | 取某个请求头的值 | `x-poc-host: rewritten.example.com` | `rewritten.example.com` |
| `PathRegex` | 用正则匹配请求路径，把匹配到的部分换成替换串（`\1` 是第一个捕获组） | `/tenant/acme/api` | `acme.example.internal` |

第三种 `Backend`（"用后端的名字"）没有用例：默认的路由方式是 Endpoint，上游只有
Pod 地址、没有 DNS 名，这个类型算出来的就是 endpoint 的地址 —— 那是寻址的事实，
不是改写的性质。

原始 Host 默认追加到 `X-Forwarded-Host`（`appendXForwardedHost`，默认 true），所以
后端仍然知道客户端要的是什么；设成 false 之后那个头根本不发出去。用例因此断言
的是**两件事**：Host 确实改了，而原始 Host 要么在 `X-Forwarded-Host` 里，要么
哪儿都没有。

跟 T24 区分清楚：那是拿 Host **匹配**路由（Host 决定走哪条规则），这是把 Host
**改掉**（规则决定往上游发什么）。

**T93 优先级**。`backendPriority` 挂在 **backendRef** 的 filters 上（挂在 rule 的
filters 上会被 Envoy Gateway 拒掉：一条 rule 的过滤器对每个 backendRef 都一样，
统一的优先级说明不了任何事）。0 是最高优先级，Envoy 往**数字最小的**那个发，
只有它的健康度掉了才轮到下一个。

优先级本身**不挪流量** —— 只有高优先级的后端不健康时它才有用。所以这条路由挂了
主动健康检查，探的是一个 primary 答 503 的路径；对照那条路由同样的两个后端、
同样的优先级，但没有健康检查，于是流量一直走优先级 0 那个。两个后端答的不一样
（一个是 conformance 的 echo，答复里有 Pod 名；一个是固定文本的 http-echo），
所以"现在是谁在服务"一眼看得出来。

前提是**两个后端在同一个 cluster 里**：Envoy 只在**一个 cluster 的各个优先级**
之间做故障转移。Envoy Gateway 把一条规则的每个 backendRef 放进同一个 cluster
的一个 locality，优先级就写在这个 locality 上；要是它们被分到了不同的 cluster，
优先级就白设了 —— 路由上会多一条 `BackendPriorityIneffective` 的条件。用例先查
那条条件，免得把"没生效"读成"没配对"。

**T94 filter context**。控制面把 `filterContext` 里那段 JSON 塞进路由的
`LuaPerRoute.filter_context`，脚本用
`request_handle:filterContext():get("greeting")` 取值。注意 filter context 是个
**包装对象**，不是普通的 Lua 表：用下标取值（`ctx["greeting"]`）拿到的是 nil，
得用 `get()`，遍历用 `pairs()`。请求和响应两个方向读到的是同一份。

脚本写成"取不到就自己答 500"的样子 —— 接线错了的时候要吵，不能安静地什么也不做。

**T95 影子模式**。`shadowMode` 对应 Envoy 的 `observability_mode`：请求和响应照样
发给处理器，但它的答复一律不采纳（"发完就走"）。于是处理器加的请求头后端看不到，
它加的响应头客户端也看不到。

同一个处理器、同样的策略，只有这一个 flag 不同 —— 这正是"处理器的答复没生效"和
"处理器压根没跑"能分开的原因：处理器自己的日志里有那条影子路由的记录（它的
响应阶段日志带着路由名）。对照组那条没有影子模式的路由则照常带着
`x-request-ext-processed`。

## 上游连接的四件事：协议不归策略管，压缩阈值归 listener 管

`BackendTrafficPolicy` 里有四块是关于**上游连接**的：`http1`、`http2`、`dns` 和
`compressor`。用例（T119）把它们拆开量 —— 一份策略只能挂一个目标，所以要量四件
事就得有四条路由，每条路由一条策略。

**协议不归策略管：后端说了算，策略只是"顺带"把设置带上了**。

`http1: {}` 挂在说 h2c 的后端上（Service 端口写 `appProtocol:
kubernetes.io/h2c`），上游**还是** HTTP/2：后端在答复里报 `HTTP/2.0`，cluster 里
的也还是 HTTP/2 的选项：

```json
"explicit_http_config": {"http2_protocol_options": {"initial_stream_window_size": 65536, "initial_connection_window_size": 1048576}}
```

对照组是同一个后端、**没有**策略的那条路由 —— 一样是 HTTP/2，所以"没变"是策略
没用，不是因为后端本来就这样。手册里 `http1` / `http2` 说的是"上游连接的设置"，
没说是"选协议"；选协议的是 `useClientProtocol`（T89）和 `appProtocols`（T104）。

反过来的方向：**块里同名协议**的设置是有效的。

- `http1: {enableTrailers: true}` 挂在说 HTTP/1.1 的后端上（`appProtocol:
  kubernetes.io/ws`）→ cluster 里是 `"http_protocol_options": {"enable_trailers":
  true}`，后端报 `HTTP/1.1`。
- `http2: {maxConcurrentStreams: 42}` 挂在 h2c 后端上 → `"max_concurrent_streams":
  42`。
- `http2: {maxConcurrentStreams: 7}` 挂在 HTTP/1.1 后端上 → **整块被丢掉**：
  cluster 里只剩 `"http_protocol_options": {}`，没有 `max_concurrent_streams`，
  后端报 `HTTP/1.1`。策略是 `Accepted=True`，**没有人报错**。

**dns 的三项都不是默认值，所以都量得出来**。

`dnsRefreshRate: 90s` / `respectDnsTtl: false` / `lookupFamily: IPv4AndIPv6` 写进
cluster 的 STRICT_DNS 集群是：

```json
{"dns_refresh_rate": "90s", "dns_lookup_family": "ALL"}
```

`respectDnsTtl: false` **不出现** —— false 是 protobuf 的默认值，Envoy Gateway
不写它。对照组（同一个 FQDN 后端、没有策略）是 `"dns_refresh_rate": "30s"`、
`"respect_dns_ttl": true`、`"dns_lookup_family": "V4_PREFERRED"` —— 三个默认值
都在。

顺带一提：`lookupFamily: IPv4Preferred` **量不出任何东西** —— 它就是 Envoy Gateway
的默认值（`V4_PREFERRED`）。要证明"这项设置到了数据面"，得挑一个**不是**默认值的
写。

**压缩器的阈值是整个 listener 的，不是路由的**。

这是四件事里唯一一件"文档没写、实测才知道"的。Envoy 的压缩过滤器是 HCM 上的**一个**
过滤器，整个 listener 共用；Envoy Gateway 把 `minContentLength` 写进了这个过滤器：

```json
"response_direction_config": {"common_config": {"min_content_length": 100}}
```

而**每条**带压缩策略的路由，per-route 配置是**空的**：

```json
"envoy.filters.http.compressor.gzip": {"overrides": {"response_direction_config": {}}}
```

阈值**不在路由里**，路由继承的是 listener 的那一份。手册
（[Response Compression](https://gateway.envoyproxy.io/v1.10/tasks/traffic/response-compression/)）
把 `minContentLength` 写成每份策略自己的设置（"Responses smaller than this
threshold will not be compressed"），没说它其实是 listener 的。

后果：一个 listener 上挂两份压缩策略、两个不同阈值（用例里是 60 和 100），**只能
活一个**。实测 listener 上活下来的是 100，于是：

| 答复大小 | `/u-compress`（策略说 60） | `/u-compress-big`（策略说 100） |
|---|---|---|
| 40 字节 | 不压缩 | 不压缩 |
| 80 字节 | **不压缩**（策略说该压缩） | 不压缩 |
| 150 字节 | 压缩 | 压缩 |

两条路由对同一个 80 字节的答复**行为一致** —— 谁的阈值输了，那条路由就当自己的
策略里没有阈值。哪一份赢取决于两个策略谁后写进去（用例里是后写的那个），API
服务器不会说，策略的 `Accepted` 也是 `True`。

对照组还说了另一件事：**没有压缩策略的路由永远不会被压缩**，答复多大都不会 ——
同样的 nginx 后端、同样的 150 字节答复，`/u-dns-plain` 没有 `content-encoding`，
而两条带压缩策略的路由有。

## 请求头的有序操作：一个头只能有一个动作，扁平的字段会被丢掉

v1.10 给 listener 的请求头设置加了一个**有序列表**：

```yaml
headers:
  earlyRequestHeaders:
    mutations:
      - write: {action: Set, header: {name: x-seq, value: A}}
      - write: {action: Add, header: {name: x-seq, value: B}}
      - remove: x-reset
      - write: {action: Set, header: {name: x-reset, value: C}}
      - removeOnMatch: {type: Prefix, value: x-drop}
  lateResponseHeaders:
    mutations:
      - write: {action: Set, header: {name: x-late, value: L}}
      - write: {action: Add, header: {name: x-late, value: M}}
```

用例（T120）量三件事：**顺序**、**列表和扁平字段的关系**、**请求头上限**。

**顺序是真的**。后端（一个 nginx，把请求头照抄回来）看到的是 `seq=A, B` ——
"先写 A 再追加 B"，两个值都在，顺序也对；`x-reset` 是"先删再写"，后端看到 `C`，
客户端发来的值没了；`removeOnMatch` 匹配的 `x-drop` 干脆不见了。响应那边一样：
客户端看到**两个** `x-late` 头，一个 `L` 一个 `M`。

**扁平的字段在列表之后，但碰了同一个头的那个动作会被丢掉。** API 文档
（[HeaderSettings](https://gateway.envoyproxy.io/v1.10/api/extension_types/)）
说 "Mutations are always applied FIRST, in list order. The Set, Add, AddIfAbsent,
Remove and RemoveOnMatch fields below are then applied after the mutations" ——
实测**不完全是**。清单里的策略同时写了扁平的 `add`：

- `add: {name: x-flat, value: F}` —— 列表没碰过 `x-flat` → 后端看到 `flat=F`，
  扁平的字段**有效**；
- `add: {name: x-seq, value: D}` —— 列表碰过 `x-seq` → 后端**没有**看到 `D`，
  config_dump 里也**没有**这一条。

config_dump 里那个 listener 的有序列表一共六条：

```
set:x-seq add:x-seq remove:x-reset set:x-reset match:x-drop add:x-flat
```

前五条是清单里的五条，第六条是扁平的 `x-flat`；扁平的 `x-seq` 不在里面。**一个
头只能有一个动作**，列表优先，扁平的字段让位 —— 而且**没有人报错**：策略的
`Accepted` 还是 `True`。（响应那边也一样：给 `x-late` 再加一个扁平的 `set`，那个
动作也没有落地。）

**请求头上限**。`maxRequestHeaderLimit: 1Ki` 落在 HCM 的
`max_request_headers_kb: 1`（默认 60 KiB）。超了是 **431**（不是 400，也不是
413）：一个 930 字节的头就被拒了，一个 920 字节的还在限额之内 —— 限额算的是
**整个请求头**，请求自己带的 host、user-agent 这些也要算进去。

**这些设置是 listener 的，不是路由的。** 请求头的操作落在 HCM 的
`early_header_mutation_extensions`（listener 级，路由之前），响应的落在
`envoy.filters.http.header_mutation` 这个过滤器的 `response_mutations` 里；路由
自己的 `request_headers_to_add` 和 `typed_per_filter_config` 都是空的。所以换一条
路由换不掉这些操作 —— 换 listener 才行。
