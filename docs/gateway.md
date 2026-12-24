# 网关：优雅退出、合网关与后端

[← README](../README.md) · [文档索引](README.md)

这一页讲的用例，以及每个用例的对象由哪个清单文件部署（全量对照见 [manifests.md](manifests.md)）：

| 清单 | 用例 |
|---|---|
| [`20-gatewayclass.yaml`](../tests/e2e/gateway/manifests/20-gatewayclass.yaml) | T03 |
| [`21-envoyproxy.yaml`](../tests/e2e/gateway/manifests/21-envoyproxy.yaml) | T17、T18、T26 |
| [`22-gateway.yaml`](../tests/e2e/gateway/manifests/22-gateway.yaml) | T04、T05、T27 |
| [`29-securitypolicy-cors.yaml`](../tests/e2e/gateway/manifests/29-securitypolicy-cors.yaml) | T29 |
| [`35-backendtlspolicy.yaml`](../tests/e2e/gateway/manifests/35-backendtlspolicy.yaml) | T35 |
| [`36-backend-insecure-skip-verify.yaml`](../tests/e2e/gateway/manifests/36-backend-insecure-skip-verify.yaml) | T36 |
| [`42-mtls-backend.yaml`](../tests/e2e/gateway/manifests/42-mtls-backend.yaml) | T42 |
| [`50-shared-namespace.yaml`](../tests/e2e/gateway/manifests/50-shared-namespace.yaml) | T50 |
| [`68-extproc-failopen.yaml`](../tests/e2e/gateway/manifests/68-extproc-failopen.yaml) | T68 |
| [`96-envoyproxy-shutdown.yaml`](../tests/e2e/gateway/manifests/96-envoyproxy-shutdown.yaml) | T96 |
| [`97-envoyproxy-merge-gateways.yaml`](../tests/e2e/gateway/manifests/97-envoyproxy-merge-gateways.yaml) | T97 |
| [`98-envoyproxy-merge-backends.yaml`](../tests/e2e/gateway/manifests/98-envoyproxy-merge-backends.yaml) | T98 |
| [`99-backend-tls-sni.yaml`](../tests/e2e/gateway/manifests/99-backend-tls-sni.yaml) | T99 |
| [`100-securitypolicy-cors-more.yaml`](../tests/e2e/gateway/manifests/100-securitypolicy-cors-more.yaml) | T100 |
| [`101-securitypolicy-extauth-failopen.yaml`](../tests/e2e/gateway/manifests/101-securitypolicy-extauth-failopen.yaml) | T101 |
| [`102-policy-target-selectors.yaml`](../tests/e2e/gateway/manifests/102-policy-target-selectors.yaml) | T102 |
| [`103-backend-kubernetes-service.yaml`](../tests/e2e/gateway/manifests/103-backend-kubernetes-service.yaml) | T103 |
| [`104-backend-app-protocols.yaml`](../tests/e2e/gateway/manifests/104-backend-app-protocols.yaml) | T104 |
| [`105-securitypolicy-merge-type.yaml`](../tests/e2e/gateway/manifests/105-securitypolicy-merge-type.yaml) | T105 |
| [`129-gateway-api-metadata.yaml`](../tests/e2e/gateway/manifests/129-gateway-api-metadata.yaml) | T129 |
| [`135-cors-filter.yaml`](../tests/e2e/gateway/manifests/135-cors-filter.yaml) | T135 |

---

## 优雅退出、合网关与合后端

`EnvoyProxy` 是数据面的"地基"：它决定代理怎么部署、怎么退、几个网关怎么共用一份
资源。这一组（T96–T98）三个用例分别看这三件事。

**T96 优雅退出**。`EnvoyProxy.spec.shutdown` 有三个旋钮：

| 设置 | 默认 | 作用 |
|---|---|---|
| `drainTimeout` | 60s | 排空（drain）最多花多久 |
| `minDrainDuration` | 10s | 排空至少花多久（端点要先下线） |
| `healthCheckFailureDelay` | 0s | 排空开始之后，就绪探针还要答多久 |

Envoy Gateway 在代理 Pod 旁边跑一个 **shutdown manager**：Pod 被删的时候，它让
Envoy 把 listener 排空 —— 已经建立的连接**服务到底**，新的连接不再收，就绪探针
失败让 Pod 退出 Service 的轮转，连接归零或者排空超时了才退出。

所以用例删了两次 Pod：

- 一次是在**请求还在飞**的时候（后端故意慢 12 秒）：请求照样拿到 200 —— 这才是
  "连接被排空"和"连接被砍断"的区别
- 一次是在**请求比排空超时还长**的时候（后端慢 60 秒）：这次连接被砍断了，而且
  砍断的时间落在排空超时（20 秒）附近。客户端 45 秒才放弃，所以"被网关砍断"和
  "客户端自己超时"分得开

"请求还在飞"是**从数据面看出来的**：路由的 cluster 上有**在飞请求**
（`upstream_rq_active`），请求就还在后端那儿待着。别拿后端的日志当信号 ——
echo 是在**答完**之后才写日志的，等日志出现的时候请求早结束了。也不能用
`upstream_cx_active` —— 那是**连接**数，HTTP/1.1 的 keep-alive 让连接一直挂着，
哪怕根本没有请求在飞。

动手之前有两条前提。第一条：**路由配置得在数据面里**。代理要是没有路由配置，
listener 还在、请求也打得进去，但 Envoy 自己答 404 `route_not_found` —— 那测的就
不是排空，是一个坏掉的代理了。用例先看一眼自己的路由配置在不在（见[坑 42](pitfalls.md)）。

第二条更隐蔽：**请求路径得真的匹配这条路由**。路由的前缀是 `/shutdown`，而
Gateway API 的 `PathPrefix` 在 Envoy 那边是 **path separated prefix** ——
`/shutdown` 匹配 `/shutdown` 和 `/shutdown/...`，**不匹配** `/shutdown-drain`。
匹配不上的请求一样是 404 `route_not_found`、访问日志里一样是 `response_flags: NR`
和 `upstream_cluster: null` —— 跟"代理坏了"长得一模一样。所以两条请求都打在
`/shutdown/drain` 和 `/shutdown/timeout` 上（见[坑 42](pitfalls.md)）。

三个设置值本身也要能在代理的 Deployment 里找到（`--drain-timeout=20s` 之类），
否则"排空超时是 20 秒"就只是用例自己的一句话。

**T97 合网关**。`mergeGateways: true` 让同一个 GatewayClass 下的所有 Gateway
共用**一份**代理资源（一个 Deployment、一个 Service），Service 把每个 Gateway 的
listener 都开出来。

这个设置挂在 **GatewayClass 级别的 EnvoyProxy** 上（不是 Gateway 上），所以这个
用例得自带一个 GatewayClass —— POC 主网关那个类已经有二十来个网关了，把它们全
合起来是另一回事。

合并之后 listener 的 **(端口, 协议, 主机名)** 三元组必须唯一。清单里故意放了
两个都用 8105 端口的 Gateway：**较新的那个**（按创建时间）被拒。被拒的那个
Gateway 的状态是 `Accepted=False`（原因 `ListenersNotValid`），而它的 listener
上**没有** `Accepted` 条件 —— Envoy Gateway 在 listener 上报的是
`Conflicted=True`（原因 `HostnameConflict`）加上 `Programmed=False`（原因
`Invalid`）。所以读状态不能只看 `Accepted`：没有这个条件**不等于**"还没定"，
它恰恰是"被拒了"的说法。用例断言的是"两个里恰好一个被接受、一个被拒"，而不是
指定是哪一个 —— 创建时间只有秒级精度，钉死赢家反而脆。

**T98 合后端**。Envoy Gateway 默认**一条路由规则一个 cluster**：两条路由指向同一
个后端，就是两个 cluster、两套连接池、两套统计、两份健康检查。
`mergeBackends` 让指向同一个后端的路由共用一个 cluster。

跟合网关一样，这个设置挂在 **GatewayClass 级别的 EnvoyProxy** 上，而且只要
**写出这个字段**就算打开（空对象 `{}` 就够）。它只管路由自己的 backendRef：镜像
路由（RequestMirror）、SecurityPolicy / EnvoyExtensionPolicy 里的外部服务一律
不合并。

数 cluster 有个坑：**cluster 的名字里没有后端的名字**，只有
`httproute/<ns>/<route>/rule/<n>`。所以用例不去数名字，而是去 config_dump 的
**端点段**里数"指向这个后端 Pod 地址的 cluster 有几个"。端点段要**显式要**才有
（`/config_dump?include_eds`），默认的 dump 里没有端点，每个 cluster 看起来都是
空的。对照组是同样两条路由、但网关类上没有这个设置的另一个网关类 —— 唯一的差别
就是那个设置。

## 后端的 SNI、CORS 剩下的字段、认证服务没了和按标签挂策略

这一批（T99–T102）是两个 CRD 的收尾：`Backend` 剩下 `tls.sni`，`SecurityPolicy`
剩下 CORS 的三个字段和 `extAuth.failOpen`，外加一个跨 CRD 的通用字段 ——
`targetSelectors`。

**SNI 有三个来源**（T99）。`Backend.spec.tls` 里可以写死一个名字
（`sni: poc-sni.example.com`），也可以让它跟着 endpoint 的主机名走
（`autoSNIFromEndpointHostname: true`），两个**互斥**。都不写的时候，Envoy
Gateway 让 Envoy 用**下游的 Host 头**当 SNI —— 也就是客户端访问网关用的那个
名字，对着一个按 Service DNS 名字签的证书来说是错的（这也是
`autoSNIFromEndpointHostname` 存在的理由）。网关是拿**握手时用的那个名字**去
核对后端证书的，所以那张证书得**两个名字都带**。用例让后端把客户端给的 SNI
原样报出来（nginx 的 `$ssl_server_name`）：写死的那条路由报的是写死的名字，
跟着 endpoint 的那条报的是 endpoint 的主机名 —— 两条路由只差这一个设置。

**CORS 的正则要匹配整个来源**（T100）。`allowOriginRegexes` 里的正则要匹配
**整个** Origin，**端口也在里头**：`https://preview-123.example.com` 匹配，
`https://preview-123.example.com:8443` 不匹配。`allowCredentials: true` 和
来源 `"*"` 也不能一起用（规范如此），所以来源列表里写的是具体域名。

> **`exposeHeaders` 那一句原来是错的**（T135 实测修正）。原来这里写的是
> "`exposeHeaders` 只落在**实际请求**的响应上（`access-control-expose-headers`），
> **预检响应里没有这一条**"—— 那是**读 Envoy 源码推断出来的**，不是量出来的：
> T100 用例的断言只查了**实际请求**的响应，**没有查预检**。T135 量了预检：
> **两边都有** `access-control-expose-headers`，Envoy Gateway 手册给的预期预检
> 应答里也列着它（`access-control-expose-headers: x-header-3, x-header-4`）。

**`failOpen` 管的是"服务没了"，不是"服务说不"**（T101）。认证服务还在、它拒绝
这个请求的时候，两条路由**都是 403** —— `failOpen` 对此没有意见。它管的是
**认证服务调不通**的时候：`failOpen: false` 把请求拦下（状态码是
`statusOnError` 定的，默认 403；用例里把它设成 500，好跟"服务自己拒绝"的
403 区分开），`failOpen: true` 放行，请求照常到后端。跟 T68 一样，用例先等
认证服务的 **Service 没有端点**了再问那两条路由 —— 服务还在那儿的时候，它
的回答说明不了任何事。

**按标签挂策略**（T102）。四种策略都能用 `targetSelectors` 挂上去，不用点名
（`targetRefs`）：`group` 和 `kind` **都是必填**的（`kind` 没有默认值），
`matchLabels` 选中的是**路由**（HTTPRoute）。有一处例外：**ClientTrafficPolicy
配的是 listener，只能挂在 Gateway（或者 ListenerSet）上** —— 它的选择器挑的是
**网关**，效果出现在那个网关的路由上。四种策略各挑一条路由（标签 `poc-selector: selected`），
另一条路由（标签 `poc-selector: other`）是**对照**：同样的后端、同样的路径、
没有策略。

## 指向 Service 的后端、后端的协议、策略的合并

这一批（T103–T105）是两个 CRD 剩下的三个字段：`Backend.spec.type` 的
`KubernetesService`、`Backend.spec.appProtocols`，以及
`SecurityPolicy.spec.mergeType`。

**指向 Service 的后端，端点没有主机名**（T103）。`Backend.spec.type:
KubernetesService` 的意思是"端点就是这个 Service 的端点"：Envoy Gateway 从
EndpointSlice 里取端点 —— 和普通的 Service backendRef 一个路子 —— 所以端点是
**Pod 的 IP**，而 EndpointSlice 里那个主机名（Pod 的名字）**不往下传**。

这件事对 SNI 是要命的。`autoSNIFromEndpointHostname` 跟着**上游端点的主机名**
走，而一个只有 IP 的端点没有主机名 —— 没有名字可跟。API 服务器知道这件事，
**直接拒**：

```
KubernetesService type cannot use autoSNIFromEndpointHostname
```

用例问的就是这个（`kubectl apply --dry-run=server`）。剩下的是 Envoy 自己的
自动 SNI：后端开了 TLS、又没有自己的 SNI 的时候，Envoy Gateway 给 cluster 打开
`auto_sni`，Envoy 就拿**请求的 Host 头**当 SNI —— 客户端访问网关用的那个名字。
所以握手里的名字**既不是** Service 的 DNS 名字，**也不是** Pod 的名字，而是
网关的名字。断言分两步：后端报出来的 SNI 必须是请求的 Host（不能是后端 Service
的 DNS 名字），config dump 里那个端点的 `hostname` 必须是空的。

对照组是 FQDN endpoint：那里 endpoint 的主机名**就是** Service 的 DNS 名字，
SNI 也是它（自动 SNI 跟的就是这个名字）。两条路由只差"端点是怎么写的"这一处。

**`appProtocols` 压过 Service 端口的 `appProtocol`**（T104）。`Backend.spec.appProtocols`
声明上游说哪种协议，取值是 Backend CRD 自己的那套
（`gateway.envoyproxy.io/h2c|ws|wss`）；Kubernetes 那套写法
（`kubernetes.io/h2c|ws|wss`）是用在 **Service 端口**上的。手册里的那句话是
"Backend 的 `appProtocols` 优先于 Service 端口的 `appProtocol`"，所以两条规则得
分得开才有意义：

| 路由 | Backend 写的 | Service 端口写的 | 上游实际说的 |
|------|--------------|------------------|--------------|
| `/appproto-h2c` | `h2c` | `ws` | HTTP/2 —— **Backend 赢** |
| `/appproto-ws` | 没写 | `ws` | HTTP/1.1 —— **Service 赢** |
| `/appproto-service` | 没写 | `h2c` | HTTP/2 —— **Service 赢** |

后端是 conformance 的 echo 镜像：3001 端口只说 h2c，而且会**把不是 h2c 的请求
顶回来**（`400 Expected h2c request`）。所以上游说的是哪个版本不是猜的：h2c
端口要么回 200 并报出 `HTTP/2.0`，要么回 400。

**`mergeType` 是按字段并的**（T105）。路由上的策略和它的 Gateway 上的策略是给同
一条路由的两份策略；默认最具体的那份说了算，Gateway 那份**对这条路由不算数**。
`mergeType` 说的是"把路由这份**并进**最近的那份父策略"：

- `StrategicMerge`：Kubernetes 的 strategic merge patch 语义
- `JSONMerge`：RFC 7396 的 JSON merge patch 语义

并的粒度是**字段**：父策略有、子策略没提的字段留着，子策略提了的字段赢。而
**列表不是合并，是整个换掉** —— CRD 的列表字段上没有 merge 策略标记，两种合并
类型在这点上是一样。用例用 CORS 的两个字段把这件事摊开：父策略给
`allowOrigins`，子策略给 `allowMethods`：

| 路由 | 策略 | 合并结果 | 预检响应 |
|------|------|----------|----------|
| `/t105/parent` | 只有网关那份 | 来源=父策略的，方法=`GET` | `allow-origin` 有，`allow-methods` 里**没有** POST |
| `/t105/strategic` | `mergeType: StrategicMerge` | 来源=父策略的，方法=子策略的 | 两个都有 |
| `/t105/json` | `mergeType: JSONMerge` | 同上 | 两个都有 |
| `/t105/plain` | 没写 `mergeType` | **只有**子策略的（来源没了） | **没有** `allow-origin`，方法还是子策略的 |

最后一行值得多说一句：父策略的来源没了之后，CORS 过滤器**照样应答**这个预检
（Envoy Gateway 把 `forwardNotMatchingPreflights` 设成了 false），只是应答里
**不写** `access-control-allow-origin` —— 没有来源被允许。方法的头还在，因为那是
这条路由自己那份策略写的。

`Replace` **不是**合法的合并类型 —— API 服务器有一条 CEL 规则挡着它
（"Replace is not a valid MergeType for SecurityPolicy"）；`mergeType` 也只能写在
**指向路由**的策略上，不能写在指向网关的那份上（"mergeType can only be used with
xRoute targets"）。两条都是用例直接拿 `kubectl apply --dry-run=server` 问 API
服务器的。

## 网关 API 的元数据：这份配置是从哪个对象来的

Envoy Gateway 在把 Gateway API 的资源翻译成 xDS 的时候，给翻译出来的每个资源
**加一份元数据**：它是从哪个 Gateway API 对象来的（kind / name / namespace /
sectionName），以及那个对象上带 `gateway.envoyproxy.io/` 前缀的注解。

这在 Ingress 世界没有对应物 —— nginx 不会说"这条配置是从哪个 Ingress 来的"。
手册（[Gateway API Metadata](https://gateway.envoyproxy.io/docs/tasks/observability/gateway-api-metadata/)）
说它在 `metadata.filter_metadata.envoy-gateway.resources` 下；实测它住在 xDS 资源
自己的 `metadata` 里（**静态**元数据），而且**有两个键**：`resources`（来源）和
`policies`（挂在它上面的策略）：

```json
"metadata": {"filter_metadata": {"envoy-gateway": {
    "resources": [{"kind": "HTTPRoute", "name": "eg-poc-metadata", "namespace": "eg-poc",
                   "annotations": {"poc-metadata": "poc"}}],
    "policies":  [{"kind": "BackendTrafficPolicy", "name": "eg-poc-metadata", "namespace": "eg-poc"}]
}}}
```

实测出来的四件事：

**一、只有带 `gateway.envoyproxy.io/` 前缀的注解进得来。** 路由上给了两个注解，
元数据里只有带前缀的那个：

| 路由上的注解 | 在元数据里？ |
|---|---|
| `gateway.envoyproxy.io/poc-metadata: poc` | **在** |
| `poc.example.com/not-prefixed: poc` | 不在 |

**二、来源在三个地方各写了一遍。** 路由那条规则（cluster）和路由的 match 上都
写着来源（kind / name / namespace 一样），**策略只在 match 上** —— cluster 不带
策略：

| 地方 | 来源 | 策略 |
|---|---|---|
| cluster（`httproute/eg-poc/eg-poc-metadata/rule/0`） | 有 | **没有** |
| 路由的 match | 有 | **有** |

**三、sectionName 只有 listener 有。** listener 的来源挂在**路由配置的虚拟主机**
上，它的 sectionName 就是 listener 的名字；同一个网关的另一个 listener 有自己的
sectionName：

| 虚拟主机 | 来源的 sectionName |
|---|---|
| `eg-poc/eg-poc/http/*` | `http` |
| `eg-poc/eg-poc/grpc/*` | `grpc` |

**四、路由的来源里没有 sectionName。** 哪怕这条路由的 `parentRefs` 明确写了
`sectionName: http`，它的来源里也**没有**这个字段 —— 手册里说的 "when
applicable" 在 v1.10.1 的实现上就是"listener 才 applicable"。

## 标准 API 的 CORS 过滤器：路由级的赢过策略级的

CORS 有**两种**写法：

| 写法 | 在哪儿 | 是谁定义的 |
|---|---|---|
| `HTTPRoute.spec.rules[].filters[]` 里的 `type: CORS` | 路由自己的过滤器 | Gateway API —— **标准**通道 |
| `SecurityPolicy.spec.cors` | 策略 | Envoy Gateway 的扩展 |

**这个过滤器是标准通道的新成员**（用例 T135 顺带记一笔）。Gateway API 的
`HTTPRouteFilter` 类型枚举里，`CORS` **从 v1.5.0 才进标准通道的 CRD**：v1.3.0、
v1.4.0 的标准 CRD 里没有它（只有实验通道的 CRD 有），v1.5.0、v1.6.0 的标准 CRD
里才有。也就是说，**光装标准通道的 Gateway API 就自带 CORS 过滤器**，不必用
Envoy Gateway 的扩展。（这个仓库里装的是 Gateway API **v1.6.1**，它标准 CRD
里 `filters[].type` 的枚举是 `RequestHeaderModifier, ResponseHeaderModifier,
RequestMirror, RequestRedirect, URLRewrite, ExtensionRef, CORS, ExternalAuth`。）

**两种写法不是一回事 —— 字段不一样**：

| 字段 | 标准过滤器 | SecurityPolicy |
|---|---|---|
| `allowCredentials` | 有 | 有 |
| `allowOrigins` / `allowMethods` / `allowHeaders` / `exposeHeaders` | 有 | 有 |
| `maxAge` | **整数**（秒；最小 1，默认 5） | **时长**（`"222s"`） |
| `allowOriginRegexes` | **没有** | 有 |

两条都是**准入层**就分出来的，API 服务器**根本不收**：

- `maxAge: 111s` 写进标准过滤器 →
  `spec.rules[0].filters[0].cors.maxAge in body must be of type integer`；
- `allowOriginRegexes` 写进标准过滤器 →
  `strict decoding error: unknown field "spec.rules[0].filters[0].cors.allowOriginRegexes"`。

标准过滤器要"一批来源"用的是**通配**（`allowOrigins: ["http://*.foo.com"]`，
主机名里的 `*`），**不是正则** —— 正则是 SecurityPolicy 那边独有的。

**同一条路由上两种都写了，谁赢？路由级的赢，而且是整个赢，不是合并。**

Envoy Gateway 的[CORS 手册](https://gateway.envoyproxy.io/docs/tasks/security/cors/)
把两种写法摆成**二选一**（"Alternatively, you can configure CORS using the
Gateway API's HTTPCORSFilter"），**没有说**同时写会怎么样，所以用例自己量：三条
路由，三份配置，而且两份配置**每个字段都不同**（来源、方法、请求头、暴露头、
max age），这样应答里的每一个头都能说出网关用的是哪一份。

| 路由 | 写的什么 | 应答里的来源 | 方法 | max age |
|---|---|---|---|---|
| `eg-poc-cors-standard` | 只有标准过滤器 | `https://std.example.com` | `GET, POST` | `111` |
| `eg-poc-cors-both` | 标准过滤器 **+** SecurityPolicy | `https://std.example.com` | `GET` | `111` |
| `eg-poc-cors-policy` | 只有 SecurityPolicy（**对照组**） | `https://policy.example.com` | `PUT` | `222` |

中间那条是关键：**全是路由级那份的** —— 策略那份**一个字段都没进去**：策略的
来源 `https://policy.example.com` **不被允许**（应答里没有
`access-control-allow-origin`），策略的方法 `PUT`、请求头 `x-policy-header`、
暴露头 `x-policy-exposed`、max age `222` **一个都不在**。

对照组也是必需的：没有它，"策略被扔掉了"和"策略本来就是坏的"分不开。

**数据面里是同一件事**：listener 的过滤器链里只有**一个**
`envoy.filters.http.cors`，路由的 CORS 设置住在路由自己的
`typed_per_filter_config["envoy.filters.http.cors"]` 里。`eg-poc-cors-both` 的
`CorsPolicy` 里**只有路由级那份**（来源 `https://std.example.com`、方法 `GET`、
max age `111`），策略的一个字段都没有；`eg-poc-cors-policy` 的 `CorsPolicy` 里
才是策略的那一份（来源 `https://policy.example.com`、方法 `PUT`、max age `222`）。

**被盖掉的那份策略一声不吭**：它的状态还是 `Accepted=True`（"Policy has been
accepted."），**没有 `Warning` 条件** —— 控制面**不提**它被路由级的过滤器盖掉
了。想知道自己被盖掉，只能自己去看数据面。

## 扩展 API 覆盖情况（gateway.envoyproxy.io/v1alpha1）

Envoy Gateway v1.10.1 在 `gateway.envoyproxy.io/v1alpha1` 下装了**八个 CRD**
（文档里还列了一个 `EnvoyGateway`，那是控制面自己的配置资源，不是 CRD）。
这八个这里全都有用例，每个都跑在真的 Envoy 上：

| Kind | 干什么 | 用例 | 默认是否生效 |
|------|--------|------|--------------|
| `Backend` | 把后端从 `backendRefs` 里拿出来单独描述：动态解析地址、CA 校验、mTLS、故障转移、回环地址防护、**SNI**（写死的名字 / 跟着 endpoint 的主机名走）、**指向 Service 的端点**（`type: KubernetesService`）、**后端的协议**（`appProtocols`） | T36、T37、T41、T42、T82、T99、T103、T104 | 否，要开 `enableBackend` |
| `BackendTrafficPolicy` | 后端侧策略：超时、重试（每次尝试的时限、触发条件）、一致性哈希、健康检查（主动/被动）、限流（本地/全局）、熔断阈值、故障注入、压缩、限带宽、请求缓冲、PROXY 协议、**路由方式**（ClusterIP 还是 Pod）、**上游协议**、**预连接**、**准入控制**、**按标签挂** | T32、T33、T34、T37、T38、T39、T47、T48、T49、T53、T58、T59、T75、T76、T77、T78、T79、T88、T89、T90、T91、T102 | 是 |
| `ClientTrafficPolicy` | 连接侧策略：还原真实客户端 IP、路径规范化（转义斜杠、相邻斜杠）、下游 PROXY 协议、请求头处理、客户端证书头、**客户端侧超时**、连接数上限、`:scheme`、**按标签挂**（只能挂 Gateway/ListenerSet） | T51、T52、T73、T74、T83、T84、T85、T86、T87、T102 | 是 |
| `EnvoyExtensionPolicy` | 把扩展装进数据面：Lua（含 filter context）、Wasm、extProc（含影子模式）、**按标签挂** | T44、T45、T46、T60、T68、T94、T95、T102 | 是（Lua 另需 `enableLua`） |
| `EnvoyPatchPolicy` | 逃生舱：直接对生成的 xDS 打 JSON Patch | T66 | 否，要开 `enableEnvoyPatchPolicy` |
| `EnvoyProxy` | 数据面基础设施与可观测性：Service 类型、副本数、工作线程数（`concurrency`）、访问日志格式、Prometheus 指标；外加**过滤器顺序**（`filterOrder`）、**Lua 校验级别**（`lua.validationType`）、**优雅退出**（`shutdown`）、**合网关**（`mergeGateways`）、**合后端**（`mergeBackends`） | T03、T04、T05、T16、T17、T18、T26、T76、T80、T81、T96、T97、T98 | 是 |
| `HTTPRouteFilter` | 标准 API 装不下的过滤器：直接应答、gRPC 转码、注入凭据、正则改路径、**改写 Host**、**按优先级做故障转移**、**按 cookie 匹配** | T30、T54、T55、T61、T62、T63、T65、T92、T93、T110 | 是 |
| `SecurityPolicy` | 认证与授权：basicAuth、CORS（**凭据、暴露的头、来源正则**）、外部认证（**服务没了怎么办**）、API key、JWT、授权规则、CSRF 防护、**按标签挂**、**和父策略合并**（`mergeType`） | T28、T29、T40、T69、T70、T71、T72、T100、T101、T102、T105 | 是 |

每条用例的对象由哪个清单文件部署，见 [manifests.md](manifests.md) 的「按用例查」那张表。

`config.envoyGateway.extensionApis` 下一共六个开关（v1.10.1）：

| 开关 | 默认 | 管什么 | 这个 POC |
|------|------|--------|-----------|
| `enableBackend` | 关 | reconcile `Backend` 资源 | 开（T36、T37、T41、T42、T99） |
| `enableEnvoyPatchPolicy` | 关 | reconcile `EnvoyPatchPolicy` 资源 | 开（T66） |
| `enableExtensionBackends` | 关 | `EnvoyExtensionPolicy.spec.backends` 里的 HTTP callout 依赖 | 开（T45 的 Lua 回调后端） |
| `enableLua` | 关 | Lua 类型的 `EnvoyExtensionPolicy` | 开（T44、T45） |
| `disableLua` | 关 | 已废弃，跟 `enableLua` 互斥 | 不用 |
| `enableSDSSecretRef` | 关 | listener 的 `tls.certificateRefs` 指向 `type: gateway.envoyproxy.io/sds` 的 Secret 时，让 Envoy 自己去外部 SDS 服务器取证书 | 开（T67） |

这个 POC 用到的五个在装控制面时打开（`tests/e2e/common/install-envoy-gateway.sh`）：

```bash
--set config.envoyGateway.extensionApis.enableBackend=true
--set config.envoyGateway.extensionApis.enableEnvoyPatchPolicy=true
--set config.envoyGateway.extensionApis.enableLua=true
--set config.envoyGateway.extensionApis.enableExtensionBackends=true
--set config.envoyGateway.extensionApis.enableSDSSecretRef=true
```

没开的话资源不会被 reconcile —— 现象是"资源被 API server 接受了，但一点效果
都没有"，不看控制面日志很难发现。

几点值得单独说的：

- `EnvoyProxy` 是靠 GatewayClass 的 `parametersRef` 引进来的，所以它坏了
  最先反映在 **T03**（GatewayClass 不 Accepted）而不是代理本身；
  **T26** 之所以能"替换代理 Pod 期间零失败"，靠的是里面的 `replicas: 2`
  （EG 默认是 1），**T17/T18** 查的则是 `telemetry` 那段配置生效后的结果。
- `Backend` 和 `BackendTrafficPolicy` 经常一起出现（T37 的故障转移就是
  `Backend.fallback` 配 `BackendTrafficPolicy.healthCheck`）。
- `HTTPRouteFilter` 只覆盖标准 API 装不下的那部分：直接应答、gRPC 转码、
  注入凭据、正则改路径、**改写 Host**（T92）、**按优先级做故障转移**（T93）、
  **按 cookie 匹配**（T110）。
  响应头改写（T31）和整条路径替换（T64）走的是标准
  `ResponseHeaderModifier` / `ReplaceFullPath`，**不是**这个 CRD。
