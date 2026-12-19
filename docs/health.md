# 健康检查：主动、被动与日志

[← README](../README.md) · [文档索引](README.md)

这一页讲的用例，以及每个用例的对象由哪个清单文件部署（全量对照见 [manifests.md](manifests.md)）：

| 清单 | 用例 |
|---|---|
| [`33-backendtrafficpolicy-retry.yaml`](../tests/e2e/gateway/manifests/33-backendtrafficpolicy-retry.yaml) | T33 |
| [`37-failover.yaml`](../tests/e2e/gateway/manifests/37-failover.yaml) | T37 |
| [`75-backendtrafficpolicy-passive-health-check.yaml`](../tests/e2e/gateway/manifests/75-backendtrafficpolicy-passive-health-check.yaml) | T75 |
| [`76-backendtrafficpolicy-circuit-breaker-thresholds.yaml`](../tests/e2e/gateway/manifests/76-backendtrafficpolicy-circuit-breaker-thresholds.yaml) | T76 |
| [`77-backendtrafficpolicy-retry-per-try.yaml`](../tests/e2e/gateway/manifests/77-backendtrafficpolicy-retry-per-try.yaml) | T77 |
| [`113-active-health-check.yaml`](../tests/e2e/gateway/manifests/113-active-health-check.yaml) | T113 |
| [`116-active-health-check-grpc.yaml`](../tests/e2e/gateway/manifests/116-active-health-check-grpc.yaml) | T116 |
| [`122-health-check-protocol-and-connection.yaml`](../tests/e2e/gateway/manifests/122-health-check-protocol-and-connection.yaml) | T122 |
| [`128-health-check-log.yaml`](../tests/e2e/gateway/manifests/128-health-check-log.yaml) | T128 |

---

## 主动健康检查：判据、阈值、超时、恢复、探针类型

`BackendTrafficPolicy.spec.healthCheck.active` 是网关主动去问后端"你好吗"。
用例（T113）把它拆成**五件事**去量：判据（什么样的答复算数）、阈值（几次不算数
的答复把主机踢出池子）、探针超时（探针等多久）、恢复（几次好好的答复让主机回
池）、探针类型（HTTP 还是 TCP）。

量的是**计数器**，不是流量。出池的主机照样接请求 —— 没有健康的主机可挑的时候
Envoy 会回退到它身上，所以"请求还是通了"说明不了健康检查发生过什么。

**判据：Envoy Gateway 默认只认 200**。策略里不写 `expectedStatuses`，写进
config_dump 的是：

```json
"expected_statuses": [{"start": 200, "end": 201}]
```

Envoy 自己默认认 200 到 399，Envoy Gateway 不一样。所以后端答一个 302（重定向，
对健康检查来说就是个失败）在 Envoy Gateway 下**是**失败。

**阈值：状态码不对，阈值就被忽略**。策略写的是 `unhealthyThreshold: 3`，主机却是
**第一次**失败就出池了 —— `health_check.failure` 涨 1，`membership_healthy` 变成 0。
Envoy 的手册说得很直白：答复的状态码不在 `expected_statuses` 里的时候，这个阈值
**不算**，主机**立刻**算不健康。

**探针超时：超时是失败，也是"没有答复"的失败**。后端答得慢（5 秒），探针只等
1 秒 —— `health_check.failure` 涨，`health_check.network_failure` **也**涨。
Envoy 没有单独的"超时"计数器：网络失败就是它。

**恢复：要连续的成功**。`healthyThreshold: 3` 就要**三次**连续的成功，主机才回
池。两次成功之后它还在池外。

**TCP 探针只看连接**。同样的后端、同样的 302、同样的 5 秒，TCP 探针
（`type: TCP`）一次都没失败过 —— 它只 connect 一下，连上了就算健康，一个字节都
不发。

**没走过流量的集群，探针按 60 秒一次**。Envoy 的 `no_traffic_interval` 默认是
60 秒：一个从来没走过流量的集群按这个节奏探，而不是策略里的 5 秒。所以用例先发
一点流量过去，再开始看计数器。

**后端自己换答案：用请求说，不用 exec**。后端是个 socat，答复是 shell 命令拼出来
的，那条命令读请求：请求里有 `/control/break` 就留下一个标记文件，之后所有答复
都是 302；`/control/slow` 让它答 5 秒；`/control/heal` 把标记拿走。主机还是那个
主机，地址没变，计数器也没清零 —— 换了主机的话，阈值就看不出来了。

**计数器的名字长得像，过滤器别停早**。两个集群的名字是
`httproute/eg-poc/eg-poc-active-health-check/rule/0` 和
`httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0` —— TCP 那个的中间多一个
`-tcp`。admin 接口的 `filter` 是**正则**，要匹配整个名字，所以过滤器停在
`/rule/0` 就**只找得到 HTTP 那个**集群的计数器，TCP 的一直是 0，看起来像"探针
根本没跑"。

## 第三种探针：GRPC 健康检查

主动健康检查有三种探针，HTTP 和 TCP 由 T113 量过了，这里是第三种：**GRPC**。
探针不说 HTTP，说的是 gRPC 的健康协议：`grpc.health.v1.Health/Check`，后端答
`SERVING` 或者 `NOT_SERVING`。

config_dump 里认得出来 —— 是 `grpc_health_check`，不是 `http_health_check`：

```json
{"timeout":"1s","interval":"5s","unhealthy_threshold":3,"healthy_threshold":3,
 "grpc_health_check":{}}
```

**后端：一个端口，两种协议**。用例的后端是 `tests/e2e/gateway/grpc-health-server/`
里的 Go 程序：一个端口上同时说 h2c 的 HTTP 和 gRPC 的健康服务，靠 **content-type**
分流（`application/grpc` 交给 gRPC 的 handler，别的交给普通的 HTTP handler）。
之所以要这样，是因为**探针和流量用的是同一个端口**：流量走 HTTP，探针走 gRPC。

**后端自己换答案：用请求说，不用 exec**。请求 `/control/break`，后端从此答
NOT_SERVING；请求 `/control/heal`，它又答 SERVING。主机还是那个主机，地址没变，
计数器也没清零 —— 换了主机的话，阈值就看不出来了。

**失败阈值不算，恢复阈值算**。这是 GRPC 探针最值得记下来的一条：

- 后端答一次 NOT_SERVING，主机**立刻**出池（`membership_healthy` 从 1 变成 0），
  策略写的 `unhealthyThreshold: 3` **没有**被数。实测：`health_check.failure` 涨 1，
  主机就出去了。
- 后端答回 SERVING，主机要**连续 3 次**成功才回池 —— `healthyThreshold: 3` **算数**。

和 HTTP 探针是一个脾气：T113 量出来的是"答复的状态码不在判据里，阈值就被忽略"，
这里换成"答复说 NOT_SERVING，阈值同样被忽略"。手册里那句话对两种探针都算数：
**没有 `retriableStatuses` 的时候，任何一次失败都让主机立刻算不健康**。

而且 GRPC 探针连补救的办法都没有：`retriableStatuses` 是 HTTP 探针的字段，GRPC
探针没有 —— 想让阈值开始数，GRPC 这条路上没有门。

**答了就算数，超时才算"没有答复"**。NOT_SERVING 是一个答复，不是一次断线：
`health_check.failure` 涨，`health_check.network_failure` **不动**。T113 里那次超时
两个计数器一起涨 —— 那是"没有答复"。

**出池的主机照样接请求**。和 T113 一样：池里没有健康的主机可挑的时候，Envoy 会
回退到出池的主机身上，所以路由还是答 200。证据只能看计数器。

**`network_failure` 不动，答案才是证据**。这也是用例量 GRPC 探针的方式：不是看
请求通不通，是看 `health_check.*` 这几个计数器。

## 探针的协议和它的连接

v1.10 给主动健康检查加了两个旋钮，v1.9 的 API 里都没有这两个字段。

**`healthCheck.active.http.protocol`：探针用哪种 HTTP 版本**。默认是 `Auto` ——
**跟着后端走**：后端配成 HTTP/2（`kubernetes.io/h2c`、`gateway.envoyproxy.io/h2c`
或者 `grpc` 的 appProtocol，或者 GRPCRoute 的后端）就用 HTTP/2 探，其余一律
HTTP/1.1。`HTTP1` 和 `HTTP2` 把探针钉死，"**原样使用**，不管后端是什么"。

**后端会说出来，探针的协议不是猜的**。用例的后端是 T89 那个 conformance echo 镜像：
3001 端口只说 h2c，收到不是 h2c 的请求回 `400 Expected h2c request`。于是：

| 路由 | 后端 | 策略 | 探针 | 后端的答复 | 主机 |
|---|---|---|---|---|---|
| `/hcproto/auto` | h2c | 不写 | HTTP/2 | 200 | 在池里 |
| `/hcproto/http1` | h2c | `protocol: HTTP1` | HTTP/1.1 | 400 | **出池** |
| `/hcproto/noreuse` | h2c | 不写 + `disableConnectionReuse` | HTTP/2 | 200 | 在池里 |
| `/hcproto/auto-ws` | HTTP/1.1 | 不写 | HTTP/1.1 | 400 | **出池** |
| `/hcproto/http2-ws` | HTTP/1.1 | `protocol: HTTP2` | HTTP/2 | 200 | 在池里 |

最后两行是这旋钮的意义：**同一个后端、同一个 Service**，只有钉死的协议不一样。
`auto-ws` 的探针是 HTTP/1.1，被后端拿 400 挡回来，主机出池；`http2-ws` 的探针是
HTTP/2，后端答 200，主机好好地在池里。

**绿色的健康检查和能用的应用是两回事**。`/hcproto/http2-ws` 这条路由的流量是
HTTP/1.1（Service 说的是 `ws`），后端回 `400 Expected h2c request` —— **每个请求
都是 400**，而健康检查是绿的（探针走 HTTP/2，答复 200）。健康检查绿着，应用坏着：
判据只管探针走的那条路。

**config_dump 只在 HTTP/2 的时候写 `codec_client_type`**。探针是 HTTP/1.1 的那些
集群（`http1`、`auto-ws`）**根本没有这个字段** —— 所以 dump 里分不出"钉死的
HTTP1"和"后端算出来的 HTTP1"，那种差别只能从后端的答复上看。

**`healthCheck.active.disableConnectionReuse`：每次探针都开新连接**。默认是**复用**
一条连接（手册：*"Defaults to false, which reuses the connection across probes"*）。

**看连接的计数器不是 `upstream_cx_total`**。探针**不走集群的连接池** —— 它自己
开连接、自己算。`upstream_cx_total` 从头到尾是 1（那是流量那条连接），
**一个探针都不带**。探针开的连接数在另一个计数器上：

```
cluster.httproute/eg-poc/eg-poc-hc-proto-noreuse/rule/0.http2.nghttp2_upstream_connections: 32
cluster.httproute/eg-poc/eg-poc-hc-proto-auto/rule/0.http2.nghttp2_upstream_connections: 2
```

25 秒里 `noreuse` 那个集群探了 5 次，连接数从 27 涨到 32 —— **一次探针一个连接**；
`auto` 那个集群同样探了 5 次，连接数**不动**（一条连接 reused 到天荒地老）。

**计数器的名字长得像，过滤器别停早**（和 T113 同一个坑）。这五个集群的名字是
`eg-poc-hc-proto-auto`、`eg-poc-hc-proto-http1`、`eg-poc-hc-proto-noreuse`、
`eg-poc-hc-proto-auto-ws`、`eg-poc-hc-proto-http2-ws` —— **前三个是后两个的前缀**。
admin 接口的 `filter` 是正则，要匹配整个名字，所以查 `auto` 的时候
`auto-ws` 的计数器也会被翻出来；好在查计数器用的是**整个名字**（`stat_sum` 按全名
grep），两个数不会串。

**探针和流量的协议是两回事，config_dump 里也是两回事**。`auto` 那条路由的
**流量**是 HTTP/2（后端 200），`http1` 那条路由的流量也是 HTTP/2（后端 200）——
钉死的是**探针**的协议，流量照旧。路由的答复（200 还是 400）和健康检查的计数器
要分开量：出池的主机照样接请求（T113），绿着的健康检查也可能配上一条全是 400 的
路由（这里）。

## 健康检查日志：每一次探针一行，还是只有转折那一行

Envoy 能把**每一次主动健康检查探针的结果**写进日志：每个事件是**一行 JSON**（Envoy
的 `HealthCheckEvent` 消息的转储）。Envoy Gateway 有**两个地方**能开这个日志：

| 地方 | 管的是 |
|---|---|
| `EnvoyProxy.spec.telemetry.healthCheckLog` | **这个网关的所有 xRoute 集群**（路由的集群、tracing 的后端、访问日志的后端） |
| `BackendTrafficPolicy.spec.healthCheck.active.healthCheckLog` | **一个集群** —— 而且**它赢**：手册 *"The healthCheckLog in a BackendTrafficPolicy takes precedence over the EnvoyProxy.spec.telemetry.healthCheckLog for that specific cluster."* |

日志有两个旋钮：**去哪儿**（`sinks`，不写就是 `/dev/stdout` —— 也就是**容器自己的
标准输出**）和**记什么**（`matches`，四个值）。

| `matches` | 什么时候记 | 背后那个 Envoy 开关 |
|---|---|---|
| `Success` | **每一次成功的探针** | `always_log_health_check_success=true` |
| `Failure` | **每一次失败的探针** | `always_log_health_check_failures=true` |
| `FailureSeriesStart` | **一串失败里的第一次** | `always_log_health_check_failures=false` |
| `HealthyTransition` | **一串成功里的第一次**，以及**主机达到健康阈值**（被加进池子） | `always_log_health_check_success=false` |

API 文档把这一层写得很直白：`FailureSeriesStart` 那行是 *"logs only the first failed
probe of a consecutive failure run — the probe that starts a potential healthy→unhealthy
transition, regardless of whether unhealthyThreshold is ultimately reached"*，
`HealthyTransition` 那行是 *"logs the first successful probe of a consecutive success run
AND when the host reaches the healthy threshold and transitions back to healthy"*。

用例的做法：**一个网关、两个集群、同一批后端**，一个集群吃网关那条设置，另一个集群
吃策略自己那条设置（探针都是 GRPC 健康探针，后端是 T116 那条用例的 gRPC 健康服务
程序 —— 用例最后把它的健康服务**弄坏**，探针就开始失败）。

| 集群 | 设置 | 探针一直成功 | 探针一直失败 |
|---|---|---|---|
| 网关那条 | 网关的 `Success` + `Failure` | **一次探针一行**（`successful_health_check_event`） | **一次探针一行**（`health_check_failure_event`） |
| 策略那条 | 策略的 `FailureSeriesStart` + `HealthyTransition` | **一行都不记**（只有主机被加进池子的那一次 `add_healthy_event`） | **只记第一行**（一串失败里的第一次） |

配置这一侧也钉死了：**两个集群的健康检查配置不一样**（config_dump 里 cluster 的
`health_checks[0]`）—— 策略那条的 `always_log_health_check_*` 是**假的**（proto3 的
默认值不写进 JSON，所以那两个字段**根本不出现**）。

还有六处容易看错：

- **默认的 sink 是容器自己的标准输出**，所以 `kubectl logs` 就能看到（不用
  `kubectl exec` 进去读文件）；写别的路径就得进容器读。
- **`EnvoyProxy` 那条设置只管 xRoute 的集群**。手册：*"applies to xRoute-backed
  clusters only (route destination clusters, tracing backends, and access log
  backends)"* —— ext-auth、ext-proc、JWKS 那种**技术后端**得在自己的
  `backendSettings.healthCheck.active.healthCheckLog` 里写。
- **`matches` 里失败的和成功的得各写一个**。API 文档：*"If any failure type is
  specified then a success type must also be specified, and vice versa."* 只写
  `Success` 是写不出来的。
- **不写 `matches` 是"全都记"，不是"什么都不记"**。Envoy 那两个开关的默认值是
  `false`（默认只记主机被加进池子的那一次），是 Envoy Gateway 在 `matches` 省略
  的时候**替它把四个都打开**的（API 文档：*"When omitted or empty, all events are
  logged"*）。
- **没有流量的集群，探针是每 60 秒一次**，不是配置里写的那个间隔（Envoy 的 "no
  traffic interval"）。用例得**一边看一边发流量**，否则等的是一分钟一个的探针。
- **容器的日志里还有别的行**，而且**别的集群的事件也在同一份日志里**。事件的查找靠
  两样东西：行里有 `health_checker_type`，而 `cluster_name` 里带着**路由的名字** ——
  cluster 的名字是 `httproute/<命名空间>/<路由>/rule/<i>`。还有，**一行坏 JSON 不能
  把后面的事件一起吞掉**（容器日志里什么都有）。

## 被动健康检查、熔断阈值与重试的细节

`BackendTrafficPolicy` 里三个看起来只差几个字、实际行为差得很远的旋钮。

**T75 被动健康检查**。`healthCheck.passive` 是 Envoy 的异常点检测
（outlier detection）：不看后端自己说什么，只看**已经在跑的流量**。后端
连续返 5xx 达到阈值，Envoy 就把它从负载均衡的池子里摘出去，过一会儿再放
回来。

断言靠两个 503 的**区别**：

| 谁答的 | 状态码 | 响应体 |
|---|---|---|
| 后端自己 | 503 | `backend-5xx` |
| 网关自己（后端已被摘掉） | 503 | 没有 `backend-5xx`（是 `no healthy upstream`） |

只看状态码的话，"后端挂了"和"后端被摘掉了"长得一模一样 —— 这正是这个用例
要证明的差别。

三个默认值都会让这个用例**什么都不发生**，必须显式改掉：

| 设置 | 默认 | 这里改成 | 不改会怎样 |
|---|---|---|---|
| `consecutive5XxErrors` | 5 | 2 | 要五个连续失败才摘，断言里的第二个请求不算数 |
| `maxEjectionPercent` | 10 | 100 | 10% 乘以一个后端是 0 个 —— **一个后端永远不会被摘掉** |
| `baseEjectionTime` | 30s | 10s | 摘掉之后要等半分钟才回来，断言里等不起 |

还有一个默认值更要命：**panic 模式**。它是 Envoy 的保险丝 —— 健康的主机
太少的时候，它干脆不看健康状态，照旧把流量发给不健康的主机（默认阈值
50%）。一个后端被摘掉之后健康占比就是 0%，保险丝立刻接通：网关继续把
请求发给那个**已经被摘掉**的后端，用例看上去什么都没发生。
`healthCheck` 里的 `panicThreshold: 0` 把保险丝关掉（Envoy 的 API 注释里
写着 "To disable panic mode, set value to 0"）。

这个用例的 Gateway 带自己的 EnvoyProxy（**一个副本**）：异常点检测的计数器
是每个 Envoy 实例一份的，两个副本会把请求分摊到两个计数器上，"后端被摘掉
了没有"就成了掷硬币。（工作线程倒是没影响 —— 实测 8 个线程的 Envoy 一样是
数满 5 次连续失败就摘掉：连接池虽然每个线程一份，计数器却是整个集群一份。）

**T76 熔断阈值**。T48 测的是 `maxParallelRequests`（同时处理几个请求），
这一条测的是连接池的两个阈值：`maxConnections`（对后端开几条连接）和
`maxPendingRequests`（几个请求可以排队等连接）。

八个并发请求打到一个 5 秒才回的后端，配置是"一条连接、一个排队位"：

| 请求 | 结局 | 耗时 |
|---|---|---|
| 第 1 个 | 派发出去 | ~5s |
| 第 2 个 | 排队等连接，等到了再走 | ~10s |
| 第 3–8 个 | 立刻被拒（503） | ~0s |

排队的那一个是重点：跟 T48 相反，多出来的请求**不是**全被立刻拒掉 ——
有一个先等连接，等到了再走。

**`maxConnections: 1` 就是一条连接**（不是两条）。Envoy 的文档里有一个
"上界"的说法：连接数的上界是"上限 + 端点数 × 连接池数"
（`max_connections + endpoints × pools`）。但那说的是熔断器**已经溢出**
之后的事 —— Envoy 还要保证"被负载均衡选中的那个主机至少有一条连接"。
这里是"至少有一条"的保底，不是"在上限之外再多开一条"：那个主机本来就
有一条连接（只是正忙着），保底已经满足，真正生效的就是上限，一条。Envoy
自己的计数器可以作证：`upstream_cx_total: 1`。

这个用例的后端特意换成了"答完不关连接"的那个（nginx 反代慢后端）：socat
那个慢后端答完就把连接关了，排队的那个请求会被放回那条正要关掉的连接上，
最后以 503 收场 —— 那是后端关连接，不是网关拒请求。

这个用例的 Gateway 同样带自己的 EnvoyProxy，也是**一个工作线程**：Envoy
的连接池是每个工作线程一份的，默认线程数是 CPU 核数 —— 线程越多，连接池
越多，上面那两个阈值就越被摊薄，"几个请求排队、几个被拒"就跟机器的核数
有关了。`concurrency: 1` 之后，八个请求的结果在任何机器上都一样。

坑：**`maxPendingRequests: 0` 会把第一个请求也拒掉**（它限的是"等连接的
请求数"，而第一个请求同样要等连接建好 —— 见[流控](traffic-control.md#流控限流熔断故障注入)一节）。所以这里给
的是 1，不是 0。

**T77 重试的时限和触发条件**。T33 测的是"后端失败一次、重试把它救回来"，
这一条测的是重试策略的两个边角：

- **每次尝试的时限**（`perRetry.timeout` → Envoy 的 `per_try_timeout`）。
  后端要 5 秒，每次尝试只给 1 秒 → 网关先放弃，客户端拿到 **504**（不是
  500，也不是 502）。触发条件特意写成 `connect-failure`：超时不算连接
  失败，不在触发条件里，所以客户端只看到一次尝试。

  **一次尝试超时了会不会被重试，取决于触发条件里有没有 `5xx`**（或
  `gateway-error`）。Envoy 源码里写着：非对冲的每次尝试超时，只有重试策略
  指明了 `RETRY_ON_5XX` 或者 `RETRY_ON_GATEWAY_ERROR` 才会被重试。默认触发
  条件（`connect-failure,refused-stream,unavailable,cancelled,
  retriable-status-codes`）里**没有** `5xx`，所以默认也是**不重试** ——
  `retriable-status-codes` 管的是状态码，超时没有状态码。实测：触发条件
  改成 `5xx`，同一个慢后端就是三次尝试、3 秒多才回 504（`upstream_rq_retry`
  动两次）；用默认触发条件则是一次尝试、1 秒（计数器不动）。标准 API 那边的
  `retry.codes` 同理（T107）—— 它落到 `retriable-status-codes`，所以超时
  不重试。
- **什么算"值得重试"**（`retryOn.triggers`）。`retriable-4xx` 这一类里
  **只有 409** 一个状态码，`5xx` 则不认 409。两条路由、同样的请求：

  | 路由 | 触发条件 | 结果 |
  |---|---|---|
  | `/retry-conflict` | `retriable-4xx` | 后端第一次返 409，重试一次拿到 200 |
  | `/retry-conflict-off` | `5xx` | 409 原样返回给客户端 |

  后端是"第一次 409、之后 200"（容器里的标记文件）：一个永远返 409 的后端
  只会把每次请求的重试都转满（`numRetries` 次），最后还是失败 —— 用一次
  性的后端才看得出"重试把它救回来了"。
