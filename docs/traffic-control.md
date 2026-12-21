# 流控：限流、缓冲、过滤器顺序与过载

[← README](../README.md) · [文档索引](README.md)

这一页讲的用例，以及每个用例的对象由哪个清单文件部署（全量对照见 [manifests.md](manifests.md)）：

| 清单 | 用例 |
|---|---|
| [`47-rate-limit.yaml`](../tests/e2e/gateway/manifests/47-rate-limit.yaml) | T47 |
| [`48-circuit-breaker.yaml`](../tests/e2e/gateway/manifests/48-circuit-breaker.yaml) | T48 |
| [`49-fault-injection.yaml`](../tests/e2e/gateway/manifests/49-fault-injection.yaml) | T49 |
| [`58-bandwidth-limit.yaml`](../tests/e2e/gateway/manifests/58-bandwidth-limit.yaml) | T58 |
| [`75-backendtrafficpolicy-passive-health-check.yaml`](../tests/e2e/gateway/manifests/75-backendtrafficpolicy-passive-health-check.yaml) | T75 |
| [`76-backendtrafficpolicy-circuit-breaker-thresholds.yaml`](../tests/e2e/gateway/manifests/76-backendtrafficpolicy-circuit-breaker-thresholds.yaml) | T76 |
| [`77-backendtrafficpolicy-retry-per-try.yaml`](../tests/e2e/gateway/manifests/77-backendtrafficpolicy-retry-per-try.yaml) | T77 |
| [`78-backendtrafficpolicy-global-rate-limit.yaml`](../tests/e2e/gateway/manifests/78-backendtrafficpolicy-global-rate-limit.yaml) | T78、T131 |
| [`79-backendtrafficpolicy-request-buffer.yaml`](../tests/e2e/gateway/manifests/79-backendtrafficpolicy-request-buffer.yaml) | T79 |
| [`80-envoyproxy-filter-order.yaml`](../tests/e2e/gateway/manifests/80-envoyproxy-filter-order.yaml) | T80 |
| [`81-envoyproxy-lua-validation.yaml`](../tests/e2e/gateway/manifests/81-envoyproxy-lua-validation.yaml) | T81 |
| [`130-overload-manager-defaults.yaml`](../tests/e2e/gateway/manifests/130-overload-manager-defaults.yaml) | T130 |

---

## 流控：限流、熔断、故障注入

`BackendTrafficPolicy` 的三个旋钮，各对标 nginx 的一个能力：

| 用例 | 策略 | nginx 对应 |
|---|---|---|
| T47 | `rateLimit.type: Local` | `limit_req_zone`（但按请求属性选桶，且每个副本各算各的） |
| T48 | `circuitBreaker.maxParallelRequests` | `limit_conn`（nginx 数的是并发连接，不是并发请求） |
| T49 | `faultInjection` | 没有 —— nginx 得真的把后端弄坏才能演练 |
| T75 | `healthCheck.passive` | 没有 —— nginx 的 `max_fails` 只数连接错误，不数 5xx 响应 |
| T76 | `circuitBreaker.maxConnections` / `maxPendingRequests` | `limit_conn`（nginx 只会拒绝，没有"排一个队"这一档） |
| T77 | `retry.perRetry.timeout` / `retryOn.triggers` | 部分对标 `proxy_next_upstream`（但 nginx 的重试条件只有连接错误和超时，没有"409 也重试"） |
| T78 | `rateLimit.type: Global` | 没有 —— nginx 的 `limit_req` 是每个 worker 各算各的，跨实例共享得自己接 njs/lua 共享字典 |
| T131 | `rateLimit.global.rules[].clientSelectors[].headers[].type: Distinct` | 部分对标 `limit_req_zone`（nginx 按 `$binary_remote_addr` 之类的 key 分桶，EG 得显式说"按这个头的值分桶"；而且 nginx 的桶也是每个 worker 一份） |
| T79 | `requestBuffer.limit` / `mode` | 部分对标 `client_max_body_size`（但 nginx 是直接拒；EG 的 `LimitOnly` 只是把缓冲上限抬高，body 照样流过去） |
| T80 | `filterOrder` | 没有 —— nginx 的模块顺序（`ngx_http_*_module`）编译时就定死了 |
| T81 | `lua.validationType` | 没有 —— nginx 的 Lua 模块要靠 LuaJIT 挂在 nginx 里，没有"控制面先验一遍"这一层 |

T75–T77 那几行（健康检查、熔断、重试）的细节在 [health.md](health.md)。

Envoy 的熔断器语义比名字细，两个坑值得写下来：

- **`maxPendingRequests: 0` 会把第一个请求也拒掉**。它限的是"等连接的请求
  数"，而第一个请求同样要等连接建好 —— 于是 pending 从 1 起算，0 的上限谁
  都过不去。
- **限死连接数（`maxConnections`）之后，被拒的请求会先排队**。多出来的请求
  进等待队列，等连接空出来才轮到派发，那时才检查并发上限 —— 客户端于是先
  等了一轮慢后端才拿到 503。真正"立刻拒"要靠并发上限（`maxParallelRequests`
  → Envoy 的 `max_requests`），同时把连接池放开。

断言也印证了这一点：被拒的请求耗时不到 1 秒，被服务的要 5 秒。

## 全局限流：预算得放在 Redis 里

T47 的本地限流是**每个 Envoy 副本各算各的**：两个副本的 Service，速率就是
配置的两倍。全局限流把计数器放进 Redis，所有副本共用一份预算 —— 但它不是
一个"装在 Envoy 里的过滤器"：Envoy Gateway 会另外部署一个**限流服务**，
代理把请求问它，答案它从 Redis 里取。

这个服务是控制面带起来的，但计数器背后的 **Redis 得自己提供**。Helm 安装
时这样配：

```yaml
config:
  envoyGateway:
    rateLimit:
      backend:
        type: Redis
        redis:
          url: redis.eg-poc.svc.cluster.local:6379
```

（`--set config.envoyGateway.rateLimit.backend.type=Redis` 加
`--set config.envoyGateway.rateLimit.backend.redis.url=...`；用 release
manifest 装的话得改 ConfigMap `envoy-gateway-config` 再重启控制面。）

用例的办法很直接：把预算在**一个**副本上花光，再去问**另一个**副本 ——
后者的本地计数器还是空的，但预算已经没了，所以它也得拒：**429**。响应头带
`x-ratelimit-limit: 2, 2;w=60` 和 `x-ratelimit-remaining: 0`（这就是清单里
`xRateLimitHeaders: DraftVersion03` 要的那几个头），另外还有 `retry-after`。
本地限流的话，第二个副本会照常放行。

（**没有** `x-envoy-ratelimited` 这个头：Envoy 文档说限流过滤器会加它，除非
`disable_x_envoy_ratelimited_header` 为真 —— 而 Envoy Gateway 生成的配置里
恰恰把它设成了真。手册里那些 2023 年的示例输出已经过期。）

（这个 Gateway 带自己的 EnvoyProxy，**两个副本** —— 一个副本没有"共享"可
说。Service 会把请求随机摊到两个副本上，所以用例是直接 port-forward 到
某一个副本上去问的。规则的预算按"分钟"算，桶不会在用例跑到一半时补满。）

## 全局限流按用户分桶：头的值就是桶的名字

T78 那条规则的选择器是 `x-poc-tenant: poc` —— 头的值跟配置里写的那个值
**比**，只有匹配的请求才进这个桶，**整个规则一个桶**。选择器换成
`type: Distinct`，语义就变了：

```yaml
clientSelectors:
  - headers:
      - name: x-poc-user
        type: Distinct
```

`Distinct` **不是**拿头的值去比什么 —— 头的**值本身就是桶的名字**。带
`x-poc-user: alice` 的请求落到 alice 那个桶里，带 `bob` 的落到 bob 那个桶里。
每个用户一份预算，而预算在 Redis 里，所以**跨副本共享**（跟 T78 一样），
只是**用户之间不共享**。

用例问的是这四件事：

- alice 在**一个**副本上把预算（2 次/小时）花光，另一个副本再问她 →
  **429**（桶在 Redis 里，跨副本是一份）；
- 然后问 bob → **200**，而且响应头里 `x-ratelimit-remaining: 1` —— 那是
  **bob 自己**的余额，不是 alice 那个已经见底的桶；
- bob 的第三次请求（换个副本）→ **429**，bob 的桶也是共享的；
- 不带那个头的请求 → **200**：选择器匹配不上它，它**不进任何桶**，既不被
  计数也不被限，也不占任何人的预算。

（这条规则的窗口是**一小时**，不是 T78 那个一分钟：全局限流的计数器是
**固定窗口**（Redis 里 `INCRBY` + `EXPIRE`），窗口一转就归零 —— 窗口比用例
还短的话，桶会在用例跑到一半的时候自己满格。Envoy 的**本地**限流是令牌桶，
没有这个问题。）

（**本地**限流也支持 `Distinct`，但是另一回事：桶在**每个代理自己的内存**里
（每条规则一个上限一万条的 LRU 缓存），所以**每个副本一份**、代理重启就满格。
同一个选择器，两条路径的语义不一样 —— 要跨副本共享，还是得用全局限流。）

（手册里的例子还用了 `invert: true`，做出"除了管理员之外都限"的效果 —— 这条
用例没有测它。）

## 请求缓冲：两种模式差在"缓不缓存 body"

`requestBuffer.limit` 是请求体在网关这里的缓冲上限（`10Mi`、`500Ki` 这种
写法）。两种模式：

- `BufferAndLimit`（默认）：网关把**整个请求体**收下来再转发 —— 于是这个
  上限就是"请求体最大多大"，超了回 **413**。
- `LimitOnly`：只把缓冲池的上限抬高，网关自己**不缓存** body —— body 直接
  流给后端，所以"超限"的请求照样通（**200**）。

两条路由指向同一个后端，唯一的区别就是模式，所以差别只能来自模式本身。

## 过滤器顺序：谁先跑，谁说了算

Envoy 的 HTTP 过滤器是一条**链**，一个过滤器看到的东西取决于它前面的人放
了什么过去。默认顺序（v1.10 的 API 参考里写着）是：

```
custom_response → health_check → fault → cors → header_mutation → ext_authz → …
```

`fault`（故障注入）排在 `cors` **前面**，于是：一条既带 CORS 策略、又带故障
注入的路由上，浏览器的**预检请求**（OPTIONS）先被故障注入掐掉，客户端拿到
**503**，压根等不到 CORS 的应答。默认顺序是"有意见"的（Envoy Gateway 的
文档自己就这么形容），所以 `EnvoyProxy.spec.filterOrder` 让人挪：

```yaml
spec:
  filterOrder:
    - name: envoy.filters.http.cors
      before: envoy.filters.http.fault
```

挪完以后，同一条路由上：预检请求由 CORS 过滤器**直接应答**（200，带
`Access-Control-Allow-Origin`），普通请求照样撞上注入的故障（503）—— 变的
只是顺序，策略一条没少。

过滤器顺序是**代理**的属性，不是路由的属性，所以这条用例另起了一个 Gateway
（`eg-poc-filterorder`，自带 EnvoyProxy）：路由 `/filter-order` 挂在它上面；
作为对照，**同样的两条策略**（CORS + 故障注入）挂在主 Gateway 的
`/filter-order-default` 上 —— 那里是默认顺序，预检请求被注入的 503 掐掉。

（`envoy.filters.http.router` 永远是链上最后一个，不能挪。用例还从 config
dump 里把两条链的过滤器顺序读出来对了一遍 —— 读的是连接管理器里的
`http_filters` 数组，[坑 19](pitfalls.md) 说为什么不能直接 grep。）

## Overload Manager 的默认值：连接数、堆的监控和两个动作

Envoy Gateway 往**每一个**它管理的代理的 **bootstrap** 里写一个 **overload
manager**（过载管理器）：它盯着进程的资源，在进程撑不住之前先**卸掉一部分负载**。
手册：*"Envoy Gateway configures the Envoy overload manager in the bootstrap of every
managed Envoy proxy. The overload manager protects the proxy from running out of memory
or file descriptors by shedding load before the process fails."*

**没有字段能配它** —— 手册：*"There is no dedicated EnvoyProxy field to configure them
yet, see #3604"*，而且这些是**实现上的默认值**，*"may change in future releases"*。所以
这一条钉的就是**默认值本身**。

它住在 config_dump 的 **bootstrap** 里（不是 xDS 那一半）：config_dump 的第一个元素
是 `BootstrapConfigDump`，`bootstrap.overload_manager` 就是它。用例做的对照是**两个
代理**：一个的容器带**内存限额**，另一个**不带**（不带才是默认）。

| 东西 | 谁有 | 值 |
|---|---|---|
| `envoy.resource_monitors.global_downstream_max_connections` | **每个代理都有** | **50000** 条活动的下游连接，**所有 listener 共用**这一个数 |
| `envoy.resource_monitors.fixed_heap` | **只有容器带内存限额的代理有** | 最大堆 = 限额的 **80%** |
| `envoy.overload_actions.shrink_heap` | **同上** | 堆压力的 **95%** |
| `envoy.overload_actions.stop_accepting_requests` | **同上** | 堆压力的 **98%** |

**连接数**（手册 *"Downstream connection limit"*）：到了那个数，Envoy **不再接受新的
连接**，直到现有的关掉 —— 也就是说它**掐的是连接，不是请求**。

**堆**（手册 *"Heap memory limits"*）：**只有容器带内存限额的时候才有**。最大值是限额的
**80%**，*"which leaves headroom for memory that is not allocated on the heap"*。这个
监控报的是**堆压力** —— *"the heap memory used by Envoy divided by that maximum heap
size"*，也就是**最大堆**的百分之几，**不是**容器内存的百分之几。

**两个动作**（都由堆压力触发）：

| 动作 | 堆压力 | 占容器限额 | 做什么 |
|---|---|---|---|
| `shrink_heap` | **95%** | 76% | 定期把空闲的堆内存**还给操作系统** |
| `stop_accepting_requests` | **98%** | 78.4% | **每个新的** HTTP 请求拿到 **503**，正文是 `envoy overloaded`；**已经在跑的请求**和 **TCP/UDP 流量不受影响** |

那两个百分数是**同一件事的两种说法**：95% 的**最大堆** = 95% × 80% = 76% 的**容器
限额**。手册那个 1Gi 的例子：最大堆约 **819Mi**，堆用量到约 **803Mi** 就开始拒新请求。

**没有内存限额是默认**，这时候**既没有堆的监控，也没有堆的动作**，*"Only the
downstream connection limit applies."* —— 这一条在真实的 config_dump 上能直接看到：
POC 里那个没有限额的 `eg-poc` 代理，它的 `overload_manager` 里**只有连接数那一个**
monitor，**没有** `resource_monitors` 里的第二项，也**没有** `actions`。

还有两处容易看错：

- **Kubernetes 报的容器内存比 Envoy 量的堆**大。手册：*"The heap usage measured by
  Envoy is lower than the memory usage of the container reported by Kubernetes, which
  also counts the Envoy binary, thread stacks and kernel memory charged to the
  container."* 所以**容器的内存用掉 78.4% 之前，Envoy 可能还没开始拒请求**（反过来说也
  一样：容器看着还没满，Envoy 可能已经拒了）。
- **`bypass_overload_manager` 的那两个 listener**：**就绪探针**和**指标**（手册
  *"Readiness and metrics"*：*"The listener that serves the readiness probe bypasses
  the overload manager, so an overloaded Envoy proxy keeps reporting ready while it
  rejects traffic."*）。它们在 config_dump 里的**两个不同的地方** —— 指标那个
  （`envoy-gateway-proxy-stats-0.0.0.0-19001`）在 **bootstrap 的 static_resources**
  里，就绪那个（`envoy-gateway-proxy-ready-0.0.0.0-19003`）在 **xDS 的动态
  listener** 里。数据面那个 listener **没有**这个字段（proto3 的默认值不写进 JSON）。

手册还留了一个后门：*"If you customize the bootstrap with spec.bootstrap in the
EnvoyProxy resource, a Replace or JSONPatch bootstrap can change or remove the
overload manager configuration."* —— 改 bootstrap 的话，**你的 bootstrap 说了算**。
