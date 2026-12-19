# 流量：金丝雀、权重、规则顺序与负载均衡

[← README](../README.md) · [文档索引](README.md)

这一页讲的用例，以及每个用例的对象由哪个清单文件部署（全量对照见 [manifests.md](manifests.md)）：

| 清单 | 用例 |
|---|---|
| [`34-backendtrafficpolicy-consistent-hash.yaml`](../tests/e2e/gateway/manifests/34-backendtrafficpolicy-consistent-hash.yaml) | T34 |
| [`38-consistent-hash-cookie.yaml`](../tests/e2e/gateway/manifests/38-consistent-hash-cookie.yaml) | T38 |
| [`56-request-mirror.yaml`](../tests/e2e/gateway/manifests/56-request-mirror.yaml) | T56 |
| [`57-session-persistence.yaml`](../tests/e2e/gateway/manifests/57-session-persistence.yaml) | T57 |
| [`59-compression.yaml`](../tests/e2e/gateway/manifests/59-compression.yaml) | T59 |
| [`112-canary-routing.yaml`](../tests/e2e/gateway/manifests/112-canary-routing.yaml) | T112 |
| [`114-weight-boundaries.yaml`](../tests/e2e/gateway/manifests/114-weight-boundaries.yaml) | T114 |
| [`115-preserve-route-order.yaml`](../tests/e2e/gateway/manifests/115-preserve-route-order.yaml) | T115 |
| [`119-backendtrafficpolicy-upstream-params.yaml`](../tests/e2e/gateway/manifests/119-backendtrafficpolicy-upstream-params.yaml) | T119 |
| [`121-backendtrafficpolicy-load-balancer.yaml`](../tests/e2e/gateway/manifests/121-backendtrafficpolicy-load-balancer.yaml) | T121 |
| [`123-response-compression-algorithms.yaml`](../tests/e2e/gateway/manifests/123-response-compression-algorithms.yaml) | T123 |

---

## 金丝雀：定向和放量是两回事

网关上做金丝雀，标准 API 里就有两样东西，一样是**定向**（把某些请求**确定**
地送到新后端），一样是**放量**（按比例把流量分给新旧两版）。用例（T112）把
两样放在**同一条路径**上：

```yaml
rules:
  - matches:
      - path: {type: PathPrefix, value: /canary}
        headers:
          - name: x-canary
            value: "true"
    backendRefs:
      - {name: echo-v2, port: 8080}
  - matches:
      - path: {type: PathPrefix, value: /canary}
    backendRefs:
      - {name: echo-v1, port: 8080, weight: 90}
      - {name: echo-v2, port: 8080, weight: 10}
```

**定向是确定性的**。带 `x-canary: true` 的请求**一定**到新后端：20 次请求，
20 次都是 backend-v2，一次都没有落到旧后端。这里没有抽签 —— 第一条规则
只挂了一个后端。

**放量是按请求抽签的**。不带标记的请求按 90:10 分摊：200 次请求里新后端拿到
20 次上下（旧后端 180 次）。这是权重的意思，**不是**"每 10 个里固定 1 个"。
所以用例给的是一个区间（4 到 46），不是精确值。

**权重是相对本条规则的**。90 和 10 是**第二条规则**的两个 backendRef 之间的
比例 —— 跟第一条规则没有关系，也不要求加起来等于 100。

**Envoy Gateway 不用 `weighted_clusters`**。config_dump 里那条分流的规则只有
**一个** cluster，权重落在 **EDS 的 locality** 上：一个 backendRef 一个
locality，`locality.region` 写成 `<cluster>/backend/<j>`，权重在
`load_balancing_weight` 里（90 和 10），locality 里面的那个 endpoint 权重
是 1。

**带头的规则必须写在前面**。两条规则的路径一样，Envoy Gateway 排规则的时候
**匹配条件多的排前面**（路径类型 → 路径长度 → 头 → cookie → 查询参数），
所以带 `headers` 的那条先被检查。**头要是写在第二条规则上，它就永远轮不到**
 —— 第一条规则没有条件，把请求全接走了。

回滚就是改路由：把 `weight` 调回去，或者调成 0。Envoy Gateway 收到新的路由
就往数据面推，没有别的动作。

## 权重的边界：份额是零不是没有份额，而是没有后端

`backendRefs[].weight` 是**份额**，一条规则里的份额是彼此相对的。用例（T114）把
它的四个角都量了一遍：

| 路径 | 份额 | 实测 |
|------|------|------|
| `/wa` | 90 : 10 | 200 次请求，第二个后端 19–21 次 |
| `/wb` | 50 : 50 | 200 次请求，第二个后端 100 次上下 |
| `/wc` | 100 : 0 | 100 次请求，第二个后端 **0** 次 |
| `/wd` | 只有 **0** | **500，响应体是空的** |

**份额是零的后端根本不在配置里**。`/wc` 那条规则的 cluster 只有**一个** locality
（`backend/0=100`）—— 权重为 0 的那个 endpoint 连 locality 都没有，Envoy Gateway
在生成 EDS 的时候就把它丢了。（对照：`/wa` 的 cluster 有两个 locality，
`backend/0=90` 和 `backend/1=10`。）

**一条规则只有一个 backendRef、而它的权重是 0，这条规则就没有后端**。这不是"这条
规则不分到流量"，而是"这条规则**没有后端**"：Envoy Gateway 根本没有为它建
cluster，路由条目变成了一条 **direct_response，状态码 500**，响应体是空的。

所以这个 500：

- 不是 **404** —— 路径是**匹配上了**的（404 的意思是"没有路由匹配"）；
- 不是 **503** —— 没有 cluster 可以"没有健康的主机"（503 才是那个意思）。

**Envoy Gateway 不用 `weighted_clusters`**（T112 已经说过）：份额落在 **EDS 的
locality** 上，一个 backendRef 一个 locality，权重写在 `load_balancing_weight`
里，locality 里面的那个 endpoint 权重是 1。

**份额是抽签，不是每十个里固定一个**。90:10 那一栏给的是区间（200 次里 5 到 45
次），不是精确值 —— 实测每次都在 20 上下，但那是这条链路的运气，不是它的保证。

**流量是从 runner 那边发出去的**：这个用例要发五百个请求，五百次 `kubectl exec`
要好几分钟，所以走的是 LoadBalancer 地址（跟外部访问那两条用例同一条路）。

## 规则的顺序：排序出来的 vs 写下来的

Envoy Gateway 默认**给规则的顺序排个序**（路径类型 → 路径长度 → 头 → cookie →
查询参数），匹配条件多的排前面。所以**带头的规则必须写在第一条**才轮得到它 ——
这是 T112（金丝雀）发现的。

`EnvoyProxy.spec.preserveRouteOrder: true`（v1.10 的 API 参考里它是
`EnvoyProxySpec` 的一个布尔字段，默认 `false`）把这个排序关掉：规则按**写下来的
顺序**检查。

用例（T115）把同样的两条规则放在两个网关上：

```yaml
rules:
  - matches: [{path: {type: PathPrefix, value: /order}}]      # 兜底
    backendRefs: [{name: echo-order-plain, port: 8080}]
  - matches:
      - path: {type: PathPrefix, value: /order}
        headers: [{name: x-canary, value: "true"}]             # 带头的
    backendRefs: [{name: echo-order-canary, port: 8080}]
```

| 网关 | 排序 | 带 `x-canary: true` 的请求到哪儿 |
|------|------|-----------------------------------|
| `eg-poc`（主网关） | 开（默认） | **新后端**（带头的规则先被检查） |
| `eg-poc-order` | 关（`preserveRouteOrder: true`） | **旧后端**（兜底的规则先被检查） |

**位置是相对的，不是绝对的**。config_dump 里那个虚拟主机装着 POC 的**所有**路由，
两条 `/order` 路由不在最前面：

| 虚拟主机 | 兜底规则 | 带头的规则 |
|----------|----------|------------|
| 主网关 `eg-poc/eg-poc/http/*` | 第 100 条 | **第 92 条**（在前） |
| `eg-poc-order` 的虚拟主机 | **第 0 条**（在前） | 第 1 条 |

用例是按**路径**（再加上规则的名字）把这两条路由找出来的，不是按固定的序号 ——
主网关的虚拟主机里有一百多条路由，序号每次都不一样。

**第二个网关要自己的一份 EnvoyProxy**（`eg-poc-order-proxy`），通过 Gateway 自己的
`spec.infrastructure.parametersRef` 挂上去：`preserveRouteOrder` 是**数据面**的设置，
主网关的那一份不能带（带了就没什么可对比的了）。用例会先问一句：主网关的
EnvoyProxy 确实**没有**这个设置，第二个网关的确实**有**。

**LoadBalancer 的端口是节点的，不能重**。第二个网关的 Service 是 LoadBalancer 的
（用例要从集群外问它两次），端口选了 **8111**：主网关的 Service 已经在用
**8081**（gRPC listener），而 k3s 的 ServiceLB 给每个 LoadBalancer Service 建一个
svclb Pod，端口是节点的 hostPort —— 第二个 Service 也要 8081 的话，那个 Pod 一直
**Pending**：

```
0/1 nodes are available: 1 node(s) didn't have free ports for the requested pod ports.
```

## 负载均衡的算法：策略写的是"怎么挑"，挑的是"在哪儿挑"

`BackendTrafficPolicy.spec.loadBalancer` 说的是"哪个后端来回答这个请求"。手册上的
类型有六种（`ConsistentHash`、`LeastRequest`、`Random`、`RoundRobin`、
`BackendUtilization`、`DynamicModule`），这个用例量了其中五种，五种写法各配一
条路由：

| 算法 | 挑后端的依据 | 实测 |
|---|---|---|
| `RoundRobin` | 轮着来，**不看忙不忙** | 慢的那台 **15** / 60（正好 1/4） |
| `LeastRequest` | 在途请求少的 | 慢的那台 **2 – 7** / 60 |
| `Random` | 抽签 | 48 个请求 **19 – 30**（十六轮实测） |
| `ConsistentHash`（`type: Headers`） | 头的哈希值 | 同一个头 → 同一台，10 次全一样 |
| `BackendUtilization`（ORCA） | **后端自己报的**负载 | 空闲的那台 **35 – 36** / 40 |

**轮着来和最少请求用的是同一批后端**（三个快的 + 一个两秒才答的慢的），差别只有一
个：慢的那台在轮着来的时候照样拿它的 1/4，最少请求的时候只拿 2/60。

**为什么差这么多？** Envoy 的 least_request 不是"挑最闲的那台"，是**随机抽两
台**，再从这两台里挑在途请求少的。忙的那台被抽中的概率是它份额的**平方**：
两台时是 1/4，四台时是 1/16。所以这一对里放了**三个快的 + 一个慢的** —— 只有两
台的话（1/2 对 1/4）差得太小，淹没在抽签的噪声里。

**这一对后端必须挂在同一个 Service 上。** Envoy Gateway 给规则里的**每个
backendRef 一个 locality**，而这几个算法只在**一个 locality 内部**挑后端。两个
backendRef 会被 locality 的权重 50:50 切开，算法写得再对也没用 —— 比较就白做了。

（`/lb/hash` 挂在 `lb-random` 那个 Service 上是故意的：它的两个 Pod 答的内容不
同（`backend-v1` / `backend-v2`），所以"同一个头是不是每次都落到同一台"看得见。）

**ConsistentHash 落成的是 maglev。** config_dump 里那个集群的策略是：

```json
{"name": "envoy.load_balancing_policies.maglev",
 "typed_config": {"@type": ".../maglev.v3.Maglev", "table_size": "65537"}}
```

（`table_size` 是默认值 65537，策略里没写。手册里 `type` 的可选值有 `SourceIP`、
`Header`（**已废弃**，v1.11 删掉）、`Headers`、`Cookie`、`QueryParams` —— 这里用
的是新的 `Headers`。）

**ORCA 听的是后端自己说的话。** 后端在响应头 `endpoint-load-metrics` 里报自己的负
载，手册里给了两种格式：`JSON`（JSON 编码的 OrcaLoadReport）和 `TEXT`（逗号分隔
的键值对）：

```
endpoint-load-metrics: JSON {"cpu_utilization": 0.1, "rps_fractional": 1000}
```

三个细节：

- 值的前面必须有 **`JSON `** 这四个字（裸的 JSON 对象认不出来，那就所有端点都是权
  重 1，流量还是平的）；
- `rps_fractional` 得**大于零**（没有请求速率就没有权重可算）；
- Envoy Gateway 默认把这两个头**删掉**再发给客户端（`keepResponseHeaders` 默认
  `false`）。

空闲的那台报 0.1，热闹的那台报 0.9，于是 Envoy 给它们的权重是 **1111** 和
**10000**（admin 的 `/clusters` 里能看到 `::weight::`）：空闲的那台值九倍，40 个
请求里拿了 **35 到 36** 个。

策略里的两个旋钮也**原样**落在集群上：

```json
{"name": "envoy.load_balancing_policies.client_side_weighted_round_robin",
 "typed_config": {"@type": ".../client_side_weighted_round_robin.v3.ClientSideWeightedRoundRobin",
                  "blackout_period": "1s", "weight_update_period": "0.500s"}}
```

`blackoutPeriod` 是**黑屏期**：端点在这段时间里报什么都不算数（手册上的默认是
**10 秒**，策略里写的 1 秒 —— 否则用例得等十秒才看得到权重）。`weightUpdatePeriod`
是权重表的刷新间隔（默认 **1 秒**，写的 500 毫秒；小于 100 毫秒的值会被抬到 100
毫秒）。

**五种算法在 Envoy 那边各是什么**（config_dump 里
`load_balancing_policy.policies[0].typed_extension_config.name`）：

| 策略 | Envoy 的扩展名 |
|---|---|
| `RoundRobin` | `envoy.load_balancing_policies.round_robin` |
| `LeastRequest` | `envoy.load_balancing_policies.least_request` |
| `Random` | `envoy.load_balancing_policies.random` |
| `ConsistentHash` | `envoy.load_balancing_policies.maglev` |
| `BackendUtilization` | `envoy.load_balancing_policies.client_side_weighted_round_robin` |

## 响应压缩：三种算法、q 值、顺序、阈值和 ETag

T59 证明了"客户端说能收 gzip，网关就压"；T119 找到了阈值住在**整个 listener** 里
（不是路由，T119 那条在 [request.md](request.md)）。这一条（T123）量剩下的部分：
**有哪几种算法、怎么挑一个、什么时候压、压了之后答复的头会变成什么样**。

**三种算法，都是真的能用。**

`BackendTrafficPolicy.spec.compressor` 是个**列表**，列表项的 `type` 枚举只有三个值：
Gzip、Brotli、Zstd。客户端用 `Accept-Encoding` 说它要哪个，网关就用哪个答：

| `Accept-Encoding` | `Content-Encoding` |
|---|---|
| `br` | `br` |
| `gzip` | `gzip` |
| `zstd` | `zstd` |

**q 值决定用哪个**：`br;q=1.0, gzip;q=0.8` 答 `br`，`br;q=0.8, gzip;q=1.0` 答 `gzip`。

**q 值打平的时候，`spec.compressor` 列表里的顺序说了算 —— 请求头里的顺序不算。**

这是这一条里最容易搞错的一处。CRD 里写着 *"Order matters: The first compressor in
the list is preferred when q-values in Accept-Encoding are equal."*，说的**列表**是
`spec.compressor` 那个列表，不是请求头。实测：

| 策略里的列表 | `Accept-Encoding` | 答的是 |
|---|---|---|
| `[Brotli, Gzip, Zstd]` | `gzip, br` | **br** |
| `[Gzip, Brotli]` | `gzip, br` | **gzip** |

两条路由只差列表的顺序，同一个请求头的答案就**反过来**了 —— 把请求头里的
`gzip, br` 写成 `br, gzip` **没有任何区别**。

**落到数据面上是这么实现的**：每个算法一个压缩过滤器，**链的顺序是固定的**
（brotli → gzip → zstd，跟列表的顺序无关），而**列表里第一个**的那个过滤器带
`choose_first: true`：

```json
// listener 8113，策略是 [Brotli, Gzip, Zstd]
"envoy.filters.http.compressor.brotli": {"choose_first": true,  ...}
"envoy.filters.http.compressor.gzip":   {"choose_first": false, ...}
"envoy.filters.http.compressor.zstd":   {"choose_first": false, ...}
```

8114 那条路由的策略是 `[Gzip, Brotli]`，于是 `choose_first` 跑到了 **gzip** 的那个
过滤器上 —— 链还是 brotli 在前。

**调优落在路由上，阈值落在 listener 上。**

`gzip.compressionLevel: 1` 不在 listener 的过滤器里，而在**这条路由的 per-route
覆盖**里：

```json
"envoy.filters.http.compressor.gzip": {
  "overrides": {"compressor_library": {"typed_config": {"compression_level": "BEST_SPEED"}}}
}
```

而 `minContentLength` 落在 **listener** 的过滤器里
（`response_direction_config.common_config.min_content_length`）—— 跟 T119 测出来的
一样。

**"30 字节"是默认值，不是下限。**

手册（[Response Compression](https://gateway.envoyproxy.io/v1.10/tasks/traffic/response-compression/)）
说 "Responses smaller than 30 bytes will not be compressed"，还标着是 Envoy 强制的。
实测**不是** —— 那个 30 只是 `minContentLength` 的**默认值**。CRD 的 pattern 只要求
一个**正数**，所以 API 服务器照收 `minContentLength: 10`，Envoy Gateway 报
`Accepted=True`，Envoy **照做**：

| 答复的大小 | 阈值 30（默认） | 阈值 10 |
|---|---|---|
| 30 字节 | 压缩 | 压缩 |
| 29 字节 | **不压缩** | 压缩（29 ≥ 10） |
| 10 字节 | 不压缩 | **压缩**（10 ≥ 10） |
| 9 字节 | 不压缩 | 不压缩（9 < 10） |

后端是 nginx，答复的长度就是路径的长度（`len=$request_uri`）—— 大小是从外面
控制得了的，所以这条能**量**出来，而不是靠文档。

**压缩会把强 ETag 弄掉，弱 ETag 留着。**

压缩改了答复的内容，强 ETag（它说"答复**就是**这个字节"）就不成立了，Envoy 把它
**删掉**；弱 ETag（`W/"..."`，它说"答复**像**这个"）留着：

| 答复 | 客户端说 | `ETag` | `Content-Encoding` |
|---|---|---|---|
| 强 ETag | `gzip` | **没有** | `gzip` |
| 强 ETag | 什么都不说（`identity`） | `"poc-strong-etag"` | 没有 |
| 弱 ETag | `gzip` | `W/"poc-weak-etag"` | `gzip` |

清单里的后端 nginx 关掉了自己的 `etag`（`etag off;`）—— 它自己给答复算的那个
ETag 会把后端这一层搅进来，量到的就不是网关的行为了。
