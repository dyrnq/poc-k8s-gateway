# poc-k8s-gateway — Envoy Gateway on Kubernetes 完整 POC 验证

[![Envoy Gateway POC](https://github.com/dyrnq/poc-k8s-gateway/actions/workflows/envoy-gateway-poc.yml/badge.svg)](https://github.com/dyrnq/poc-k8s-gateway/actions/workflows/envoy-gateway-poc.yml)

在真实的 Kubernetes 集群（k3s）上部署 **Envoy Gateway**，并用 130 条断言把
Gateway API 的核心能力逐条验证一遍；另有一个作业跑官方 Gateway API
conformance 套件。整条流水线约 2-3 分钟跑完。

CI 流水线每次运行都新建一个一次性的 k3s 集群，安装控制面，跑完整验证
矩阵，失败时导出状态快照，最后清理干净。

```
┌──────────────┐   helm install    ┌───────────────────┐
│  k3s (CI)    │ ────────────────► │  Envoy Gateway    │  控制面
│  一次性集群   │                   │  (controller)     │
└──────┬───────┘                   └─────────┬─────────┘
       │                                     │ xDS
       │ apply manifests                     ▼
       │                            ┌───────────────────┐
       │                            │  Envoy Proxy      │  数据面
       │                            │  (Deployment)     │
       │                            └─────────┬─────────┘
       │                                      │ HTTP
       ▼                                      ▼
┌────────────────────────────────────────────────────────────┐
│  GatewayClass ── Gateway ── HTTPRoute ──► echo-v1/echo-v2   │
│                                      └──► echo-hdr (反射)  │
└────────────────────────────────────────────────────────────┘
```

---

## 目录结构

```
.github/
  actions/setup-k3s-test-env/action.yml   安装 k3s + kubeconfig + helm（复合动作）
  actions/upload-log-on-failure/action.yml 失败时上传日志
  workflows/envoy-gateway-poc.yml          主 CI 流水线
scripts/
  run-poc.sh                               本地跑完整 POC（可选自动装 k3s）
tests/
  unit/
    run.sh                                 离线单元测试（不需要集群）
    test_wait_helpers.sh                   Gateway API 状态解析
    test_request_helpers.sh                响应体/状态码拆分
    test_timeout_helpers.sh                计数器求和 / config_dump 里取路由
  e2e/
    common/
      install-k3s.sh           安装固定版本 k3s，写入 kubeconfig
      install-helm.sh          安装固定版本 helm（装到 ~/.local/bin，免 sudo）
      install-envoy-gateway.sh 安装 Envoy Gateway（Helm chart / release manifest）
      wait-for-gateway.sh      Gateway API 状态等待与地址解析
      gateway-dump-failure.sh  失败时导出状态、Envoy 日志、config_dump
      ci-cleanup.sh            清理 namespace 与 Helm release
    gateway/
      poc.sh                   验证矩阵（setup + validate 两个阶段）
      manifests/               Gateway API / Envoy Gateway 资源
      sds-server/              T67 的 SDS 服务器（Go，CI 里编译成镜像）
```

---

## 快速开始

### CI（GitHub Actions）

推送或提 PR 即自动触发（`.github/workflows/envoy-gateway-poc.yml`）：

1. `tests/unit/run.sh` → 离线单元测试（秒级反馈，不需要集群）
2. `.github/actions/setup-k3s-test-env` → 安装 k3s `v1.36.5+k3s1`、写
   kubeconfig 到 `/tmp/kubeconfig` 和 `~/.kube/config`、安装 helm `v3.22.1`
3. `install-envoy-gateway.sh` → `helm install eg oci://docker.io/envoyproxy/gateway-helm
   --version v1.10.1 -n envoy-gateway-system --create-namespace`，等待 controller Available
   与全部 CRD Established
4. `poc.sh all` → apply 清单、等待 Gateway Programmed、跑 130 条断言
5. `always()` 导出状态快照 + 访问日志 + Envoy config_dump（artifact）
6. `always()` 删除 namespace 与 Helm release

也可以手动触发并指定版本：

```bash
gh workflow run envoy-gateway-poc.yml -f eg_version=v1.10.1
```

### Gateway API conformance

单独的 workflow `gateway-api-conformance.yml` 跑 **官方 Gateway API
conformance 套件**：

```bash
git clone --depth 1 --branch v1.6.1 https://github.com/kubernetes-sigs/gateway-api.git
cd gateway-api && go test ./conformance -run TestConformance -args \
    --gateway-class=eg-poc --organization=dyrnq --report-output=conformance-report.yaml
```

- 单独成作业是有意的：套件会自己建 Gateway / Route / echo 后端，耗时也远
  超过 POC 矩阵——一条 conformance 用例挂掉不应该掩盖 POC 的结果，反过来也一样
- Gateway API 版本跟着 Envoy Gateway 走（v1.10.1 → Gateway API v1.6.1），
  见上面那张兼容矩阵
- `--allow-crds-mismatch`：Envoy Gateway 装的是 experimental 通道的 CRD，
  与套件默认的 standard 通道不一致，这个开关让通道差异不至于直接判失败
- 报告作为 artifact 上传（`gateway-api-conformance-report`）

### 本地

只跑离线单元测试：

```bash
bash tests/unit/run.sh
```

对已有集群：

对已有集群：

```bash
scripts/run-poc.sh
```

在当前机器上起一个一次性 k3s 集群（需要 root）：

```bash
sudo -E scripts/run-poc.sh --install-k3s
```

常用参数：`--kubeconfig PATH`、`--eg-version v1.10.1`、`--keep`（保留现场不清理）。

---

## 验证矩阵

`tests/e2e/gateway/poc.sh` 中每个用例独立记录结果，**任何一条失败都不会中断**，
最后统一输出 `PASS/FAIL` 汇总，退出码非 0 表示存在失败。

| # | 用例 | 验证了什么 |
|---|------|-----------|
| T01 | cluster node is Ready | 集群节点就绪（k3s 安装成功） |
| T02 | Envoy Gateway controller is Available | 控制面 Deployment 可用 |
| T03 | GatewayClass is Accepted | `status.conditions[Accepted]=True` |
| T04 | Gateway is Programmed | `Programmed=True` **且每个 listener 都 Programmed**，并拿到地址 |
| T05 | Envoy proxy fleet is ready | 数据面 Deployment 有 ready 副本 |
| T06 | HTTPRoutes are Accepted | 两条 HTTPRoute 均 `Accepted=True` + `ResolvedRefs=True` |
| T07 | path prefix routing | `/v1` → backend-v1，`/v2` → backend-v2 |
| T08 | header match routing | `/hdr` + `x-route: v2` → backend-v2，否则 → backend-v1（规则优先级） |
| T09 | weighted traffic split | `/split` 100 次请求，v1/v2 均分（容差 ±20%） |
| T10 | hostname routing | `Host: v2.example.com` → backend-v2；其它 Host → 404 |
| T11 | URLRewrite filter | `/rewrite` 到达后端时路径已被改写成 `/v1` |
| T12 | request header propagation | 自定义头 `x-probe` 原样到达后端 |
| T13 | RequestRedirect filter | `/old` 返回 301 且 `Location: /v1` |
| T14 | unmatched path returns 404 | 无匹配规则 → 404（未被兜底路由吞掉） |
| T15 | HTTPS listener | 443 端口 TLS 终止后 200（自签证书，`curl -k`） |
| T16 | external LoadBalancer access | 集群外经 k3s ServiceLB 主机端口访问 80/443 均 200 |
| T17 | Envoy access log emitted | Envoy stdout 日志里能查到该请求的访问日志 |
| T18 | Envoy Prometheus metrics | admin 口 `/stats/prometheus` 有请求计数器 |
| T19 | backend down returns 503 | 后端缩容到 0 → Envoy 返回 503（no healthy upstream） |
| T20 | backend recovery returns 200 | 后端扩容回来 → 恢复 200 |
| T21 | TCP payload round-trips | TCP 负载经 Envoy 原样回到客户端（TCPRoute，L4 代理） |
| T22 | TCP cluster has both replicas | Envoy 为 TCPRoute 建了 L4 cluster，两个副本都是 endpoint |
| T23 | TCP external LoadBalancer access | 集群外经 k3s ServiceLB 主机端口的 TCP 回环 |
| T24 | gRPC call routed (GRPCRoute) | gRPC 调用按 method 匹配路由到 v1 后端；兜底规则指向 v2，响应里的 Pod 名证明命中的是 method 匹配那条 |
| T25 | TLS passthrough (TLSRoute) | TLS 透传：Envoy 按 SNI 选路，密文原样转发给后端由其终止 TLS |
| T26 | proxy rollout without traffic loss | 逐个替换 Envoy 代理 Pod，全程 150 个请求零失败，Pod UID 确实变了 |
| T27 | control plane restart self-heals | 删掉 Envoy Gateway 控制面 Pod，Gateway 重新 Programmed，流量恢复 |
| T28 | basic auth enforced (SecurityPolicy) | `SecurityPolicy` 的 basicAuth：没凭据 → 401，带凭据 → 200 |
| T29 | CORS enforced (SecurityPolicy) | `SecurityPolicy` 的 CORS：带 Origin 的请求放行并回 CORS 头，预检请求由网关直接应答 |
| T30 | direct response (HTTPRouteFilter) | `HTTPRoute` 的 directResponse 过滤器：不碰后端，由网关自己应答 |
| T31 | response headers modified (filter) | 响应头改写过滤器：后端返回的头被网关改写/追加 |
| T32 | request timeout (BackendTrafficPolicy) | 后端要 5s、策略限 1s → 约 1s 后网关自己超时 |
| T33 | retry on 5xx (BackendTrafficPolicy) | 后端先返 5xx，策略重试 → 最终 200 |
| T34 | consistent hash (BackendTrafficPolicy) | 一致性哈希：同一个会话标识总是落到同一个后端副本 |
| T35 | backend TLS validated (BackendTLSPolicy) | `BackendTLSPolicy`：CA 对得上 → 200，对不上 → 握手被拒 |
| T36 | insecureSkipVerify (Backend CRD) | Backend CRD 的 `insecureSkipVerify`（nginx 的 `proxy_ssl_verify off`）：自签证书也认；换成不对的 CA 则被拒 |
| T37 | failover on unhealthy backend | Backend 的 fallback + 主动健康检查：主后端不健康时请求落到备用后端 |
| T38 | consistent hash by cookie | 按 cookie 的一致性哈希：同一个 cookie 落到同一个副本 |
| T39 | upstream error replaced | `BackendTrafficPolicy` 的 responseOverride：上游 503 被换成 418，正常响应不受影响 |
| T40 | external auth (extAuth) | `SecurityPolicy` 的 extAuth（nginx 的 `auth_request`）：放行与否由外部认证服务决定 |
| T41 | upstream from Host header | Backend CRD 的 DynamicResolver：上游地址从请求的 Host 头取 |
| T42 | mTLS to the backend | 网关向上游出示客户端证书（`Backend.spec.tls.clientCertificateRef`）；后端要求证书，不带就握手失败 |
| T43 | client certificate required | 网关要求客户端出示证书（Gateway API 的 frontend validation，nginx 的 `ssl_verify_client on`） |
| T44 | Lua filter (EnvoyExtensionPolicy) | `EnvoyExtensionPolicy` 把一段 Lua 脚本装进数据面：脚本在请求和响应两个方向上都留下标记 |
| T45 | Lua filter calls a backend | Lua 脚本回调一个 lookup 服务问"这请求能过吗"，并按答复放行或自己回 403 |
| T46 | external processing (extProc) | 请求和响应被交给一个外部 gRPC 服务，它看到的请求路径和它改过的头都生效 |
| T47 | rate limit (BackendTrafficPolicy) | 令牌桶限流：窗口内前几个请求放行、其余 429；不带租户头的请求不受限 |
| T48 | circuit breaker (BackendTrafficPolicy) | 熔断：超出并发上限的请求立刻被拒（503），而不是排队等慢后端 |
| T49 | fault injection (BackendTrafficPolicy) | 故障注入：延迟两秒 / 直接以 503 中止，演练下游的降级逻辑 |
| T50 | cross-namespace reference (ReferenceGrant) | 跨 namespace 引用后端：被 ReferenceGrant 点名的可以引，没点名的被拒 |
| T51 | client IP detection (ClientTrafficPolicy) | 用 X-Forwarded-For 还原真实客户端 IP，且不再往转发出去的头里追加对端地址 |
| T52 | path normalization (ClientTrafficPolicy) | 转义斜杠（%2F）直接拒掉，相邻斜杠合并掉 |
| T53 | PROXY protocol (BackendTrafficPolicy) | 网关用 PROXY 协议把客户端地址告诉后端（nginx 的 `proxy_protocol` 对标） |
| T54 | gRPC JSON transcoder (HTTPRouteFilter) | JSON 请求转成 gRPC 调下游、答复再转回 JSON（nginx 做不到） |
| T55 | credential injection (HTTPRouteFilter) | 网关在转发前给请求注入凭据，调用方自己不用管 |
| T56 | traffic mirroring (RequestMirror) | 请求照常服务，同时复制一份给另一个后端 |
| T57 | session persistence (HTTPRoute) | 标准 Gateway API 的会话保持：同一个 cookie 总是落到同一个后端 |
| T58 | bandwidth limit (BackendTrafficPolicy) | 限后端传输的带宽（nginx 的 `limit_rate` 对标） |
| T59 | response compression (BackendTrafficPolicy) | 按客户端的 Accept-Encoding 压缩响应（nginx 的 `gzip` 对标） |
| T60 | Wasm extension (EnvoyExtensionPolicy) | 装一个 Wasm 插件进数据面（扩展 API 里唯一有沙箱的那种） |
| T61 | RewritePath (path regex rewrite) | 用正则改写路径：`/api/users/42` → `/v2/users/42`（SCG `RewritePath` 对标） |
| T62 | StripPrefix (URLRewrite / regex) | 剥掉开头的一段（标准 API）或两段（正则）路径段（SCG `StripPrefix` 对标） |
| T63 | PrefixPath (URLRewrite / regex) | 给路径换上/加上前缀（SCG `PrefixPath` 对标） |
| T64 | SetPath (ReplaceFullPath) | 整条路径换成一个固定值，原路径一点不留（SCG `SetPath` 对标） |
| T65 | StripContextPath (path regex) | 按位置砍掉第一段，路由并不知道那一段叫什么（SCG `StripContextPath` 对标） |
| T66 | EnvoyPatchPolicy (xDS JSON patch) | 直接改 Envoy Gateway 生成出来的 xDS：给一个专属 listener 的响应加上补丁加进去的头 |
| T67 | SDS certificate from an external server | 证书不从 Kubernetes 来：Envoy 自己去外部 SDS 服务器取；取到的就是那台服务器手上那张，换证书不用重启代理 |
| T68 | extProc without the processor (failOpen) | 外部处理器被下线：一条路由放行（`failOpen`），一条路由拦下（`statusOnError`）。处理器**真的没了**才算数（Service 的端点空了），拦下的那条路由要**重试到它被拦**为止 —— 干净的关闭不是错误 |
| T69 | API key enforced (SecurityPolicy) | API key 认证：没带、带错都拒；带对了放行，而且只有客户端 id 到达后端（`x-api-client`），key 本身被剥掉 |
| T70 | JWT enforced (SecurityPolicy) | JWT 认证：签名对着 ConfigMap 里的 JWKS 验（`localJWKS`，不联网取）；没带 token、拿别的 key 签的 token 都拒，对了才放行，`sub` 声明转发到 `x-jwt-sub` |
| T71 | authorization rules (SecurityPolicy) | `SecurityPolicy` 的 `authorization`：读一律放行，写只放行一个团队（按请求头匹配），其余 403；规则按顺序比对，**第一条命中的说了算** |
| T72 | CSRF protection (SecurityPolicy) | `SecurityPolicy` 的 `csrf`：改写类请求（POST 等）的 `Origin` 既不是本站也不在白名单里 → 403；GET 一律放行 |
| T73 | downstream PROXY protocol (ClientTrafficPolicy) | 下游方向的 PROXY 协议：四层负载均衡器把真实客户端地址写进 PROXY 头，网关从里面取出来放进 `X-Forwarded-For`；不带 PROXY 头的请求在"必须要"的 listener 上被掐掉，在"可带可不带"的 listener 上照常放行 |
| T74 | request header handling (ClientTrafficPolicy) | `ClientTrafficPolicy.spec.headers`：头名带下划线的放行还是拒绝、客户端的 `X-Request-ID` 留不留、Envoy 自己的 `x-envoy-*` 头发不发、Host 末尾的点去不去、请求头超限回 431 |
| T75 | passive health check (BackendTrafficPolicy) | 被动健康检查（异常点检测）：后端连续返 5xx 就把它从负载均衡里摘出去，过一会儿再放回来 |
| T76 | circuit breaker thresholds (BackendTrafficPolicy) | 熔断阈值：`maxConnections`（对后端开几条连接）和 `maxPendingRequests`（几个请求可以排队等连接），队列满了就立刻被拒 |
| T77 | retry timeout and trigger (BackendTrafficPolicy) | 重试的两个边角：每次尝试自己的时限（超时回 504）和到底什么算"值得重试"（409 只有 `retriable-4xx` 认） |
| T78 | global rate limit (BackendTrafficPolicy) | 全局限流：计数器放在 Redis 里，**所有副本共用一份预算**（本地限流是每个副本各算各的）；超预算的请求回 429，响应头带 `x-ratelimit-remaining: 0`（注意**没有** `x-envoy-ratelimited`） |
| T79 | request buffer limit (BackendTrafficPolicy) | 请求缓冲上限：`BufferAndLimit` 先把整个 body 收下来再转发，超限回 413；`LimitOnly` 只抬高缓冲上限、自己不缓存 body，body 直接流给后端 |
| T80 | filter order (EnvoyProxy) | 过滤器顺序（`EnvoyProxy.spec.filterOrder`）：默认顺序里**故障注入在 CORS 之前**，所以预检请求被注入的 503 掐掉；把 CORS 挪到故障注入前面，预检就有人答了（200），普通请求照样撞上注入的故障（503） |
| T81 | Lua validation level (EnvoyProxy) | Lua 校验级别（`EnvoyProxy.spec.lua.validationType`）：`Strict`（默认）下控制面**把脚本在沙箱里跑一遍**，用了沙箱抹掉的函数的脚本在那里就被拒了（策略 `Accepted=False` / `reason=Invalid`），根本进不了数据面，挂在它上面的路由直接 500；`InsecureSyntax` 只查语法，同一个脚本直接下发到代理里跑 |
| T82 | loopback Host denied (DynamicResolver) | Backend CRD 的 DynamicResolver：Host 头指向回环地址（`localhost` / `127.0.0.1` / `::1`）时网关直接拒（403）；同一条路由的正常 Host 照常走 |
| T83 | client-side timeouts (ClientTrafficPolicy) | 客户端侧的两个计时器：**请求头**要在这个时限内收齐（`requestHeadersReceivedTimeout`，从第一个字节开始算、最后一个字节到达就解除），**整个请求**（头 + body）要在这个时限内收齐（`requestReceivedTimeout`）。客户端只发一半就停住，网关到点自己断（408）；两个计时器各由各的计数器作证（`downstream_rq_header_timeout` / `downstream_rq_timeout`）。后端得**故意慢**（`?delay=30s`），不然它先答，408 根本轮不到 |
| T84 | connection limit (ClientTrafficPolicy) | 连接数上限（`connection.connectionLimit.value`）：监听器同时只接这么多条连接，超出的那条**在建连后就被关掉**（客户端连回应都收不到）；Envoy 的 `limited_connections` 计数器作证 |
| T85 | adjacent slashes (ClientTrafficPolicy) | 相邻斜杠的归一化：默认 `/headers//x` 会被并成 `/headers/x`（路由匹配和后端看到的都是合并后的）；`disableMergeSlashes: true` 之后原样送到后端 |
| T86 | request scheme (ClientTrafficPolicy) | `:scheme` 伪头：`Preserve`（默认）把客户端的 scheme 原样传下去，`MatchBackend` 改成**上游传输协议**（后端走 TLS 就是 `https`）。上游是 HTTP/1.1、没有伪头，所以看的是代理的访问日志里那个 scheme |
| T87 | x-forwarded-client-cert (ClientTrafficPolicy) | 客户端证书信息往下游带（`headers.xForwardedClientCert`）：`SanitizeSet` 把头换成证书的 Subject/Issuer；没有客户端证书的 listener（同一个网关的另一个监听器）这个头就是空的 |
| T88 | routing type (BackendTrafficPolicy) | 上游地址是 Service 的 **ClusterIP** 还是 **Pod IP**：`routingType: Endpoint`（默认）Envoy 直接找 Pod，`routingType: Service` 则连 ClusterIP、把挑 Pod 的活儿交给 kube-proxy。地址在代理的访问日志里（`upstream_host`） |
| T89 | upstream protocol (BackendTrafficPolicy) | 往上游用哪个 HTTP 版本：默认按 backendRef 走（Service 上的 `appProtocol: kubernetes.io/h2c` → 上游说 h2c）；`useClientProtocol: true` 则**跟着客户端**说 —— 客户端是 HTTP/1.1，后端的 h2c 端口就回一句 `400 Expected h2c request` |
| T90 | preconnect (BackendTrafficPolicy) | 预连接（`connection.preconnect.perEndpointPercent: 300`）：每条在途的流对应三条到后端的连接（一条在用、两条等着）。对照组那条路由只有一个连接。计数器得**在请求还在飞的时候**读 —— 比例是按在途的流算的 |
| T91 | admission control (BackendTrafficPolicy) | 按成功率概率拒：后端连续返 5xx 之后，网关自己开始拒（503）。两种 503 靠后端那个 `backend-5xx` 的响应体区分开，再加上过滤器自己的计数器 `admission_control.rq_rejected` |
| T92 | rewrite hostname (HTTPRouteFilter) | 往上游改写 Host（`urlRewrite.hostname`）：`Header` 型取请求头 `x-poc-host` 的值，`PathRegex` 型用正则从路径里算出来（`/tenant/acme/api` → `acme.example.internal`）。原始 Host 默认追加进 `X-Forwarded-Host`，`appendXForwardedHost: false` 之后那个头就没有了。跟 T24 区分：那是拿 Host **匹配**路由，这是把 Host **改掉** |
| T93 | backend priority (HTTPRouteFilter) | 同一条规则的两个 backendRef 靠优先级做故障转移（`backendPriority`）：0 是最高优先级，Envoy 先往**数字小的**发，健康度掉了才轮到数字大的。优先级只在高优先级的后端**不健康**时才有用，所以这条路由还挂了主动健康检查；没挂检查的对照路由永远走优先级 0 那个 |
| T94 | Lua filter context (EnvoyExtensionPolicy) | 控制面把一段 JSON 塞进 Lua 过滤器的 filter context，脚本用 `filterContext():get("greeting")` 取值 —— filter context 是个**包装对象**，用下标取值只会得到 nil |
| T95 | extProc shadow mode (EnvoyExtensionPolicy) | 影子模式（`shadowMode`）：外部处理器照样收到请求和响应，但它的答复**不生效** —— 它加的请求头后端看不到，它加的响应头客户端也看不到。处理器自己的日志证明它确实跑了 |
| T96 | graceful shutdown (EnvoyProxy) | 优雅退出（`EnvoyProxy.spec.shutdown`）：Pod 被删的时候，shutdown manager 把 listener 排空 —— **在飞的请求照样拿到 200**（连接是被排空的，不是被砍断的）；比排空超时还长的请求则被砍断，而且砍断的时间落在超时（20 秒）附近。"在飞"是从数据面看的（cluster 上的在飞请求），动手之前先确认路由配置还在数据面里、请求路径也真的匹配这条路由 |
| T97 | merged Gateways (EnvoyProxy) | 合网关（`EnvoyProxy.spec.mergeGateways`）：同一个 GatewayClass 下的所有 Gateway 共用**一份**代理资源（一个 Deployment、一个 Service），Service 把每个网关的 listener 都开出来。listener 的（端口, 协议, 主机名）三元组必须唯一 —— 清单里故意放了两个同端口的网关，**较新的那个被拒**（`Accepted=False`） |
| T98 | merged backends (EnvoyProxy) | 合后端（`EnvoyProxy.spec.mergeBackends`）：默认**一条路由规则一个 cluster**，两条路由指向同一个后端就是两个 cluster；开了这个设置之后它们共用一个。对照组是同样两条路由、但没有这个设置的另一个网关类 |
| T99 | backend SNI (Backend) | 网关连后端时用哪个名字做 SNI：写死的 `sni`（**不是** endpoint 的主机名）和 `autoSNIFromEndpointHostname`（跟着 endpoint 的主机名走）**不是一回事** —— 后端把客户端给的 SNI 原样报出来，两条路由各报各的 |
| T100 | CORS credentials, exposed headers and origin regex (SecurityPolicy) | CORS 剩下的三个字段：`allowCredentials`（响应带 `access-control-allow-credentials: true`）、`exposeHeaders`（**实际请求**的响应带 `access-control-expose-headers`）、`allowOriginRegexes`（正则匹配的来源放行，**多一个端口就不算了** —— 正则要匹配整个来源，含端口） |
| T101 | extAuth without the auth service (failOpen) | 认证服务**调不通**的时候：`failOpen: false` 把请求拦下（状态码由 `statusOnError` 定，默认 403），`failOpen: true` 放行。服务还在、它说"不"的时候，两条路由**都是** 403 —— `failOpen` 管的是"服务没了"，不是"服务说不" |
| T102 | policies attached by label (targetSelectors) | 四种策略都能**按标签**挂上去（`matchLabels`），不用点名（`targetRefs`）：SecurityPolicy 的 CORS 头、BackendTrafficPolicy 的 503 改写、EnvoyExtensionPolicy 的 Lua 头、ClientTrafficPolicy 的响应头，在**打了标签**的那条路由上生效；标签不一样的那条不受影响 |
| T103 | a Backend that points at a Service (KubernetesService) | `Backend.spec.type: KubernetesService`：端点从 EndpointSlice 里取，是**Pod 的 IP**，**没有主机名**。于是 `autoSNIFromEndpointHostname` 没有名字可跟 —— API 服务器直接拒（"KubernetesService type cannot use autoSNIFromEndpointHostname"）；握手里的 SNI 是**下游 Host 头**（Envoy 的 `auto_sni`），既不是 Service 的 DNS 名字，也不是 Pod 的名字。对照组是 FQDN endpoint：那里 endpoint 的主机名**就是** Service 的 DNS 名字，SNI 也是它 |
| T104 | the protocol of the backend (appProtocols) | `Backend.spec.appProtocols` 声明上游说哪种协议，**压过** Service 端口上的 `appProtocol`：Backend 写 `h2c`、Service 端口写 `ws` 时上游是 HTTP/2（后端报 `HTTP/2.0`）；Backend 不写时轮到 Service 端口说了算（`ws` → HTTP/1.1，h2c 端口回 `400 Expected h2c request`；`h2c` → HTTP/2） |
| T105 | merging a route's policy into the one of its Gateway (mergeType) | `SecurityPolicy.spec.mergeType`：路由上的策略**并进**网关上的那份 —— **按字段**并：父策略的 `allowOrigins` 留着，子策略的 `allowMethods` 把父策略的那份**整个换掉**（CRD 的列表没有合并策略）。不写 `mergeType` 就是**不并**：最具体的那份说了算，父策略的来源没了（连 `access-control-allow-origin` 都不写）。`Replace` 不是合法的合并类型，API 服务器拒 |
| T106 | request timeout (HTTPRoute timeouts.request) | 标准 API 的请求超时（`timeouts.request`）：后端要 5s、路由限 2s → 约 2s 后网关自己回 504；写成 `"0s"` 是**关掉**超时（不是"立刻超时"），请求一路等到后端答完（200，用了 5s）。config_dump 里两条规则分别是 `timeout: 2s` 和 `timeout: 0s` |
| T107 | backend request timeout (HTTPRoute timeouts.backendRequest) | `timeouts.backendRequest` **看有没有重试**：没有重试 → 它就是整个请求的超时（`upstream_rq_timeout` 动）；有重试 → 它变成**单次尝试**的超时（Envoy 的 `per_try_timeout`，`upstream_rq_per_try_timeout` 动），整个请求的超时不动。config_dump 里：一条规则有 `timeout: 2s` 没有重试策略，另一条规则**没有** timeout、只有 `retry_policy.per_try_timeout: 2s` |
| T108 | the timeout of the route wins over the one of the policy | 标准 API 的 `timeouts.request`（2s）和 `BackendTrafficPolicy.spec.timeout.http.requestTimeout`（30s）**抢同一个 Envoy 设置** —— **标准 API 赢**：请求 2s 后就 504；路由自己不写超时的时候策略的 30s 生效（后端 5s 就答完了，200）。config_dump 里是 `timeout: 2s` 和 `timeout: 30s` |
| T109 | routing by query parameter (HTTPRoute queryParams) | 按查询参数选路（`matches[].queryParams`）：`?team=blue` → backend-v1，`?team=red` 和不带参数 → 兜底规则 backend-v2。config_dump 里是 `match.query_parameters`（name `team`、exact `blue`） |
| T110 | a filter that fires for a given cookie (HTTPRouteFilter matches) | 过滤器只对带某个 cookie 的请求生效（`HTTPRouteFilter.spec.matches`）：`Cookie: session=v1` → 过滤器自己回 418，别的请求 → 兜底规则 backend-v2。这个匹配条件**只能匹配 cookie** —— 字段里没有别的种类 |
| T111 | a UDP route round-trips its payload (UDPRoute) | UDP 路由（`UDPRoute`）：数据报原样回来（后端是个 socat，读到什么写回什么）。计数器 `udp.service.downstream_sess_rx_datagrams` / `_tx_datagrams` 各 +1，`downstream_sess_no_route` 不动 |
| T112 | a canary release (header match and weighted split) | 金丝雀的**两件事**：**定向**（`matches[].headers` → 带 `x-canary: true` 的请求**确定**走新后端，20 次请求 20 次都是 backend-v2）和**放量**（兜底规则按 `weight` 90:10 分摊，200 次请求新后端拿到约 20 次）。两者不是一回事：定向是确定性的，放量是按请求抽签的。config_dump 里定向规则是 `match.headers`（`x-canary` = `true`），放量的权重落在 **EDS 的 locality** 上（`backend/0=90`、`backend/1=10`），不是 `weighted_clusters` |
| T113 | the active health check (criterion, thresholds, probe timeout) | 主动健康检查（`BackendTrafficPolicy.spec.healthCheck.active`）的**五件事**：**判据**（不写 `expectedStatuses` 时，config_dump 里是 `expected_statuses: 200-201`，**只认 200** —— Envoy 自己会认 200-399）、**阈值**（答复的状态码一旦不在判据里，**阈值被忽略**，实测 1 次失败就出池，阈值写的是 3）、**探针超时**（超时算一次失败，**也算**一次"没有答复"的失败：`health_check.failure` 和 `health_check.network_failure` 一起涨）、**恢复**（要连续 `healthyThreshold` 次成功才回池，实测 3 次）、**探针类型**（TCP 探针**只看连接**：后端答 302、答 5 秒，它一次都没失败过）。证据是**计数器**不是流量 —— 出池的主机照样接请求 |
| T114 | the boundaries of the weight (90:10, 50:50, 100:0 and a rule without a backend) | 权重的**四个边界**：90:10 的普通分流、50:50 的对半分、100:0（份额是 0 的后端**根本不在 EDS 的 locality 里**），以及一条**只有一个 backendRef、而它的权重是 0** 的规则 —— 那不是"这条规则不分到流量"，而是"这条规则**没有后端**"：网关自己回 **500**，响应体是空的（不是 404，也不是 503） |
| T115 | the order of the rules of a route (preserveRouteOrder) | 规则的**顺序**：Envoy Gateway 默认按"匹配条件多少"给规则排序（路径类型 → 路径长度 → 头 → cookie → 查询参数），所以**带头的规则必须写在前面**才轮得到；`EnvoyProxy.spec.preserveRouteOrder: true` 把排序关掉，规则按**写下来的顺序**检查。同样的两条规则放在两个网关上：默认的那个**带头的规则先被检查**（带 `x-canary: true` 的请求到新后端），开了设置的那个**兜底规则先被检查**（同一个请求到旧后端）。config_dump 里两条 `/order` 路由的**相对位置**正好相反 |
| T116 | the GRPC health check (the third probe type) | 第三种探针（`healthCheck.active.type: GRPC`）：探针说的是 gRPC 的健康协议（`grpc.health.v1.Health/Check`），后端答 SERVING 或 NOT_SERVING。config_dump 里是 `grpc_health_check`，**不是** `http_health_check`。**阈值还是不算**：后端答一次 NOT_SERVING 主机就出池（策略写的 `unhealthyThreshold: 3` 没用），**恢复的阈值照算**（连续 3 次 SERVING 才回池）—— GRPC 探针没有 `retriableStatuses` 这个字段，想让阈值算数都没有办法。后端是 Go 写的：一个端口同时说 h2c HTTP 和 gRPC 健康服务，按 content-type 分流；它用 HTTP 请求换自己的答复（`/control/break`、`/control/heal`），地址不变、计数器不清零 |
| T119 | the upstream connection parameters (http1, http2, dns, compressor) | `BackendTrafficPolicy.spec.http1/http2/dns/compressor` 四件事：**协议不归策略管** —— `http1: {}` 落在说 h2c 的后端上，上游**还是** HTTP/2（后端报 `HTTP/2.0`），`http2` 落在说 HTTP/1.1 的后端上**整块被丢掉**（cluster 里只剩 `http_protocol_options: {}`）；同名协议的设置才有效（`http1.enableTrailers` → `enable_trailers: true`，`http2.maxConcurrentStreams: 42` → `max_concurrent_streams: 42`）。**dns** 三项都不是默认值（`90s` / `ALL` / `respectDnsTtl: false` **不出现**；默认是 `30s` / `V4_PREFERRED` / `true`）。**compressor**：`minContentLength` 落在**整个 listener** 的压缩过滤器里（路由自己的 per-route 配置是空的），所以一个 listener 上两个策略的两个阈值**只能活一个**，输的那个路由的阈值**被忽略**（两条路由对同一个 80 字节的答复行为一致）；没有压缩策略的路由**永远**不被压缩 |
| T120 | the ordered header operations and the limit of the request headers | `ClientTrafficPolicy.spec.headers.{earlyRequestHeaders,lateResponseHeaders}.mutations` 是 v1.10 新增的**有序**操作列表：先 `write` A 再 `write` B（追加）→ 后端看到 `A,B`；先 `remove` 再 `write` C → 后端看到 `C`（客户端发的值没了）。扁平的 `set/add/addIfAbsent/remove/removeOnMatch` 在列表**之后**生效，但**一个头只能有一个动作** —— 列表碰过的头（`x-seq`），扁平的 `add` 被**丢掉**（策略仍然 `Accepted=True`，没人报错）；列表没碰过的头（`x-flat`），扁平的 `add` 照常生效。请求头的操作落在 **listener** 上（HCM 的 `early_header_mutation_extensions`），响应的落在 `envoy.filters.http.header_mutation` 过滤器里（`response_mutations`）。`maxRequestHeaderLimit: 1Ki` → config_dump 里是 `max_request_headers_kb: 1`，超了是 **431**（实测一个 930 字节的头就超了，一个 920 字节的还在限额之内） |
| T122 | the protocol of the probe and its connection (BackendTrafficPolicy) | 探针的**两个新旋钮**（都是 v1.10 才有的）：`healthCheck.active.http.protocol`（探针用哪种 HTTP 版本 —— 默认 `Auto`，**跟着后端走**：h2c 后端 → HTTP/2，别的 → HTTP/1.1；`HTTP1`/`HTTP2` 钉死）和 `healthCheck.active.disableConnectionReuse`（每次探针都开自己的连接）。后端会**说出来**：h2c 端口收到不是 h2c 的请求回 `400 Expected h2c request`，所以探针用哪种协议不是猜的。config_dump 里 `codec_client_type` **只有 HTTP/2 才写**（HTTP/1.1 的探针没这个字段，dump 分不出"钉死的 HTTP1"和"后端算出来的 HTTP1"）。连接复用的计数器是 `cluster.X.http2.nghttp2_upstream_connections`（**不是** `upstream_cx_total` —— 探针不走集群的连接池） |
| T123 | the compression of the response (the algorithms, the choice, the floor, the ETag) | 响应压缩的**四件事**。**算法有三种**（`spec.compressor[].type` 的枚举就 Gzip / Brotli / Zstd 三个）：客户端说 `br` / `gzip` / `zstd`，网关就用那个答。**q 值决定用哪个**（`br;q=1.0, gzip;q=0.8` → `br`；反过来 → `gzip`）。**q 值打平时，`spec.compressor` 列表里的顺序说了算，请求头里的顺序不算**（CRD 原文：*"Order matters: The first compressor in the list is preferred when q-values in Accept-Encoding are equal."*）：策略写成 `[Brotli, Gzip, Zstd]` 时 `Accept-Encoding: gzip, br` 答 **br**，写成 `[Gzip, Brotli]` 时**同一个请求头**答 **gzip** —— 数据面上的机制是**每个算法一个压缩过滤器、链的顺序固定**（brotli → gzip → zstd，跟列表无关），而**列表里第一个**的那个过滤器带 `choose_first: true`。**调优落在路由上**（`gzip.compressionLevel: 1` → 路由的 per-route 覆盖里是 `compression_level: BEST_SPEED`），**阈值落在 listener 上**（`min_content_length`，跟 T119 一样）。**"30 字节"是默认值、不是下限**：手册说 Envoy 强制它，实际那个 30 只是 `minContentLength` 的默认值 —— CRD 的 pattern 只要求一个正数，写 10 就照 10 算（10 字节的答复**被压缩**了，9 字节的没有），API 服务器和 Envoy Gateway 都不吭声。**压缩会把强 ETag 弄掉**（答复变了，强 ETag 就不成立，Envoy 直接删），**弱 ETag 留着**（`W/"poc-weak-etag"` 压完还在） |
| T117 | a security policy on a UDP route (client CIDRs) | UDP 上的授权（`SecurityPolicy` 挂 `UDPRoute`）：数据报**原样回来**还是**被悄悄丢掉**（不是 403，是**什么都没有**，客户端只能等到超时）。计数器说得很直白：`downstream_sess_no_route` **+1**，而 `downstream_sess_rx_datagrams` / `_tx_datagrams` / `_total` 和后端集群的计数器**都不动** —— 被拒的数据报**连会话都没建**，访问日志里也没有它。但"放行一个网段"**分不出集群内外的客户端**：网关看到的源地址**可能被改写**（CI 里 k3s 就装在跑测试的机器上，runner 就是节点本身，它的数据报被 kube-proxy 伪装成节点的 cni0 地址 `10.42.0.1`，**落在 Pod 网段里**），所以用例在跑的时候把规则**改窄成一个具体的地址**：先改成一个谁都不拥有的地址（客户端的数据报被丢），再改成客户端自己的地址（**同一个**客户端、**同一个**监听器，下一个数据报就回来了）。UDP 的授权**不是** RBAC 过滤器，是 UDP 代理自己的匹配器（`SourceIPInput` + `Ip`，只有 `on_match`、**没有** `on_no_match`）。规则只能用 `clientCIDRs`：拿请求头做 principal 的策略 **API 服务器收**（CRD 里没这条校验）、**控制面拒**（`Accepted=False`，`Invalid SecurityPolicy for UDP route: rule 0: headers not supported for UDP.`），而那条路由**因此完全没有授权** —— 同一个客户端、同一个网关：数据报发到 8111 **被丢**，发到 8112 **原样回来** |
| T118 | a client IP allowlist (SecurityPolicy clientCIDRs) | HTTP 侧的客户端 IP 黑白名单（`principal.clientCIDRs`）：放行的网段 → 200，不在的 → **403**；规则**按顺序**比，**第一条命中的说了算**（同样的网段写两遍、先 Deny 后 Allow → 403）；一条都没命中 → 落到 `defaultAction`（显式写 Allow → 200，**不写 → 是 Deny**，不是 Allow）。但先得知道 Envoy 看到的"客户端地址"是谁：k3s 的 ServiceLB 在 TCP 上是**用户态代理**，Envoy 看到的是 ServiceLB 那个 Pod 的地址（**在 Pod 网段里**），不是外面那台机器的（`172.17.0.1`）—— 所以 IP 黑白名单在这条路上**分不出"集群内"和"集群外"**；线索只有 `X-Forwarded-For`，而它**由客户端自己写**（config_dump 里没有 `xff_num_trusted_hops`，所以头里的**最后一条**算数） |
| T121 | the load balancer algorithms (round robin, least request, random, hash, ORCA) | `BackendTrafficPolicy.spec.loadBalancer` 的**五种算法**（五种写法，五条路由，同一批后端）：`RoundRobin` **不管忙不忙**（慢的那台照样拿它的 1/4：60 个请求里 15 个）；`LeastRequest` **照顾忙的那台**（同样 60 个请求，慢的那台只拿到 2 到 7 个 —— Envoy 从**随机抽的两台**里挑"在途请求少的"，忙的那台被抽中的概率是它份额的**平方**：四台里 1/16）；`Random` 就是**抽签**（48 个请求 21 : 27）；`ConsistentHash`（`type: Headers`）**同一个头**永远落到同一台后端（落成 Envoy 的 **maglev**）；`BackendUtilization`（ORCA）**听后端自己报的**负载（响应头 `endpoint-load-metrics`，`JSON {"cpu_utilization": 0.1, "rps_fractional": 1000}`）—— 空闲的那台权重 **1111** 对 **10000**，40 个请求里拿了 **36** 个。**一个坑**：这些算法只在**一个 locality 内部**挑后端，而 Envoy Gateway 给**每个 backendRef 一个 locality**，所以两个 backendRef 会被 50:50 切开 —— 这一对后端必须挂在**同一个 Service** 上，比较才有意义 |
| T129 | the metadata of the Gateway API resources in the xDS configuration | 一份 config_dump 能看出**每个 xDS 资源是从哪个 Gateway API 对象翻译过来的**：`metadata.filter_metadata["envoy-gateway"]` 里有 `resources`（来源：kind / name / namespace / sectionName）和 `policies`（挂在它上面的策略）。**只有带 `gateway.envoyproxy.io/` 前缀的注解**进得来（另一个前缀的注解被丢掉），**sectionName 只有 listener 有**（路由的来源里没有 —— 哪怕它的 `parentRefs` 写了 `sectionName`），**策略挂在路由的 match 上**（不是挂在 cluster 上 —— cluster 只带来源不带策略） |
| T124 | the TLS parameters of the frontend (the versions and the ciphers) | `ClientTrafficPolicy.spec.tls` 的三个旋钮（nginx 的 `ssl-protocols` / `ssl-ciphers`）：**版本范围是策略写进配置的，不是网关自己写的**（没有策略的 listener，config_dump 里**连 `tls_params` 都没有**；范围靠握手证明）；**只要有策略碰着 listener，范围就会被写进去 —— 哪怕那份策略的 `tls` 一节一个字都没有**（写的是 TLS 1.2 到 1.3，**密码套件列表是空的** —— 空的意思是"用 Envoy 自己那一份"，不是"不许用"）；`minVersion` 和 `maxVersion` **各管一头**（写 `minVersion: "1.3"` 只升地板，写 `maxVersion: "1.2"` 只降天花板）；**握手能看出来**：被拒的客户端**没有答复**（状态码 000，alert protocol version），不是错误页；**密码套件列表是收窄不是替换**（只提供列表外那个套件的客户端 —— 哪怕它在 Envoy 的默认列表里 —— 没有共同套件，握手失败）；**它管不到 TLS 1.3**（CRD：*"This setting has no effect for TLS 1.3"* —— TLS 1.3 的客户端照样通）；CRD 里的 CEL **直接拒掉**两种组合（`minVersion: "1.3"` + `ciphers`、`minVersion` 大于 `maxVersion`）—— 策略**根本不会被创建** |
| T125 | the TLS termination on a TCP listener (the gateway decrypts, the backend gets plain bytes) | `listener.tls.mode` 的两个值（nginx 的 `listen 443 ssl` 和 `listen 443`）：**Terminate** 是网关握手、后端收到**明文**（后端是个只会说 HTTP 的应用，它能答就是证据）；**Passthrough** 是密文原样过去、后端自己终止 TLS（后端是个 `socat -v` 的裸 TCP 回声，**它自己的日志**里有 ClientHello 的 SNI、**没有** `GET /`）；**选后端的方式不一样**：**TCPRoute 不看 SNI**（一个 listener 只能一个后端），**TLSRoute 看 SNI**（一个 listener 挂多个后端，客户端要的名字决定去哪一个）；**Passthrough 那条客户端没有答复**（000，后端答不了密文），所以要靠**集群计数器**（`upstream_cx_total`）证明连接确实到了后端；**Passthrough 的 listener 连传输套接字都没有**（网关没有证书可握手） |
| T126 | the HTTP CONNECT tunnel (the gateway proxies the CONNECT, or terminates it) | `BackendTrafficPolicy.spec.httpUpgrade` 的 CONNECT（nginx 的 `proxy_connect`）：**转发**（默认）是**后端**终结 CONNECT —— 后端（`socat -v`）的**日志**里有 CONNECT 请求行，客户端拿到 **200**（后端给的，Envoy 转手）；**网关终结**（`connect: {terminate: true}`）是**网关**终结 —— 请求头被剥掉、负载当**裸 TCP** 转过去，后端的日志里**只有负载**，客户端拿到网关自己编的 **200**；**没有策略的那条是 404**（那条路由还是 path match，而 HTTP/1.1 的 CONNECT **没有路径**，压根匹配不上）；有 CONNECT 升级的路由在 config_dump 里**不是 path match**（是 `connect_matcher`：HTTP/1.1 的 CONNECT **没有路径**）；`terminate` 在 xDS 里是**空的 `connect_config: {}`**（Envoy 的 `ConnectConfig` 里没有这个字段，**它在不在**才是区别）；上游那头**得答 2xx** 才把连接当成隧道（**101 是临时答复**，隧道起不来，负载回不来）；后端的答复写成 **ConfigMap 里的脚本**（socat 的参数撑不住 `printf` 的引号和换行，shell 死了后端就一个字节也不答，网关拿到 **503**） |
| T127 | the timeouts of a gRPC call (the request timeout, the maximum duration of a stream, the idle timeout) | `BackendTrafficPolicy.spec.timeout.http` 的三个字段（**GRPCRoute 自己没有超时字段** —— 手册：*"the Gateway API GRPCRoute resource does not (yet) expose a native timeouts field"*）：**`requestTimeout`** 是**整个答复**的时限（**Envoy 默认 15 秒**，而且它盖的是"上游答复被处理完为止"，所以长流会被砍）；**`maxStreamDuration`** 是**整条流**从发出到读完（**只管流式的请求**，非流式不管；`0s` 是无限）；**`streamIdleTimeout`** 是**没动静**的时限（**流在动就不算空闲**）；一条 GRPCRoute **只能挂一条** BackendTrafficPolicy（多一条是 Conflicted）—— 所以三条路由三条策略；对照组（没有策略）**config_dump 里连超时都没有**（用的是 Envoy 的默认值）；被砍的那次调用客户端拿到 **200 + grpc-status 14**（UNAVAILABLE）—— gRPC 的答复把状态放在 **trailer** 里，所以那是个 **trailers-only** 的答复（HTTP 200），Envoy 自己那个 504 按 gRPC 的对照表就是 UNAVAILABLE；答复头已经到过的流被砍，是**流重置**（不是 408） |
| T128 | the health check log (a line per probe, a line per transition) | Envoy 能把**每一次探针的结果**写成日志（每个事件是**一行 JSON**，Envoy 的 `HealthCheckEvent` 消息的转储），Envoy Gateway 有**两个地方**能开这个日志：`EnvoyProxy.spec.telemetry.healthCheckLog`（**这个网关的所有 xRoute 集群**）和 `BackendTrafficPolicy.spec.healthCheck.active.healthCheckLog`（**一个集群**，并且**它赢** —— 手册：*"takes precedence over the EnvoyProxy.spec.telemetry.healthCheckLog for that specific cluster"*）。旋钮是**去哪儿**（`sinks`，默认 `/dev/stdout`，也就是**容器自己的日志**）和**记什么**（`matches`，四个值，**失败的和成功的必须各写一个**）。实测：**网关那条设置**（`Success` + `Failure`）是**一次探针一行**；**策略那条设置**（`FailureSeriesStart` + `HealthyTransition`）是**一次转折一行** —— 一串失败只记**第一行**，探针一直成功就**一行都不记**（除了主机被加进池子的那一次）。事件本身带探针类型、主机、集群名、时间戳和**恰好一种**事件 |
| T130 | the defaults of the overload manager (the connections, the heap, the actions) | Envoy Gateway 往**每一个**代理的 **bootstrap** 里写一个 **overload manager**（过载管理器）：它在进程撑不住之前先**卸掉一部分负载**。**没有字段能配它**（手册指向上游 issue #3604，说这些是**实现上的默认值**），所以这一条钉的是**默认值**：**连接数**（每个代理都有：`envoy.resource_monitors.global_downstream_max_connections`，**50000** 条活动的下游连接，**所有 listener 共用**；到了那个数 Envoy **不再接受新的连接**）；**堆**（**只有容器带内存限额的时候才有**：`envoy.resource_monitors.fixed_heap`，最大堆是限额的 **80%**）；**两个动作**（`shrink_heap` 在堆压力 **95%**、`stop_accepting_requests` 在 **98%** —— 后者让**每个新的** HTTP 请求拿到 **503** 和正文 `envoy overloaded`，**已经在跑的**请求和 TCP/UDP 不受影响）；**bypass 的两个 listener**（**就绪探针**和**指标**都写着 `bypass_overload_manager: true` —— **过载的代理照样报 ready**；数据面那个**没有**这个字段）。**没有内存限额是默认**：那个代理**既没有堆的监控，也没有堆的动作**，只有连接数那一条 |

---

## 关键实现说明

### 路由拓扑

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

### 路径改写：Spring Cloud Gateway 的五个路径过滤器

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

### L4：TCPRoute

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

### 下游 PROXY 协议与请求头处理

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

### 客户端侧的超时、连接上限、斜杠与 scheme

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

### 后端侧的路由方式、协议、预连接与准入控制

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

### 改 Host、按优先级转移、参数化的脚本、影子模式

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

### 优雅退出、合网关与合后端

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
不是排空，是一个坏掉的代理了。用例先看一眼自己的路由配置在不在（见坑 42）。

第二条更隐蔽：**请求路径得真的匹配这条路由**。路由的前缀是 `/shutdown`，而
Gateway API 的 `PathPrefix` 在 Envoy 那边是 **path separated prefix** ——
`/shutdown` 匹配 `/shutdown` 和 `/shutdown/...`，**不匹配** `/shutdown-drain`。
匹配不上的请求一样是 404 `route_not_found`、访问日志里一样是 `response_flags: NR`
和 `upstream_cluster: null` —— 跟"代理坏了"长得一模一样。所以两条请求都打在
`/shutdown/drain` 和 `/shutdown/timeout` 上（见坑 42）。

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

### 后端的 SNI、CORS 剩下的字段、认证服务没了和按标签挂策略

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
`exposeHeaders` 只落在**实际请求**的响应上（`access-control-expose-headers`）——
**预检响应里没有这一条**：Envoy 的 CORS 过滤器在预检那一段只写
allow-origin / allow-credentials / allow-methods / allow-headers / max-age，
`exposeHeaders` 是走 `encodeHeaders` 那条路才写上去的。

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

### 指向 Service 的后端、后端的协议、策略的合并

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

### 标准 API 的缺口：超时、查询参数、cookie 匹配和 UDP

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

### 金丝雀：定向和放量是两回事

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

### 主动健康检查：判据、阈值、超时、恢复、探针类型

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

### 权重的边界：份额是零不是没有份额，而是没有后端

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

### 规则的顺序：排序出来的 vs 写下来的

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

### 第三种探针：GRPC 健康检查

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

### 探针的协议和它的连接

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

### 上游连接的四件事：协议不归策略管，压缩阈值归 listener 管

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

### 请求头的有序操作：一个头只能有一个动作，扁平的字段会被丢掉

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

### UDP 上的授权：被拒的数据报是"没有回答"，不是 403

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

### 客户端 IP 黑白名单：先得知道 Envoy 看到的是谁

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

### 负载均衡的算法：策略写的是"怎么挑"，挑的是"在哪儿挑"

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

### 响应压缩：三种算法、q 值、顺序、阈值和 ETag

T59 证明了"客户端说能收 gzip，网关就压"；T119 找到了阈值住在**整个 listener** 里
（不是路由）。这一条（T123）量剩下的部分：**有哪几种算法、怎么挑一个、什么时候压、
压了之后答复的头会变成什么样**。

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

### 网关 API 的元数据：这份配置是从哪个对象来的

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

### 前端 TLS 的版本与密码套件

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

### TCP 上的 TLS 终止：网关解密，还是把密文原样搬过去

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

### HTTP CONNECT 隧道：网关转发 CONNECT，还是网关终结 CONNECT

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

### gRPC 的三个超时：请求超时、流的最长时长、空闲超时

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

### 健康检查日志：每一次探针一行，还是只有转折那一行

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

### Overload Manager 的默认值：连接数、堆的监控和两个动作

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

### 被动健康检查、熔断阈值与重试的细节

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
请求数"，而第一个请求同样要等连接建好 —— 见上面"流控"一节）。所以这里给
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

### 后端为什么用三种镜像

| 镜像 | 作用 |
|------|------|
| `hashicorp/http-echo:1.0` | 响应体固定（`backend-v1` / `backend-v2`），用来断言"请求打到了哪个后端" |
| `nginx:alpine` | 把 method/path/host/自定义头原样反射出来，用来断言"路径改写和请求头确实穿过了 Envoy"；也用作"答完不关连接"的慢后端（反代 socat） |
| `alpine/socat:1.7.4.3-r0` | TCP 回显，兼作 TCP 客户端（集群内外都用它，runner 上不需要额外工具） |
| `redis:7-alpine` | 全局限流的计数器存放处（T78） |

### 扩展 API 覆盖情况（gateway.envoyproxy.io/v1alpha1）

Envoy Gateway v1.10.1 在 `gateway.envoyproxy.io/v1alpha1` 下装了**八个 CRD**
（文档里还列了一个 `EnvoyGateway`，那是控制面自己的配置资源，不是 CRD）。
这八个这里全都有用例，每个都跑在真的 Envoy 上：

| Kind | 干什么 | 用例 | 清单 | 默认是否生效 |
|------|--------|------|------|--------------|
| `Backend` | 把后端从 `backendRefs` 里拿出来单独描述：动态解析地址、CA 校验、mTLS、故障转移、回环地址防护、**SNI**（写死的名字 / 跟着 endpoint 的主机名走）、**指向 Service 的端点**（`type: KubernetesService`）、**后端的协议**（`appProtocols`） | T36、T37、T41、T42、T82、T99、T103、T104 | 36、37、41、42、99、103、104 | 否，要开 `enableBackend` |
| `BackendTrafficPolicy` | 后端侧策略：超时、重试（每次尝试的时限、触发条件）、一致性哈希、健康检查（主动/被动）、限流（本地/全局）、熔断阈值、故障注入、压缩、限带宽、请求缓冲、PROXY 协议、**路由方式**（ClusterIP 还是 Pod）、**上游协议**、**预连接**、**准入控制**、**按标签挂** | T32、T33、T34、T37、T38、T39、T47、T48、T49、T53、T58、T59、T75、T76、T77、T78、T79、T88、T89、T90、T91、T102 | 32、33、34、37、38、39、47、48、49、53、58、59、75、76、77、78、79、88、89、90、91、102 | 是 |
| `ClientTrafficPolicy` | 连接侧策略：还原真实客户端 IP、路径规范化（转义斜杠、相邻斜杠）、下游 PROXY 协议、请求头处理、客户端证书头、**客户端侧超时**、连接数上限、`:scheme`、**按标签挂**（只能挂 Gateway/ListenerSet） | T51、T52、T73、T74、T83、T84、T85、T86、T87、T102 | 51、73、74、83、84、85、86、87、102 | 是 |
| `EnvoyExtensionPolicy` | 把扩展装进数据面：Lua（含 filter context）、Wasm、extProc（含影子模式）、**按标签挂** | T44、T45、T46、T60、T68、T94、T95、T102 | 44、45、46、60、68、94、95、102 | 是（Lua 另需 `enableLua`） |
| `EnvoyPatchPolicy` | 逃生舱：直接对生成的 xDS 打 JSON Patch | T66 | 66 | 否，要开 `enableEnvoyPatchPolicy` |
| `EnvoyProxy` | 数据面基础设施与可观测性：Service 类型、副本数、工作线程数（`concurrency`）、访问日志格式、Prometheus 指标；外加**过滤器顺序**（`filterOrder`）、**Lua 校验级别**（`lua.validationType`）、**优雅退出**（`shutdown`）、**合网关**（`mergeGateways`）、**合后端**（`mergeBackends`） | T03、T04、T05、T16、T17、T18、T26、T76、T80、T81、T96、T97、T98 | 20、21、76、80、81、96、97、98 | 是 |
| `HTTPRouteFilter` | 标准 API 装不下的过滤器：直接应答、gRPC 转码、注入凭据、正则改路径、**改写 Host**、**按优先级做故障转移**、**按 cookie 匹配** | T30、T54、T55、T61、T62、T63、T65、T92、T93、T110 | 30、54、55、61、62、63、65、92、93、110 | 是 |
| `SecurityPolicy` | 认证与授权：basicAuth、CORS（**凭据、暴露的头、来源正则**）、外部认证（**服务没了怎么办**）、API key、JWT、授权规则、CSRF 防护、**按标签挂**、**和父策略合并**（`mergeType`） | T28、T29、T40、T69、T70、T71、T72、T100、T101、T102、T105 | 28、29、40、69、70、71、72、100、101、102、105 | 是 |

"清单"列是 `tests/e2e/gateway/manifests/` 下的文件名前缀。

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

### 认证和授权是两回事

`SecurityPolicy` 里 `basicAuth` / `apiKeyAuth` / `jwt` / `extAuth` / `oidc`
回答的是"**你是谁**"，`authorization` 回答的是"**你能不能做这件事**"。

`authorization` 的规则是**按顺序**比对的，**第一条命中的说了算**，后面的规则
不再看：

```yaml
authorization:
  defaultAction: Deny      # 一条都没命中 → 拒绝（不写 defaultAction 也是拒绝）
  rules:
    - action: Allow
      operation: {methods: [GET, HEAD]}
    - action: Allow
      principal:
        headers: [{name: x-poc-team, values: [team-a]}]
      operation: {methods: [POST, PUT, DELETE]}
```

所以"先写 Allow 再写 Deny"和"先写 Deny 再写 Allow"结果完全相反 —— 写在
后面那条永远轮不到。T71 里就故意留了一条**被遮住的** Deny 规则来证明这件事：
带着两个头的写请求命中的是前面那条 Allow，所以放行。

`principal` 有四种：`clientCIDRs`（客户端网段）、`jwt`（JWT 声明，要求同一个
`SecurityPolicy` 里配好 JWT 认证）、`headers`（自定义头）、`clientIPGeoLocations`
（按地理信息）。一条规则里有多个 principal 时，**全部**匹配才算匹配。

### CSRF：只管改写类请求

`csrf` 字段打开的是 Envoy 的 CSRF 过滤器：它检查 **POST/PUT/DELETE/PATCH**
的 `Origin` 头，跟"请求自己的来源"或 `additionalOrigins` 比对，对不上就 403。
**GET/HEAD 一律放行** —— 跨站读不是它要解决的问题（那是 SameSite cookie
属性管的事）。

Envoy 比对时**只看 host 和 port，scheme 不看**：`http://www.example.com` 和
`https://www.example.com` 在这里是同一个来源。请求不带 `Origin` 也会被拒
（没有 `Referer` 可以退守）。

### 扩展 API：EnvoyExtensionPolicy

Envoy Gateway 唯一能把"自己的过滤器"装进数据面、而不重编 Envoy 的办法。
v1.10 里它只剩四种能装的东西：**Lua**、**Wasm**、**extProc**（外部 gRPC
处理）、**dynamicModule**（运行时加载 `.so`）—— 当年那个
`spec.headers` 已经删掉了，响应头改写改走标准 Gateway API 的
`ResponseHeaderModifier` 过滤器（见 T31）。

T44 用最轻的 Lua：脚本直接写在 `EnvoyExtensionPolicy` 里，不需要额外镜像、
不需要出网。Lua **默认是关的**，装控制面时得显式打开：

```bash
--set config.envoyGateway.extensionApis.enableLua=true
```

脚本在请求和响应两个方向上都留标记（`x-poc-lua`），断言才能证明它真的
在过滤器链里跑过，而不只是资源被接受了。

T45 再进一步：脚本**回调另一个服务**问"这个请求能过吗"，按答复放行或
自己回 403 —— 形状上是 nginx 的 `auth_request`，但做决定的是跑在数据面
里的代码。调用由 Envoy Gateway 路由：策略里用**别名**声明后端
（`spec.backends`），EG 把它变成一个 cluster 并把 cluster 名放进 route
metadata，脚本按别名去取。这样生成的 cluster 名不会漏进脚本，换后端也
不用改脚本。这个开关同样默认关闭：

```bash
--set config.envoyGateway.extensionApis.enableExtensionBackends=true
```

⚠️ Lua 跑在 Envoy 进程内、**没有强沙箱**。官方文档建议用 RBAC 加
admission（OPA Gatekeeper / Kyverno）限制谁能创建带 Lua 的
EnvoyExtensionPolicy。

T46 是 **extProc**：请求和响应被交给一个外部 gRPC 服务，它能看也能改
—— 这是扩展 API 里 nginx 没有对应物的一项（nginx 的 `auth_request` 只能
问一个服务"允许还是拒绝"）。处理器用 Envoy Gateway 官方的示例
（`examples/grpc-ext-proc`），官方**没有发布镜像**，所以 CI 里编译：源码
按被测的 EG 版本从官方仓库拉（`go.mod` / `go.sum` / `main.go`），编成
二进制后打成镜像导入 k3s 的 containerd。在 job 里编译而不是在 pod 里
`go run`，是为了不让 Go 工具链进集群，pod 也能秒起。

T94 给 Lua 加了**参数**：控制面把一段 JSON（`spec.lua[].filterContext`）塞进
路由的 `LuaPerRoute.filter_context`，脚本用 `filterContext():get("greeting")`
读它 —— 同一个脚本因此可以给好几条路由用，各自带各的参数。

T95 是 extProc 的**影子模式**（`shadowMode`）：处理器照样收到请求和响应，但它
的答复一律不采纳（Envoy 的 `observability_mode`，"发完就走"）。想先看看一条
新授权规则会拦下哪些流量、又不想真的改流量，就用这个模式。

T68 是 extProc 的**失效策略**：`failOpen: true` 的路由在处理器调不通时**放行**，
`statusOnError` 的那条路由则用这个状态码**答掉**（Envoy Gateway 的文档说
`failOpen` 默认是 false，也就是"拦下来，返回一个 5xx"）。处理器被下线之后，
Envoy 认出"处理器没了"要花一阵子：一条**干净关掉**的 gRPC 流在 Envoy 眼里
**不算错误**，请求照样过去；下一条请求开新流、连接被拒，那**才是**错误，请求
才被拦下。所以用例先等**处理器的 Service 没有端点了**（处理器真的没了），再
**重试到**那条路由被拦为止 —— 只问一次的话，答案取决于 Envoy 看到的是"关掉"
还是"连不上"（见坑 43）。

T44/T45 是 **Lua**（T45 还演示了脚本回调另一个服务），T60 是 **Wasm**
（扩展 API 里唯一有沙箱的那种：插件跑在自己的沙箱里，可以用任何能编译
到 Wasm 的语言写）。四种里只剩 **dynamicModule**（运行时加载 `.so`，
例如 Coraza WAF）还没碰 —— 它要往 Envoy 容器里塞 `.so` 并开白名单，比
其它三种重得多。

### 逃生舱：EnvoyPatchPolicy

前面那些扩展 API 都在 Gateway API 的框架里说话。`EnvoyPatchPolicy` 不一样：
它直接改 Envoy Gateway **生成出来的 xDS**，用 JSON Patch 的语义。官方文档
说得很直白——这个 API 不稳定、跨版本可能变，还带着一句安全警告：谁有它的
写权限，谁就能往代理里塞任意配置（生产环境得配 RBAC / admission 兜着）。

它**默认是关的**，装控制面时要显式打开：

```bash
--set config.envoyGateway.extensionApis.enableEnvoyPatchPolicy=true
```

T66 用它干一件别的 API 干不了的事：给 route configuration 加一个响应头。

```yaml
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: EnvoyPatchPolicy
spec:
  type: JSONPatch
  targetRef: {group: gateway.networking.k8s.io, kind: Gateway, name: eg-poc}
  jsonPatches:
    - type: type.googleapis.com/envoy.config.route.v3.RouteConfiguration
      name: eg-poc/eg-poc/patch
      operation:
        op: add
        path: /response_headers_to_add
        value:
          - header: {key: x-poc-patch-policy, value: applied}
```

两个坑：

- **补丁得按名字指到 xDS 资源上，而名字对不上不算错误**：策略会报
  `ResourceNotFound`，而不是失败。所以断言除了看响应头，还得看策略状态的
  reason——不然分不清"补丁没生效"和"补丁打在了别的资源上"。
- **xDS 资源名有两套**。route configuration 的名字 = listener 的名字 =
  `<namespace>/<gateway>/<listener>`（这里是 `eg-poc/eg-poc/patch`）；EG v1.5
  起了第二套（`http-<port>`），由 `XDSNameSchemeV2` runtime flag 控制，
  v1.10.1 里默认还是关的。

补丁打在**专属的 listener** 上（`patch`，HTTP 8082），不是主路由那条 ——
不然"补丁生效了"和"补丁到处都生效了"长得一模一样。断言因此有两条：被
patch 的 listener 响应里有 `x-poc-patch-policy`，主 listener 没有。

### 证书从外部 SDS 服务器来（enableSDSSecretRef）

Envoy Gateway 终止 TLS 用的是它从 Kubernetes 读到的证书 —— 常规做法，但不是
唯一做法。Envoy 自己也能用 xDS 协议（**SDS**，Secret Discovery Service）去问
另一台服务器要证书：SPIRE 就是这么签短期证书的，私钥根本不出节点。

开关打开后，listener 的 `tls.certificateRefs` 可以指向一个**不是证书**的
Secret —— 类型决定了它是"证书"还是"地址"：

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: eg-poc-sds-cert
type: gateway.envoyproxy.io/sds   # ← 决定了它是一张指针
stringData:
  url: unix:///var/run/poc-sds/socket   # SDS 服务器的 Unix socket
  secretName: poc-sds-cert               # 要哪个资源
```

T67 走的就是这条路。SDS 服务器跑在 **Envoy 旁边**（同一个 Pod 里的 sidecar）：
socket 是个文件，两个容器得看得到同一个文件系统，所以用 emptyDir 共享。服务器
是 CI 里编译成镜像导入 k3s containerd 的（`tests/e2e/gateway/sds-server`）。

断言三条：

1. listener 正常服务：握手成功，请求打到后端；
2. Envoy 递出来的那张证书**就是** SDS 服务器手上那张（比 SHA-256 指纹）；
3. 让服务器换一张证书（写一个标记文件），Envoy 不重启就换掉了 —— 而且
   Envoy Pod 的 UID 没变。

第三条才是 SDS 的意义所在。所以这个服务器是自己写的，没用官方示例：官方的
`examples/sds-test-server` 启动时读一次证书，之后不轮换。

这个用例**另起了一个 Gateway**（`eg-poc-sds`，自带 EnvoyProxy、单副本、
ClusterIP Service）：SDS 服务器必须和要用它的 Envoy 在同一个 Pod 里，而一套
坏掉的 SDS 配置不该把另外 66 条用例一起带下水。

⚠️ 官方文档的提醒：任何能创建或引用这种 Secret 的人，都能让 Envoy 去请求 SDS
上的任意资源 —— 多租户环境得靠 RBAC、或者干脆分开数据面隔开。

### 流控：限流、熔断、故障注入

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
| T79 | `requestBuffer.limit` / `mode` | 部分对标 `client_max_body_size`（但 nginx 是直接拒；EG 的 `LimitOnly` 只是把缓冲上限抬高，body 照样流过去） |
| T80 | `filterOrder` | 没有 —— nginx 的模块顺序（`ngx_http_*_module`）编译时就定死了 |
| T81 | `lua.validationType` | 没有 —— nginx 的 Lua 模块要靠 LuaJIT 挂在 nginx 里，没有"控制面先验一遍"这一层 |

Envoy 的熔断器语义比名字细，两个坑值得写下来：

- **`maxPendingRequests: 0` 会把第一个请求也拒掉**。它限的是"等连接的请求
  数"，而第一个请求同样要等连接建好 —— 于是 pending 从 1 起算，0 的上限谁
  都过不去。
- **限死连接数（`maxConnections`）之后，被拒的请求会先排队**。多出来的请求
  进等待队列，等连接空出来才轮到派发，那时才检查并发上限 —— 客户端于是先
  等了一轮慢后端才拿到 503。真正"立刻拒"要靠并发上限（`maxParallelRequests`
  → Envoy 的 `max_requests`），同时把连接池放开。

断言也印证了这一点：被拒的请求耗时不到 1 秒，被服务的要 5 秒。

### 全局限流：预算得放在 Redis 里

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

### 请求缓冲：两种模式差在"缓不缓存 body"

`requestBuffer.limit` 是请求体在网关这里的缓冲上限（`10Mi`、`500Ki` 这种
写法）。两种模式：

- `BufferAndLimit`（默认）：网关把**整个请求体**收下来再转发 —— 于是这个
  上限就是"请求体最大多大"，超了回 **413**。
- `LimitOnly`：只把缓冲池的上限抬高，网关自己**不缓存** body —— body 直接
  流给后端，所以"超限"的请求照样通（**200**）。

两条路由指向同一个后端，唯一的区别就是模式，所以差别只能来自模式本身。

### 过滤器顺序：谁先跑，谁说了算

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
`http_filters` 数组，坑 19 说为什么不能直接 grep。）

### Lua 校验级别：控制面先把脚本跑一遍

`EnvoyProxy.spec.lua.validationType` 有三档：

- **`Strict`**（默认）：控制面**在沙箱里真的把脚本跑一遍**，跑不通就**拒**
  掉这个策略 —— 脚本压根进不了数据面。
- **`InsecureSyntax`**：只查语法，脚本原样下发到代理里。
- **`Disabled`**：连语法都不查。

为什么默认这么严：`EnvoyExtensionPolicy` 是跨 namespace 被监听的，任何人都能
在自己的 namespace 里建一个带 Lua 的策略 —— 如果控制面不验，**这段代码就是在
控制面进程里跑的**。沙箱管的是脚本能碰什么，一层是**名单**：
`strictValidation.allowedEnvVars`（`os.getenv` / `os.setenv`）和
`strictValidation.allowedPaths`（`io.open` 那一类文件操作）—— 不在名单里的访问
一律拒绝，另外 `/etc`、`/proc`、`/sys`、`/certs`、`/var/run/secrets`、
`/run/secrets` 这些路径**永远**拒绝，加进名单也不行；另一层是**直接抹掉**一批
函数（`io.popen`、`os.execute`、`require`、`load` / `loadstring`、`debug`、
`rawget` / `rawset`、`getmetatable` / `setmetatable`、`_G`……），脚本用上它们
就通不过。

用例的办法：同一个脚本挂在两个 Gateway 上，两个 Gateway 各带一个 EnvoyProxy，
**只有校验级别不同**。脚本里用的是 `rawget` —— 沙箱抹掉的正是这个函数，脚本里
没有任何机密：它不读环境变量、不碰文件，头里的值是脚本里的一个字面量。

| Gateway | 校验级别 | 结果 |
|---|---|---|
| `eg-poc-lua-strict` | `Strict` | 脚本在控制面被拒 → 策略的状态是 `Accepted=False`（`reason=Invalid`，消息里带着沙箱的报错），代理的过滤器链里**没有** Lua 过滤器；策略无效，Envoy Gateway 干脆不服务这条路由，请求由网关自己答 **500** |
| `eg-poc-lua-insecure` | `InsecureSyntax` | 只查语法 → 策略 `Accepted=True`，脚本直接下发 → 链里有 Lua 过滤器，脚本在代理里跑起来，路由照常 200，响应里带着它加的头 |

那个 **500** 是值得记住的：被拒的不是脚本，是**策略** —— 策略无效，挂在它上面的
路由就不被服务了（config dump 里那条路由变成一个 `direct_response: 500`）。
所以症状是"这条路由 500 了"，而不是"网关不报错、只是少了个过滤器"。

### 集群外访问依赖 k3s ServiceLB

EnvoyProxy 把网关 Service 设成 `type: LoadBalancer`；k3s 内置的 ServiceLB
（klipper-lb）会把它变成节点上的主机端口绑定，所以 CI runner 上直接
`curl http://<节点IP>/v1` 就能打通外部路径。这也是选 k3s 而不是裸 kind 的原因。

### TLS 证书运行时生成

`/old` 之外的自签证书在 `poc.sh setup` 阶段用 `openssl` 现生成
（CN=eg-poc.local，SAN 含 `localhost` / `v2.example.com`），**不入库**，
避免仓库里出现私钥和将来过期的证书。

### 凭据也是运行时生成

basic auth 的 `.htpasswd`、注入后端的凭据、API key、JWT 的密钥对，都在
`poc.sh setup` 阶段现生成——仓库里只有配置，没有凭据：

| 凭据 | 放在哪 | 谁用 |
|------|--------|------|
| basic auth 的 htpasswd | Secret `eg-poc-htpasswd` | T28 |
| 注入后端的凭据 | Secret `eg-poc-injected-credential` | T55 |
| API key（key 是客户端 id，value 是 key 本身） | Secret `eg-poc-apikey` | T69 |
| JWT 密钥对 | `/tmp/eg-poc-jwt`（只在 runner 上） | T70 |
| JWKS（只有公钥） | ConfigMap `eg-poc-jwks` | T70 |

T70 的 JWKS 里虽然只有公钥，但它跟私钥一起在运行时生成：只要公钥进了
仓库，就等于把签发 token 的那把钥匙也交出去了。签名用 `openssl`，
JWKS 里的模数用 `python3` 转成 base64url——这两步的一致性由离线单元测试
（`tests/unit/test_jwt_helpers.sh`）守着，不用等集群。

### 访问日志与指标

`EnvoyProxy` 里显式配置了 JSON 格式访问日志（`%REQ(:METHOD)%`、
`%RESPONSE_CODE%`、`%UPSTREAM_CLUSTER%` …）落到 `/dev/stdout`，因此
`kubectl logs <envoy-pod>` 就是可检索的访问日志；同时开启
`telemetry.metrics.prometheus`，Envoy admin 口 19000 暴露
`/stats/prometheus`。

### 版本固定

| 组件 | 版本 | 原因 |
|------|------|------|
| k3s | `v1.36.5+k3s1` | `get.k3s.io` 默认装浮动的 `stable` 通道，结果会随"哪天跑的"漂移；固定版本后结果只取决于本仓库的代码 |
| Envoy Gateway | `v1.10.1` | Helm chart 版本与 release tag 一一对应 |
| Gateway API | 随 chart 安装 | chart 的 `crds/` 目录自带 Gateway API（experimental 通道）+ Envoy Gateway CRD |

**Kubernetes 版本要求**：Envoy Gateway v1.10 官方兼容矩阵列出的是
Kubernetes **v1.34 – v1.37**（本仓库的 k3s v1.36.5 对应 Kubernetes 1.36，
在范围内）。矩阵在这里：
<https://gateway.envoyproxy.io/news/releases/matrix>

Gateway API 项目自身没有固定的最低版本，用的是滚动窗口策略——每个 release
支持当时**最近的 5 个 Kubernetes minor 版本**，所以通常不需要为了升级
Gateway API 而升级集群：
<https://gateway-api.sigs.k8s.io/guides/crd-management/>

---

## 故障排查

失败时流水线会自动导出（artifact `eg-poc-dump`）：

| 文件 | 内容 |
|------|------|
| `gateway.yaml` / `httproute.yaml` / `envoyproxy.yaml` | Gateway API 对象及 `status.conditions` |
| `envoy-<pod>.log` | Envoy 数据面日志（连接被拒、TLS 失败、no healthy upstream 都在这里） |
| `envoy-config-dump.json` | Envoy 实际拿到的路由/集群配置（判断"配置没下发"还是"下发错了"最快的方式） |
| `eg-controller.log` | 控制面日志 |
| `events.txt` | 命名空间事件 |
| `eg-events.txt` | 代理所在命名空间（`envoy-gateway-system`）的事件 —— 代理 Pod 排不上队的原因在这里 |
| `node-capacity.txt` | 节点的 allocatable 资源和所有 Pod 的资源请求（调度器按**请求**算额度） |

本地排查：

```bash
kubectl -n eg-poc get gateway,httproute,gatewayclass -o yaml
kubectl -n eg-poc logs -l gateway.envoyproxy.io/owning-gateway-name=eg-poc
kubectl -n eg-poc port-forward pod/<envoy-pod> 19000:19000   # 然后看 /stats、/config_dump
```

常见坑：

- **Gateway 一直不 Programmed** → 多半是 `eg-poc-tls` Secret 缺失或证书引用失败，
  看 `kubectl -n eg-poc describe gateway eg-poc` 的 `Programmed` condition。
- **集群外访问 404/超时** → k3s ServiceLB 的 `svclb` DaemonSet 没起来，
  `kubectl -n kube-system get ds svclb-<svc>` 看就绪副本。
- **加权分流不均** → Envoy 用的是加权轮询，连接复用会让前若干个请求分布不均，
  断言用了 ±20 个百分点的容差。

### 写这个 POC 时真正踩到的坑

前三个坑每个都让整条流水线在 setup 阶段就失败，第四个让 10 条断言集体返回
`000`，但网关本身完全正常——排查时先分清"网关坏了"还是"测量代码坏了"。

1. **Envoy 代理资源不在 Gateway 的命名空间里**。Envoy Gateway 默认把代理
   Deployment/Service 建在控制器命名空间（`envoy-gateway-system`），
   `kubectl get deploy -n eg-poc -l ...` 永远是空的。仓库里的
   `envoy_proxy_namespace()` 会两个命名空间都探测，Service DNS 名、Pod 日志、
   port-forward、LB 地址都基于它算出来的 `<namespace>/<name>`。
2. **`curl -w` 会把 `%%` 转义成一个 `%`**。用 `%%MARKER%%` 做响应体/状态码
   分隔符的话，标记在链路上被改写，sed 匹配不上，所有状态码退化成 `000`。
   标记里不能有 `%`。
3. **`set -o pipefail` + `printf | grep -q` 会误判**。grep 命中后立刻关闭管道，
   printf 收到 SIGPIPE(141)，pipefail 把整条管道判成失败——Prometheus 指标有
   几百 KB，正好超过管道缓冲区，于是"指标存在"被报成"指标不存在"。改用
   herestring（`grep -q "pat" <<<"$var"`）就没有管道，也就没有信号。
4. **shell 里 0 才是成功**。`local ok=1` 之后 `return $ok` 会把"全部就绪"
   报成失败——而它只表现为"setup 提前退出"，不看日志很难定位。
5. **上游 TLS 的 SNI 拿下游 Host 头**。Backend CRD 开了
   `auto_sni_san_validation`，而 SNI 来自 HTTP 层的 `auto_sni`——也就是
   **客户端访问网关用的那个名字**。网关于是拿"网关自己的域名"去校验后端
   证书的 SAN，握手必然失败（`ssl.fail_verify_san`）。要校验后端自己的
   名字，得显式开 `autoSNIFromEndpointHostname`。
6. **Envoy 的访问日志是带缓冲的**。它写的是 `/dev/stdout` 上的 file sink，
   最后几条请求还留在缓冲区里。dump 的时候只看到"最后一条日志"之前的内容，
   很容易误判成"请求根本没到 Envoy"。
7. **一个头名只能装一件事**。JWT 策略一落地，Envoy Gateway 就把 jwt_authn
   过滤器装到整个 listener 上，它在**每一个**经过的请求上都往
   `claimToHeaders` 指定的头里写 claim——请求里没有合法 token 时写的是空值。
   原来 basicAuth、API key、JWT 三条策略都把结果塞进 `x-probe`，JWT 策略
   一上线就把另外两条的值抹成了空字符串：T12、T28、T69 一起挂，T58 也因为
   那 4 KiB 的 `x-probe` 头没到后端、响应小到限速看不出差别而挂。现在每个
   策略各有各的头：`x-probe`（客户端自带 / basicAuth）、`x-api-client`、
   `x-jwt-sub`。
8. **授权规则是先匹配先赢**。`SecurityPolicy.authorization` 的规则按顺序比对，
   **第一条命中的说了算**，后面的不再看 —— 写在 Allow 后面的 Deny 规则是条死
   规则。想"除了 X 都放行"，Deny 必须写在 Allow **前面**；顺序反了，放行范围
   会悄悄变大。T71 里专门留了一条被遮住的 Deny 规则来证明这件事。
9. **DynamicResolver 的回环防护只挡回环地址**。Envoy Gateway 给用了
   DynamicResolver 的路由装了一个 `envoy.filters.http.rbac.dfp_loopback_deny`
   过滤器：`:authority` 命中 `127.0.0.1`、`localhost`（**含子域**）、`::1`、
   `ip6-loopback` 就 403（T82）。但 `169.254.169.254`（云元数据地址）不在匹配
   列表里 —— 别把它当成"SSRF 全解决了"。
10. **PROXY 协议的 listener 吃不下普通 HTTP**。listener 一旦认 PROXY 头，
    没带头的连接就不是 HTTP 请求了 —— 轻则被关掉，重则被当成 HTTP 解析出一堆
    莫名其妙的错误。这类 listener 必须单开一个 Gateway；同一个 Gateway 也只能
    挂一份 `ClientTrafficPolicy`，所以"PROXY 头必须要"和"可带可不带"只能分成
    两个 Gateway 两条策略（T73）。
11. **被动健康检查的默认值让"一个后端"永远不会被摘掉**。`maxEjectionPercent`
    默认是 10 —— 10% 乘以一个后端是 0 个主机，Envoy 一个都不会摘；再说
    `consecutive5XxErrors` 默认 5，要五个连续失败才动手。只写了
    `healthCheck.passive` 而没改这两个值，断言就变成"什么都没发生"（T75）。
12. **panic 模式会把被摘掉的后端继续用起来**。它是 Envoy 的保险丝：健康的主机
    太少时（默认低于 50%）它不看健康状态，照旧把流量发给不健康的主机。只有
    一个后端时，它一被摘掉健康占比就是 0%，保险丝立刻接通 —— 被动健康检查
    看上去"什么都没发生"。`healthCheck.panicThreshold: 0` 才关得掉（T75）。
13. **连接池是每个工作线程一份的**。Envoy 的工作线程数默认是 CPU 核数，
    每个线程维护自己的连接池：连接数上限和"排队等连接的请求数"这两个阈值
    都被摊到了各个线程上，几个请求排队、几个被拒就跟着机器的核数变了。
    `EnvoyProxy.spec.concurrency: 1` 把它固定下来（T76）。
14. **`retriable-4xx` 这一类里只有 409**。Envoy 的可重试 4xx 列表就这一个状态码；
    `5xx` 的触发条件不认 409，409 原样返回给客户端。想让 409 走重试，触发条件
    得写 `retriable-4xx`（T77）。
15. **后端答完就关连接，会把"排队等连接"的用例搅黄**。socat 那个慢后端答完就把
    连接关了，熔断阈值那一节（T76）里排队等连接的那个请求会被放回那条正要
    关掉的连接上，最后拿到 503 —— 看着像网关拒的，其实是后端关的连接。换个
    "答完不关连接"的后端（nginx 反代），排队的请求才真的能被服务到。
16. **全局限流要自己备 Redis**。Envoy Gateway 会把**限流服务**跟控制面一起
    部署起来，但计数器背后的 Redis 得自己提供 —— 限流服务比 Redis 先起来，
    所以 setup 阶段要等 Redis 出现之后再等它 ready（T78）。
17. **全局限流的 429 上没有 `x-envoy-ratelimited`**。Envoy 文档说限流过滤器会加
    这个头，除非 `disable_x_envoy_ratelimited_header` 为真 —— 而 Envoy Gateway
    生成的过滤器配置里恰恰把它设成了真（config dump 里能直接看到）。手册里
    那些 2023 年的示例输出已经过期。能看的是 `x-ratelimit-*` 那几个头
    （`xRateLimitHeaders: DraftVersion03` 要的）和 `retry-after`（T78）。
18. **默认的 Lua 校验级别会让控制面替你跑脚本**。`Strict`（默认）不是"查一遍
    语法"，而是控制面**在沙箱里把脚本执行一遍**：脚本用上被抹掉的函数（或者
    读了不在名单里的环境变量、碰了不在名单里的文件），就通不过，**进不了数据
    面**。而且被拒的是**策略**：策略的状态变成 `Accepted=False`
    （`reason=Invalid`，消息里带着沙箱的报错），挂在它上面的路由 Envoy Gateway
    干脆不服务 —— 请求直接 **500**。`InsecureSyntax` 只查语法，但那样控制面就
    成了跑别人代码的地方（策略是跨 namespace 被监听的）。沙箱的白名单在
    `strictValidation.allowedEnvVars` / `allowedPaths` 里（T81）。
19. **config dump 里提到过滤器名字的地方不止一处**。想看过滤器链的顺序，
    grep 一句 `"name": "envoy.filters.http.cors"` 是不够的：bootstrap 里列着这个
    Envoy 版本**认识的全部**过滤器（链上有没有它都列），路由的
    `typed_per_filter_config` 又把按路由配的过滤器名写一遍 —— 而 JSON 对象的键
    是**按字母序**打印的，在那儿看到的是 `cors` 排在 `fault` 前面，跟链的顺序
    无关。链本身只有一处：连接管理器（HttpConnectionManager）里的
    `http_filters` 数组。用例用 `jq` 取那个数组（T80、T81）。
20. **客户端侧的两个计时器只能靠计数器区分**。`requestHeadersReceivedTimeout`
    和 `requestReceivedTimeout` 都回 408，光看状态码分不出是哪个干的。请求头
    收齐时头那个计时器就被解除了，所以两个用例各写一种"没写完"的请求，再拿
    Envoy 自己的 `downstream_rq_header_timeout` / `downstream_rq_timeout` 两个
    计数器交叉验证 —— 还得断言另一个没动（T83）。
21. **连接上限数的是连接，而且是每个 Envoy 实例各数各的**。它数的是**还开着
    的连接**，不是请求：keep-alive 的连接一直占着位置。手册里也写明了这个限制
    在不同代理之间**不共享** —— 代理池多副本时，得按副本数算期望值（T84）。
22. **`:scheme` 在链路上看不见**。上游是 HTTP/1.1 就没有伪头，`:scheme` 不会
    发给后端；`x-forwarded-proto` 也不跟着变（那是 `scheme_to_overwrite` 管
    的）。唯一能看见的地方是代理自己的访问日志里的 `%REQ(:SCHEME)%` —— Envoy
    的路由器是就地改下游那张 header map 的，日志读的就是改过之后的那张（T86）。
23. **一个 Gateway 只挂得下一份 `ClientTrafficPolicy`**。想在同一个网关上对比
    两种设置（比如 `Preserve` 和 `MatchBackend`），得用 `targetRefs` 里的
    `sectionName` 把两份策略挂到不同的 listener 上 —— 这是这份 CRD 里少数
    几个支持 `sectionName` 的策略之一（T86）。
24. **后端比计时器快，用例就白写了**。测客户端侧的计时器时，后端得**故意慢**：
    它要是立刻就答，200 会先到，网关那 408 根本轮不到 —— 状态码断言照样"通过"，
    但证明的是"后端够快"。conformance 的 echo 镜像认 `?delay=<时长>`，正好用来
    把后端按在原地（T83）。
25. **Envoy 的计数器是按 listener 分开的，取的时候得点名**。每个连接管理器有
    自己的一套计数器（`http.<协议>-<端口>.<计数器>`），admin、readiness、stats
    这些 listener 也各有一套。取的时候不点名，第一个匹配上的往往是 **admin
    listener** 的那个 —— 它永远是 0，于是"计数器涨了"和"计数器没动"读出来
    一模一样（T83）。
26. **"跟客户端一样"是相对的**。`useClientProtocol` 里的"客户端"是**当前这条
    请求的客户端**，不是后端声明的协议。客户端说的是 h2 的话，上下游就都是
    h2，两条路由看不出差别 —— 这个用例的客户端必须是 HTTP/1.1 的普通 curl，
    而后端必须是只说 h2c 的（T89）。
27. **预连接的比例是按在途的流算的**。请求答完，流就没了，比例回到 0，多出来
    的连接被回收。计数器得**在请求还在飞的时候**读：后端得故意慢，用例还得在
    请求进行当中就去查（T90）。
28. **连接池和成功率都是按工作线程算的**。Envoy 每个工作线程一套连接池，准入
    控制过滤器的成功/失败统计也按线程分开。默认的工作线程数是 CPU 数，所以同一
    条策略在不同机器上数字不一样：预连接开几条连接、准入控制多久开始拒，都得
    看线程数（T90、T91）。
29. **后端也返 503 时，怎么知道这个 503 是谁写的**。准入控制拒掉的请求和后端
    自己的 503 在状态码上分不开 —— 得靠后端响应体里的记号，再加上过滤器自己
    的计数器 `admission_control.rq_rejected`。注意这个计数器的 stat prefix 是
    **cluster 的名字**，不是 listener 的名字 —— 按 listener 去找，读出来永远是 0
    （T91）。
30. **策略没被接受的话，什么都不会发生**。`BackendTrafficPolicy` 被拒
    （`Accepted=False`）时它根本进不了数据面，两条路由的行为就一模一样，看起来
    像"这个设置没用"。所以这四个用例都先查策略的状态（T88–T91）。
31. **`backendPriority` 只能挂在 backendRef 上**。挂在 rule 的 filters 上会被
    Envoy Gateway 拒掉 —— 一条 rule 的过滤器对每个 backendRef 都一样，统一的
    优先级说明不了任何事。路由直接变成 `Accepted=False`（T93）。
32. **优先级本身不挪流量**。Envoy 往优先级**数字最小**的那一级发，只有它不健康
    了才轮到下一个 —— 0 是**最高**优先级。所以光配优先级没用，必须配主动健康
    检查，否则低优先级的后端永远轮不上（T93）。
33. **filter context 是包装对象，不是普通的 Lua 表**。`ctx["key"]` 拿到的是 nil，
    得用 `ctx:get("key")`，遍历用 `pairs()`。控制面把它放进路由的
    `LuaPerRoute.filter_context`，请求和响应两个方向读的是同一份（T94）。
34. **影子模式下处理器的答复一律不采纳**。`shadowMode` 对应 Envoy 的
    `observability_mode`：请求和响应照样发过去（处理器的日志里有记录），但它加
    的请求头、响应头都不生效。"答复没生效"和"处理器压根没跑"长得一模一样 ——
    只能靠处理器自己的日志分开（T95）。
35. **改写 Host 之后，原始 Host 去哪儿了**。默认追加到 `X-Forwarded-Host`；
    `appendXForwardedHost: false` 之后那个头**根本不发** —— 后端那边看到的是
    "什么都没有"，不是"空字符串"（T92）。
36. **优雅退出的三个设置是写进代理的 Deployment 的**。`drainTimeout` /
    `minDrainDuration` / `healthCheckFailureDelay` 是给 shutdown manager 的参数，
    在代理的 Deployment 里能看到（`--drain-timeout=20s` 之类）。光看 EnvoyProxy
    的 spec 什么也证明不了 —— 设置没到数据面的话，行为跟默认值（60 秒）一模一样
    （T96）。
37. **排空超时到了，连接是被砍断的**。排空的意思是"在飞的请求服务到底"，但这只
    有在它**比排空超时短**的时候成立：超时的请求等不到答案，连接直接断掉。测这个
    用例得让后端慢过排空超时，而且客户端自己放弃的时间要留得比超时长，否则分不清
    "被网关砍断"和"客户端自己超时"（T96）。
38. **合网关和合后端挂在 GatewayClass 级别的 EnvoyProxy 上**。写在 Gateway 的
    `infrastructure.parametersRef` 里不管用 —— 合并是"这个类里的所有网关"的性质，
    不是单个网关的（T97、T98）。
39. **合并之后 listener 的三元组必须唯一，被拒的是较新的那个**。同一个端口被两个
    网关用了，Envoy Gateway 按**创建时间**挑一个留下。被拒的那个网关状态是
    `Accepted=False`（原因 `ListenersNotValid`），但它的 listener 上**没有**
    `Accepted` 条件 —— listener 上报的是 `Conflicted=True`（原因
    `HostnameConflict`）和 `Programmed=False`（原因 `Invalid`）。所以"listener 上
    没有 `Accepted` 条件"这句话，在别的场景里是"还没定"，在这里却是"被拒了"。
    创建时间只有秒级精度，所以别去指定"谁赢"，断言"恰好一个被接受、一个被拒"就
    够（T97）。
40. **cluster 的名字里没有后端的名字**。Envoy Gateway 给一条路由规则生成一个
    cluster，名字是 `httproute/<ns>/<route>/rule/<n>` —— 两个路由指向同一个后端，
    名字上一点都看不出来。数 cluster 得去 config_dump 的**端点段**里数"指向这个
    后端 Pod 地址的 cluster"（T98）。
41. **config_dump 的端点段要显式要**。`/config_dump` 默认**不带** EDS 端点 ——
    端点在 `EndpointsConfigDump` 里，只有 `?include_eds` 才有。不加这个参数，每个
    cluster 看起来都是空的，"指向这个后端的 cluster 有几个"数出来永远是 0 —— 看着
    像"合后端没生效"，其实是 dump 没带端点（T98）。
42. **404 `route_not_found` 有两种来路，症状一模一样**。一是代理手里**没有**路由
    配置（listener 还在，请求也打得进去，Envoy 自己答 404）；二是路由配置**有**，
    但**没有一条路由匹配这个路径**。两种情况的访问日志都是
    `response_code_details: route_not_found`、`response_flags: NR`、
    `upstream_cluster: null`，后端那边什么都没有 —— 看起来都是"代理坏了"。
    Gateway API 的 `PathPrefix` 在 Envoy 那边是 **path separated prefix**：
    `/shutdown` 匹配 `/shutdown` 和 `/shutdown/...`，**不匹配** `/shutdown-drain`。
    T96 一开始就栽在这里：请求打在 `/shutdown-drain` 上，路由的前缀却是
    `/shutdown`。分得清的办法有两条：看**路由配置的名字**在不在数据面里
    （Envoy Gateway 起的是 `<命名空间>/<网关>/<listener>`），再看**在飞请求**
    （`upstream_rq_active`）—— 请求真的到了后端，才说明路径匹配上了（T96）。
43. **extProc 的"干净的关闭"不是错误**。`failOpen: false`（加上 `statusOnError`）
    说的是"**处理器调不通**的时候拦下"：调用**出错**的时候 Envoy 答
    `statusOnError`。但处理器**被关掉**的时候，那条 gRPC 流是**干干净净地关掉**
    的 —— Envoy 把它当成"处理器说完了"，于是请求**照样放行**（200）。下一条请求
    才开新流，连接被拒，这次**才是错误**，请求被拦下。所以"处理器没了之后
    `failOpen: false` 会拦"这条断言**不能只问一次**：要问到它被拦为止。
    还有一点：处理器是不是真的没了，要看**它的 Service 还有没有端点** ——
    处理器设的头（`extproc=true`）不见了，只能说明**这一条**流断了，说明不了
    处理器已经不在了（T68）。
44. **SNI 不写下来，用的是下游的 Host 头**。网关是拿**握手时用的那个名字**去
    核对后端证书的，所以那张证书里得**有那个名字**。`Backend.spec.tls` 里写死的
    `sni` 和 `autoSNIFromEndpointHostname` 是**两回事**：前者是写死的名字，后者是
    endpoint 的主机名（也就是 Service 的 DNS 名）；两个**互斥**，都填会被拒。都不
    填的时候，Envoy Gateway 让 Envoy 用**下游的 Host 头**当 SNI —— 那是客户端访问
    网关用的名字，对着一张按 Service DNS 名字签的证书来说是错的（T99）。
45. **CORS 的来源正则要匹配整个 Origin，端口也在里头**。`https://preview-123.example.com`
    匹配上了，`https://preview-123.example.com:8443` 匹配不上 —— 正则是拿整个
    Origin 头去比的。另外 `allowCredentials: true` 不能跟来源 `"*"` 一起用
    （规范如此）（T100）。
46. **CORS 的 `exposeHeaders` 只在实际请求的响应上，预检响应里没有**。Envoy 的
    CORS 过滤器处理预检时自己写响应头，只写 allow-origin / allow-credentials /
    allow-methods / allow-headers / max-age；`access-control-expose-headers` 是
    走 `encodeHeaders`（也就是实际请求那条路）才写上去的。拿预检响应去断
    `exposeHeaders` 会断不到（T100）。
47. **`failOpen` 说的是"服务调不通"，不是"服务拒绝"**。两个字段同名、默认值也相同
    （false），但一个是扩展处理器（extProc，T68），一个是认证服务（extAuth，
    T101）。认证服务还在、它拒绝的时候，两条路由**都是** 403 —— `failOpen` 对此
    没有意见；服务没了的时候，`failOpen: false` 才用 `statusOnError` 拦下、
    `failOpen: true` 才放行。`statusOnError` 的**默认值是 403**，跟"服务自己拒绝"
    的 403 长得一模一样 —— 想把这两种情况分开，要么把 `statusOnError` 改成别的
    码，要么**先确认服务真的没了**（看它的 Service 还有没有端点）（T101）。
48. **`targetSelectors` 的 `group` / `kind` 都是必填的，而且 ClientTrafficPolicy
    只能选 Gateway（或者 ListenerSet）**。`kind` 没有默认值，省了会被 API server 拒。选中的资源一般
    是**路由**（HTTPRoute）；但 ClientTrafficPolicy 配的是 **listener**，它的选择器
    挑的是 **Gateway** —— 按标签挂它，得先给**网关**打标签（T102）。
49. **代理 Pod 的资源请求加起来能比节点的额度还多**。调度器看的是 Pod 的**请求**，
    不是它真正用掉的：CI 的 runner 只有 4 个核，而 Envoy Gateway 给代理容器的
    **默认**请求是 100m CPU / 512Mi 内存 —— 30 个代理 Pod 加起来 3 个多核，加上
    控制面和后端就顶到了节点的 allocatable。顶满了以后调度器开始**拒绝**新的 Pod：
    它一直 Pending、没有节点，事件里只有一句 `Insufficient cpu`，而 Gateway 那边
    说的是 `Envoy replicas unavailable` —— 看着像 Envoy 自己的问题，其实是**排在
    最后那个** Pod 排不上队（这一批里是跟新用例毫无关系的 `eg-poc-mb-plain`）。
    所以每个网关的代理都带一份小的请求（20m / 128Mi：请求只是预约，上限还是
    `limits` 说了算），dump 里也会把节点的 allocatable 和所有 Pod 的请求列出来
    （`node-capacity.txt`）。
50. **指向 Service 的后端，端点没有主机名**。`type: KubernetesService` 的端点
    是从 EndpointSlice 里取的 **Pod IP**，EndpointSlice 里那个主机名（Pod 的名字）
    **不往下传** —— 所以 `autoSNIFromEndpointHostname` 没有名字可跟，API server
    会直接拒（"KubernetesService type cannot use autoSNIFromEndpointHostname"）。
    剩下的 SNI 是 Envoy 自己的 `auto_sni` 给的：**下游的 Host 头**，也就是网关
    自己的名字，既不是 Service 的 DNS 名字，也不是 Pod 的名字 —— 拿它去校验
    后端证书必然失败（T103）。
51. **`appProtocols` 是 Backend 说了算，Service 端口只在 Backend 不说话时才算**。
    `Backend.spec.appProtocols`（`gateway.envoyproxy.io/h2c|ws|wss`）压过 Service
    端口上的 `appProtocol`（`kubernetes.io/...`）。而 Service 端口写 `ws` 还有
    一层意思：**上游强制 HTTP/1.1**（WebSocket over HTTP/2 少见），对着只说 h2c
    的后端就是一句 `400 Expected h2c request`（T104）。
52. **策略合并是按字段并的，列表是整个换掉的**。`mergeType` 把路由那份并进最近
    的父策略：父策略有、子策略没提的字段留着，子策略提了的赢；但**列表没有合并
    策略标记**，两种合并类型（`StrategicMerge` / `JSONMerge`）在这点上一个样
    —— 列表整个换掉。不写 `mergeType` 则是**不并**：最具体的那份说了算，父策略
    的字段**对这条路由直接消失**（T105）。`Replace` 不是合法的值，API server
    有 CEL 规则挡着。

53. **`"0s"` 是把超时关掉，不是"立刻超时"**。`timeouts.request: "0s"` 落到 Envoy
    是 `timeout: 0s` —— 零秒的**路由**超时，意思是"这一条没有超时"。反过来，
    什么超时都不写的时候，Envoy 自己的默认是 **15 秒**（用户手册里写着），而
    那 15 秒**不会**出现在 config_dump 里：dump 里没有 `timeout` 字段 ≠ 没有
    超时（T106）。
54. **`backendRequest` 是不是"整个请求的超时"，看这条规则有没有重试**。同一个
    字段：没有 `retry` 就是路由的 `timeout`，有 `retry` 就是重试策略的
    `per_try_timeout`。光看状态码分不出来（都是 504），得靠**计数器**：
    `upstream_rq_timeout` 是路由超时，`upstream_rq_per_try_timeout` 是单次尝试
    超时（T107）。
55. **一次尝试超时了，默认触发条件下不重试**。Envoy 只有在重试策略里写了 `5xx`
    或者 `gateway-error` 的时候才重试一次超时的尝试；默认触发条件
    （`connect-failure,refused-stream,unavailable,cancelled,retriable-status-codes`）
    里**没有** `5xx`，而 `retriable-status-codes` 管的是**状态码** —— 超时没有
    状态码。所以标准 API 的 `retry.codes: [504]` 也不会让超时被重试：实测写了
    `attempts: 2` 的那条路由只有一次尝试（`upstream_rq_retry` 不动）（T107）。
56. **计数器是每个代理副本各算各的**。请求落到哪个副本上，那个副本的计数器
    才动 —— 只读**一个**副本的话，差值可能是 0，"计数器没动"和"计数器涨了"
    读出来一样。得**整个代理集群加起来**（T107、T111）。
57. **UDP 的 Service 端口是 `protocol: UDP`**，Envoy Gateway 自己建好，不用手写；
    但 k3s 的 ServiceLB 只转发 TCP，所以 UDP 的用例只能在集群内访问（客户端是
    集群里的 pod）。UDP 后端**不能用 `udpSocket` 就绪探针** —— API 服务器直接
    拒（"strict decoding error: unknown field"），没有就绪探针的 Pod 照样起
    得来（T111）。
58. **UDP 的代理是不透明的**：后端看到的是**网关**的源地址，不是客户端的。
    手册上明写着这一点，所以用例只能断言"数据报原样回来了"，不能断言"后端看到
    了客户端的地址"（T111）。
59. **权重是"这一条规则里的比例"，不是"全局的百分比"**。Gateway API 的说法是
    "weight divided by the sum of the weights in **this** BackendRefs list" ——
    两条规则各写各的权重，互不相干。想跨规则凑一个全局比例是凑不出来的：第一条
    规则先把请求接走了，第二条规则的权重**根本不会被看到**。同一批里写的 90 和
    10 说的是那一条规则的两个 backendRef 之间 9:1（T112）。
60. **Envoy Gateway 的加权落在 EDS 的 locality 上，不是 `weighted_clusters`**。
    config_dump 里那条分流的规则只有**一个** cluster：一个 backendRef 一个
    locality，`locality.region` 写成 `<cluster>/backend/<j>`，权重在
    `load_balancing_weight` 里（90 和 10），locality 里面的 endpoint 权重是 1。
    在 dump 里找"权重"要找对地方 —— 找 `weighted_clusters` 什么也找不到（T112）。
61. **后端的答复带换行，curl 的 `-w` 就落到了下一行**。`http-echo` 的答复是
    `backend-v1\n`，`curl -w '|%{http_code}'` 把它接在后面 —— 中间隔着那个
    换行。按行读的时候，一行是 body、一行是状态码，**body 那行里没有 `|`**，
    "取 `|` 后面的状态码"取出来的就是 body 自己。这样的请求会被算成"没有状态
    码"而**悄悄漏掉**，用例数出来的次数比真正发出去的少（T112）。

62. **主动健康检查的判据，Envoy Gateway 默认只认 200**。不写 `expectedStatuses`
    时，config_dump 里是 `expected_statuses: 200-201`；Envoy 自己默认是 200 到
    399。后端答一个 302，在 Envoy Gateway 下是失败，在 Envoy 默认下不是（T113）。
63. **答复的状态码不对，阈值就被忽略**。`unhealthyThreshold: 3` 拦不住一个答
    302 的后端 —— Envoy 的手册写着，状态码不在 `expected_statuses` 里的时候这个
    阈值**不算**，主机立刻出池。实测 1 次失败就出池（T113）。
64. **探针超时没有单独的计数器**。超时是 `health_check.failure` **加**
    `health_check.network_failure`（"没有答复的失败"）。想知道超时了多少次，只能看
    network_failure —— Envoy 的计数器里没有"超时"这一项（T113）。
65. **admin 接口的 `filter` 是正则，要匹配整个名字**。两个健康检查集群的名字只差
    一个中间的 `-tcp`，过滤器停在 `/rule/0` 就只找得到一个集群的计数器，另一个
    一直是 0 —— 看起来像"那个探针根本没跑"（T113）。
66. **没走过流量的集群按 60 秒探**。Envoy 的 `no_traffic_interval` 默认 60 秒，
    策略里的 `interval: 5s` 对它不生效。先发一点流量过去，探针才按 5 秒的节奏
    跑（T113）。
67. **出池的主机照样接请求**。没有健康的主机可挑的时候，Envoy 会回退到出池的
    主机上，所以"请求还是通了"说明不了健康检查的状态。要看的是
    `membership_healthy` 和 `health_check.*` 这几个计数器（T113）。
68. **网关看到的源地址，不一定是客户端发出去的那个地址**。IP 黑白名单（`principal
    .clientCIDRs`）比的是**网关看到的对端地址**，而那个地址**在路上可能被改
    写**：CI 里 k3s 就装在跑测试的那台机器上，runner 是节点本身，它发给
    LoadBalancer 地址的数据报是**节点自己发出来的**，kube-proxy 对"本机发出来
    的"流量（`--src-type LOCAL`）做伪装，源地址变成节点的 cni0 地址
    （`10.42.0.1`）—— **在 Pod 网段里**。于是"放行 Pod 网段"这条规则把集群外
    的 runner 也放进来了，数据报回得来。集群不是跑测试的机器时没有这回事，
    runner 的地址（`172.17.0.1`）被保留着，同一条规则把它挡在外面（T117）。
69. **q 值打平时，是策略里列表的顺序说了算，不是请求头里的顺序**。
    `Accept-Encoding: gzip, br` 和 `Accept-Encoding: br, gzip` **没有区别** ——
    决出胜负的是 `BackendTrafficPolicy.spec.compressor` **列表**里谁在前面
    （CRD 原文：*"Order matters: The first compressor in the list is preferred when
    q-values in Accept-Encoding are equal."*）。落到数据面上：每个算法一个压缩
    过滤器，**链的顺序是固定的**（brotli → gzip → zstd，跟列表无关），而**列表里
    第一个**的那个过滤器带 `choose_first: true` —— 换列表就是换那个 true 的位置，
    请求头怎么写都没用（T123）。
70. **"30 字节"是默认值，不是下限**。手册说"比 30 字节小的答复不会被压缩（Envoy
    强制）"，但 Envoy **没有**这个下限 —— 30 只是 `minContentLength` 的**默认值**。
    CRD 的 pattern 只要求一个**正数**，所以 API 服务器照收 10，Envoy Gateway 报
    `Accepted=True`，Envoy **照做**：阈值写成 10，10 字节的答复**被压缩**了，9 字节的
    没有。文档里的下限不在代码里，就不在（T123）。
71. **压缩会把强 ETag 弄掉**。压缩改了答复的内容，强 ETag（`"..."`，它说"答复**就是**
    这个字节"）就不成立了，Envoy 把它**删掉**；弱 ETag（`W/"..."`，它说"答复**像**
    这个"）留着。想拿 ETag 当缓存的键，得用**弱**的那种，或者别压缩（T123）。
72. **网关 API 的元数据：路由不带 sectionName，策略不带 cluster**。手册说来源里
    也有 sectionName（"when applicable"），实测**只有 listener 有** —— 路由的来源
    里没有，哪怕它的 `parentRefs` 写了 `sectionName`；而策略（`policies`）挂在
    **路由的 match** 上，**cluster 只有来源、没有策略**（cluster 的名字是
    `httproute/<命名空间>/<路由>/rule/<i>`，容易和路由搞混）。找元数据的时候别
    顺着"名字像路由"去找 —— 那会把 cluster 的元数据当成路由的（T129）。
73. **前端的密码套件列表管不到 TLS 1.3**。`ClientTrafficPolicy.spec.tls.ciphers`
    只管 TLS 1.0-1.2（CRD 原文：*"This setting has no effect for TLS 1.3"*）——
    所以"只允许这一个套件"的 listener，**TLS 1.3 的客户端照样通**（用的是 TLS
    1.3 自己那套）。而且这个列表是**收窄**：不在列表里的套件（哪怕在 Envoy 的
    默认列表里）就没有共同套件，握手直接失败 —— 别把"配置里写了列表"当成
    "只有这些套件能连上"（T124）。
74. **CRD 里的 CEL 校验会替你拒掉两种组合**：`minVersion: "1.3"` 配 `ciphers`
    （那个列表在 1.3 里根本没有作用）和 `minVersion` 大于 `maxVersion`。被拒的
    策略**根本不会被创建** —— 不是"创建了但不生效"，所以"策略存在"不能证明
    "策略生效了"（T124）。
75. **没有策略的 listener，配置里连 `tls_params` 都没有**。TLS 版本范围**不是**
    网关自己写进配置的 —— 是 `ClientTrafficPolicy` 写进去的，而且**只要有策略
    碰这个 listener**，哪怕那份策略的 `tls` 一节**一个字都没有**，范围照样被写
    进去（Envoy Gateway 源码里的注释：*"Make sure that the negotiated TLS
    protocol version is as expected ... regardless of if TLS parameters were used
    in the ClientTrafficPolicy or not"*，它写的是 TLS 1.2 到 1.3）。所以
    "没有策略的 listener"在 config_dump 里是**没有 `tls_params` 这个键**，不是
    "空的版本范围" —— 读出来 `TLSv1_2` / `TLSv1_3` 的那些 listener，多半是**有**
    策略的（哪怕策略跟 TLS 无关）。真正的范围那时候是 Envoy 自己的默认值
    （TLS 1.2 到 1.3），得靠**握手**去证明，不能靠读配置（T124）。
76. **Passthrough 的 listener 在 config_dump 里连传输套接字都没有**。它不握
    手，所以没有 `transport_socket`、没有 `common_tls_context`、没有证书 ——
    "找不到证书"是对的，别去找（Terminate 的那个才有，证书名是 SDS 的名字
    `<命名空间>/<Secret>`）。别把"传输套接字是空的"和"没有传输套接字"搞混：
    前者是读错了字段，后者才是 Passthrough 的样子（T125）。
77. **"客户端没有答复"说明不了"请求没过去"**。Passthrough 那条客户端拿到的是
    **000** —— 后端收到的是密文，它答不了。而"请求根本没到后端"在客户端那边
    也是 000，**长得一模一样**。要证明"连接确实到了后端"，看集群的
    `upstream_cx_total`（前后对比）；要证明"后端收到的是密文"，看**后端自己的
    日志**（`socat -v` 的日志里有 ClientHello 的 SNI，没有 `GET /`）（T125）。
78. **TCPRoute 不看 SNI，TLSRoute 看**。一个 listener 挂了 `TCPRoute`，那么这个
    listener 上的连接**全去同一个后端**（手册：*"TCPRoute does not inspect SNI,
    so each backend needs its own listener"*）；挂了 `TLSRoute`，同一个 listener
    上可以挂好几条路由，**客户端要的名字**（SNI）决定去哪一个。想在同一个端口
    上按名字分流，就得用 `TLSRoute`（T125）。
79. **TCP/TLS 路由的 cluster 名字以 `rule/-1` 结尾**。`HTTPRoute` 的 cluster 是
   `httproute/<命名空间>/<路由>/rule/<规则的序号>`（`rule/0`），而 `TCPRoute` 和
   `TLSRoute` **没有规则**可编号 —— 它们的 cluster 是
   `tcproute/eg-poc/eg-poc-tls-term/rule/-1`、
   `tlsroute/eg-poc/eg-poc-tls-term-pass/rule/-1`。按名字找 cluster 的正则要是
   只认数字，就永远找不到它们（T125）。
80. **没有 `httpUpgrade` 的那条路由，匹配不上 CONNECT 请求**。它的 match 还是
   path match，而 HTTP/1.1 的 CONNECT **没有路径** —— 客户端拿到的是 **404**
   （路由没匹配上），不是 Envoy 那个"CONNECT 支持**默认是关的**"的 **403**
   （*"Envoy CONNECT support is off by default (Envoy will send an internally
   generated 403 in response to CONNECT requests)"*）—— 那个 403 是"路由匹配上了、
   但那条路由不许升级"时的答复。别把"路由被匹配了"当成"CONNECT 能用"，也别把
   404 当成 403（T126）。
81. **`connect.terminate: true` 在 xDS 里是空的 `connect_config: {}`**。Envoy 现在
   的 `ConnectConfig` 里**没有** `terminate` 字段（只有 `proxy_protocol_config` 和
   `allow_post`）—— **它在不在**才是"网关终结"和"转给后端"的区别。在 xDS 里找
   `terminate` 这个字段是找不到的（T126）。
82. **两种模式下后端看到的东西不一样**：转发的后端**看得见 CONNECT 请求行**（连
   请求头一起），终结的后端**只看得见负载**。只看客户端分不出来（两种模式下负载
   都穿过去了，答复也都有）—— 得看**后端自己的日志**（`socat -v`）（T126）。
83. **CONNECT 的负载不能带 `Content-Length`**。Envoy 对 CONNECT 请求带了一个不是 0
   的 `Content-Length` 直接答 **400**（*"a payload with a CONNECT request has no
   defined semantics, and may be rejected"*），带 `Transfer-Encoding` 答 **501**。
   CONNECT 的请求头一过，连接上剩下的字节就是**隧道里的数据**了（T126）。
84. **上游那头得答 2xx，隧道才起得来**。转发模式是**后端**终结 CONNECT，Envoy
   等的是**后端的答复**：只有 **2xx** 才把这条连接当成隧道（Envoy 的 HTTP/1 客户端
   编解码器：状态码在 200 到 300 之间、而且答的是 CONNECT 请求，才"进升级模式"）。
   **101 是临时答复**（1xx），Envoy 把它当临时答复转给客户端，隧道**根本没起来**
   —— 负载也就回不来。顺带一句：socat 的参数撑不住 `printf`（引号和换行都被它拆
   掉了，shell 拿到一条坏命令就死了，后端一个字节也不答，网关拿到 **503**）——
   后端的答复得写成 **ConfigMap 里的脚本**（T126）。
85. **GRPCRoute 自己没有超时字段**，超时得靠一条 `BackendTrafficPolicy` 挂在**那条
   路由**上（`targetRefs` 里写 `kind: GRPCRoute`）。而且**一条 GRPCRoute 只能挂
   一条** BackendTrafficPolicy —— 手册：*"A GRPCRoute can have at most one
   BackendTrafficPolicy attached to it; a second policy targeting the same route is
   rejected as Conflicted"*。所以三个旋钮得分给三条路由（一条路由上挂三个旋钮的
   写法根本创建不出来）（T127）。
86. **默认的请求超时是 15 秒，而且它盖的是整个上游答复**。Envoy 的路由文档：*"This
   spans between the point at which the entire downstream request (i.e. end-of-stream)
   has been processed and when the upstream response has been completely processed"*
   —— 它**不是**"等答复头的超时"，所以**长流会被砍**。想放行长流，得
   `requestTimeout: 0s`（把它关掉），再用 `maxStreamDuration` 单独给流一个上限
   （T127）。
87. **空闲超时不是"流的最长时长"**。Envoy 的 `idle_timeout` 文档：*"Each time an
   encode/decode event for headers or data is processed for the stream, the timer will
   be reset"* —— **流在动，计时器就一直被重置**。每 1 秒一个帧的流活了 9 秒（比空闲
   超时 2 秒长得多），**照样通**。拿空闲超时当"流能活多久"的限制，就会砍掉健康的
   长流（T127）。
88. **流被砍的时候客户端看到什么，取决于答复头到没到**。Envoy 的 `idle_timeout`
   文档：*"If the timeout fires, the stream is terminated with a 408 Request Timeout
   error code if no upstream response header has been received, otherwise a stream
   reset occurs"*。答复头**还没到**的那次（后端 20 秒后才答复）拿到的是**网关自己
   编的答复**（trailers-only 的 gRPC 答复，见下一条）；答复头**已经到过**的流被
   砍，是**流重置**（客户端看到流错误，不是状态码）。两种情况别当成同一个（T127）。
89. **网关自己编的那个答复是 gRPC 的答复，状态在 trailer 里**。Envoy 内部那个答复
   是 **504**（*"upstream request timeout"*），但**发给客户端的时候不是 504**：
   gRPC 的请求一律被改成一条 **trailers-only** 的答复 —— **HTTP 200**、
   `content-type: application/grpc`、**状态在 trailer 里**、**正文一个字也没有**
   （Envoy 的 `prepareLocalReply`）。所以客户端读到的是 **0 个帧**、**没有错误**，
   状态得从 trailer 里读；**HTTP 状态码在这里什么也说明不了**。而那个 gRPC 状态
   是 **14（UNAVAILABLE）** —— gRPC 的对照表里 **504 → UNAVAILABLE**（Envoy 自己
   的 `httpToGrpcStatus`）；手册在验证那一节里写的 *"a unary call that exceeds
   requestTimeout returns gRPC status DEADLINE_EXCEEDED (HTTP 504)"* **对不上**，
   DEADLINE_EXCEEDED 是 `maxStreamDuration` 那条路的状态（T127）。
90. **把请求超时刻成 `0s`，空闲超时也跟着变成 `0s`**。Envoy Gateway 怕**空闲超时
   比请求超时短**（流先被空闲超时砍掉，请求超时还没到），所以没有策略写空闲超时时
   它拿请求超时当空闲超时；请求超时一关，空闲超时也就一起关了（`idle_timeout: 0s`，
   也就是**没有**空闲超时）。看 config_dump 的时候别把这个当成"策略写了空闲超时"
   （T127）。
91. **健康检查日志有两个开关的地方**：`EnvoyProxy.spec.telemetry.healthCheckLog` 管的是
   **这个网关的所有 xRoute 集群**，`BackendTrafficPolicy.spec.healthCheck.active.healthCheckLog`
   管的是**一个集群**，而且**后者赢**（手册：*"takes precedence over the
   EnvoyProxy.spec.telemetry.healthCheckLog for that specific cluster"*）。想在**一个**
   网关里比较两种设置，就得一个用网关那条、一个用策略那条（T128）。
92. **`matches` 里失败的和成功的得各写一个**。API 文档：*"If any failure type is
   specified then a success type must also be specified, and vice versa."* 只写
   `Success`（或者只写 `FailureSeriesStart`）的清单**创建不出来**（T128）。
93. **不写 `matches` 是"全都记"，不是"什么都不记"**。Envoy 那两个开关
   （`always_log_health_check_success` / `always_log_health_check_failures`）的默认值
   是 `false`（默认只记主机被加进池子的那一次），是 Envoy Gateway 在 `matches` 省略
   的时候**替它把开关打开**的（API 文档：*"When omitted or empty, all events are
   logged"*）。看 Envoy 的文档会以为默认什么都不记 —— 那是 Envoy 的默认，不是
   Envoy Gateway 的（T128）。
94. **没有流量的集群，探针是每 60 秒一次**，不是配置里写的间隔（Envoy 的 "no traffic
   interval"）。用例要**一边看探针一边发流量** —— 否则等的是一分钟一个的探针，看着
   像"日志不动了"（T128）。
95. **健康检查的事件和别的行混在同一份容器日志里**，而且**别的集群的事件也在里面**。
   找事件得靠两样：行里有 `health_checker_type`，而 `cluster_name` 里带着**路由的
   名字**（cluster 的名字是 `httproute/<命名空间>/<路由>/rule/<i>`）。还有，**一行坏
   JSON 不能把后面的事件一起吞掉** —— 容器日志里什么都有（T128）。
96. **`HealthyTransition` 记的不是"成功的探针"，是"转折"**。Envoy 那边的
   `always_log_health_check_success=false` 的意思是"只记主机被加进池子的那一次"——
   也就是 `add_healthy_event`。探针一直成功的时候，这个集群**一行都不记**（除了
   主机进池子那一次）。想看"每一次成功的探针"，得写 `Success`（T128）。
97. **Overload Manager 住在 bootstrap 里，不在 xDS 那一半**。它在 config_dump 的
   **第一个**元素（`BootstrapConfigDump`）的 `bootstrap.overload_manager` 里 —— 去找
   `dynamic_resources` 是找不到它的（T130）。
98. **堆的监控和堆的动作，只有容器带内存限额的时候才有**。**没有限额是默认** —— 那个
   代理的 `overload_manager` 里**只有连接数那一个** monitor，`actions` **整个没有**。
   拿着一个代理的结论去说另一个代理，是说不通的（T130）。
99. **堆压力不是"容器的内存用了多少"**。它是**堆用量 ÷ 最大堆**，而最大堆是限额的
   **80%**。所以 `shrink_heap` 的 95% 是**容器限额的 76%**，`stop_accepting_requests`
   的 98% 是**78.4%**。而且 Envoy 量的堆**比 Kubernetes 报的容器内存小**（二进制、
   线程栈、内核内存都算在容器头上），所以**容器看着还没满，Envoy 可能已经拒请求了**
   （T130）。
100. **过载的代理照样报 ready**。**就绪探针**和**指标**那两个 listener 都写着
    `bypass_overload_manager: true`（就绪那个在 **xDS 的动态 listener** 里，指标那个
    在 **bootstrap 的 static_resources** 里 —— 两个地方都得找）。数据面那个 listener
    **没有**这个字段：proto3 的默认值不写进 JSON，**"没有这个字段"就是"不 bypass"**
    （T130）。
101. **连接数到顶的时候，Envoy 掐的是连接，不是请求**：*"Envoy rejects new connections
    until existing ones close."* —— 已经在跑的请求**不受影响**（T130）。

坑 41 和坑 42 里的解析都有对应的离线单测（`tests/unit/`），跑 CI 时几秒钟就能发现，
不用等集群搭好。这一组（T88–T91）用来读日志和计数器的解析助手也一样：
`tests/unit/test_backend_traffic_policy_helpers.sh` 守着它们 —— 读错字段的话，
两条路由会拿对方的地址和对方的计数器来比，用例照样"通过"。读后端答复里某个
字段的助手（`echo_hdr_field`）也归 `tests/unit/test_request_helpers.sh` 管：
解析错了的话，"Host 没被改"和"Host 被改成了另一个值"读出来是一样的。这一组
（T96–T98）的解析助手归 `tests/unit/test_envoyproxy_helpers.sh` 管：合网关的
代理资源是按**类**找的（不是按网关），listener 的状态和 cluster 的数量都靠
config_dump 解析 —— 读错的话，"两个网关共用一份资源"和"两个网关各有一份"读出来
是一样的。这组助手还守着一个特别容易犯的错：代理资源的引用是
`<命名空间>/<名字>`，而 kubectl 要的是**分开**的两个参数 —— 名字里还带着命名
空间的话，kubectl 根本找不到这个资源，答案永远是空的，于是一个**早就绪了**的
代理集群被硬等到超时。

金丝雀那条用例（T112）的计数助手归 `tests/unit/test_canary_helpers.sh` 管：
它把"body + 状态码"那一行拆开，分成"老后端答的""新后端答的""别的"三堆。
拆错了的话，"20 次带标记的请求全到了新后端"和"20 次里有 1 次漏掉了"读出来
是一样的。

主动健康检查那条用例（T113）的计数助手归 `tests/unit/test_health_check_helpers.sh`
管：它从 admin 接口的 `/stats` 文本里把两个集群的计数器**分开**数。读错了的话，
"HTTP 集群的探针在失败"和"TCP 集群的探针在失败"读出来是一样的 —— 两个集群的
名字只差一个中间的 `-tcp`，匹配的时候停在前缀上就会把一个集群的头数到另一个
集群里去。

同一份单测还守着这一组新加的解析助手：数据面里的**路由配置名字**（Envoy 自己
的那两条 `local_route` / `ready_route` 每个代理都有，**不是**分得清两者的东西 ——
名字才是）、**在飞请求的计数**（一个正在排空的 Pod 计数是 0，所以计数得**整个代理
集群**加起来），以及**正在被删掉的 Pod**（它还留着管理接口，但已经不接请求了，
问它等于问排空前的世界）。

这一批（T106–T111）的解析助手归 `tests/unit/test_timeout_helpers.sh` 管：
**计数器求和**（每个副本各算各的，求和错了就是"计数器没动"）、**从 config_dump
里按名字片段取一条路由**（cluster 和 route 的名字长得一样，取错了就拿到一个没有
`match` 的 cluster），以及**请求的状态码和耗时**（超时那几个用例全靠它）。

UDP 那条用例（T117）的解析助手归 `tests/unit/test_security_policy_helpers.sh` 管：
从 config_dump 里读出 UDP 代理那个**匹配器的 CIDR**（"规则现在认哪个地址"；dump
有两种形状——整个的，和只有 listener 的——读错了的话，"规则认客户端的地址"和
"规则还认整个 Pod 网段"读出来是一样的），以及**改规则的那条 patch** 的内容。
读错了的话，用例照样"通过"：被拒的数据报回得来的话，说明规则根本没改到 —— 而
那正是 CI 里翻过的那次车。

压缩那条用例（T123）的解析助手归 `tests/unit/test_compression_helpers.sh` 管：
**答复的正文有多大**（后端是 nginx，正文的长度就是路径的长度，所以大小是从外面
控制得了的）、**答复的头**（`Content-Encoding`、`ETag`）、**listener 上的压缩
过滤器**（哪几个算法、`choose_first` 在谁身上）、以及**某条路由上某个算法的调优**
（per-route 覆盖里的 `compressor_library`）。这些助手读错了，用例就**测不出差别**：
两条路由只差列表的顺序（答的算法正好相反），而链的顺序是固定的 —— 助手要是把
过滤器按名字排一下，读出来的两条路由就**一模一样**，用例照样"通过"。

元数据那条用例（T129）的解析助手归 `tests/unit/test_gateway_api_metadata_helpers.sh`
管：**从 config_dump 里挖出某个 xDS 资源的元数据**（来源和策略），以及**某个
listener 的元数据**（虚拟主机上的那个）。这两个助手读错了，用例就**测不出差别**：
cluster 的名字是 `httproute/<命名空间>/<路由>/rule/<i>`，跟路由的名字**只差
后缀** —— 助手要是按名字的前半截去匹配，读出来的是 cluster 的元数据（**没有**
策略），而"路由不带策略"和"策略挂在别的地方"读出来是一样的。listener 那边也是
一样：一个网关有好几个 listener，**每个都有自己的虚拟主机**（各自的 sectionName
不一样），助手要是只按网关名去挑，挑中的可能是**另一个** listener 的。

前端 TLS 那条用例（T124）的解析助手归 `tests/unit/test_tls_params_helpers.sh`
管：**从 config_dump 里读出某个 listener 的 TLS 版本范围和密码套件列表**（在
listener 的 transport socket 里）。读错了的话，"这个 listener 允许 TLS 1.2"和
"这个 listener 只允许 TLS 1.3"读出来是一样的 —— 而**配置里写着**允许 1.2 的
listener，握手时把 TLS 1.2 的客户端放过去，正是这一条要证明的事。

TCP 上的 TLS 终止那条用例（T125）的解析助手归
`tests/unit/test_tcp_tls_helpers.sh` 管：**某个 listener 手里的证书**、**某条
路由的集群**、**那个集群的计数器**。读错了的话，"这个 listener 有证书"和"另一个
listener 有证书"读出来是一样的 —— 而 Terminate 和 Passthrough 的差别**就在**
有没有证书上；"这个后端收到了密文"和"这个后端什么都没收到"读出来也一样 ——
所以那一条要看集群的**连接数**（`upstream_cx_total`）和**后端自己的日志**。

那些 fixture 是**从真的代理上抄下来的** —— cluster 的名字、规则的序号都是。
抄错了，单测就会替错误的解析背书：把 `rule/-1` 写成 `rule/0`，单测照样是绿的，
真跑起来却找不到那个集群（用例报"没有 cluster"）。CI 第一次跑这条用例就是这么
发现的。

HTTP CONNECT 那条用例（T126）的解析助手归
`tests/unit/test_http_connect_helpers.sh` 管：**某条路由的升级配置**
（`CONNECT` / 带 `connect_config` 的 `CONNECT` / 默认的 `websocket`）、**某条
路由是 CONNECT 匹配还是路径匹配**、**原始答复里的状态码**。读错了的话，"这条
路由终结 CONNECT"和"这条路由转发 CONNECT"读出来是一样的 —— 而那正是这一条要
证明的差别；"控制组的路由没有 CONNECT 升级"和"控制组的路由有 CONNECT 升级"
读出来也一样。

gRPC 超时那条用例（T127）的解析助手归
`tests/unit/test_grpc_timeout_helpers.sh` 管：**某条路由的三个超时**（请求超时、
流的最长时长、空闲超时）、**那几个超时里有没有某一个字段**、**客户端报告里的一个
字段**、**一个时长在不在区间里**。
读错了的话，"请求超时被关掉了"和"请求超时是 0 秒之外的值"读出来是一样的；更要紧
的是**把一条路由的超时读成另一条路由的**（四条路由的名字只差一个后缀）。找字段
的那一条要**按字段找**，不能拿子串凑 —— `"timeout=0s"` 是 `"idle_timeout=0s"` 的
子串，拿子串凑会把**空闲超时**读成**请求超时**，而那正是这条用例要分开的两件事。

那条用例的后端和客户端是**一个 Go 程序**（`tests/e2e/gateway/grpc-timeout-server`，
两种模式：`server` 是会拖时间的后端，`client` 是会报告结果的客户端）。它自己也有一
份离线单测（`go test ./...`）：**客户端是这条用例所有数字的来源** —— 客户端坏了，
用例会把"网关砍了流"读成"网关什么都没做"。单测里也有一回**网关自己编的答复**
（504 + 文本正文）：客户端得把它**当文本读**，不然会把它当帧读出一个两 GB 的
缓冲。

健康检查日志那条用例（T128）的解析助手归
`tests/unit/test_health_check_log_helpers.sh` 管：**从容器日志里找出某个集群的
健康检查事件**（一行一个 JSON）、**按种类数事件**（成功的、失败的、主机进池子的）、
**事件的种类和个数**、**事件的形状**（探针类型、主机、集群名、时间戳、**恰好一种**
事件），以及**从 config_dump 里找出某个集群的健康检查**。
读错了的话，"这个集群记了每一次探针"和"这个集群只记了转折"读出来是一样的 ——
而那正是这一条要证明的差别；更隐蔽的是**把一个集群的事件读成另一个集群的**（容器
日志里**所有集群的事件都在**，cluster 的名字是
`httproute/<命名空间>/<路由>/rule/<i>`，只差路由名的后缀）。单测里还有一行**坏
JSON**：一行坏行不能把后面的事件一起吞掉。

Overload Manager 那条用例（T130）的解析助手归
`tests/unit/test_overload_manager_helpers.sh` 管：**从 config_dump 里取出 overload
manager**、**某个监控的某个字段**（连接数、堆）、**监控和动作的名字**、**动作的
阈值**，以及**某个 listener 是不是 bypass 掉了这个管理器**。
读错了的话，"这个代理有堆的监控"和"这个代理没有"读出来是一样的 —— 而那正是这一条
要证明的差别（两个代理只差一个内存限额）；更要紧的是**把一个代理的结论读成另一个
代理的**：连接数那个数**两个代理都一样**（50000），所以**读错代理也看不出来**。
单测里还有**两份 config_dump**（一份带堆的监控和两个动作，一份不带），以及**不是
config_dump 的东西** —— 解析助手不能因为输入不是 dump 就整个崩掉。

---

## 参考

- [Envoy Gateway 文档](https://gateway.envoyproxy.io/)
- [Gateway API 规范](https://gateway-api.sigs.k8s.io/)
- [k3s ServiceLB](https://docs.k3s.io/networking/networking-services#service-load-balancer)

## License

Apache License 2.0，见 [LICENSE](LICENSE)。
