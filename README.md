# poc-k8s-gateway — Envoy Gateway on Kubernetes 完整 POC 验证

[![Envoy Gateway POC](https://github.com/dyrnq/poc-k8s-gateway/actions/workflows/envoy-gateway-poc.yml/badge.svg)](https://github.com/dyrnq/poc-k8s-gateway/actions/workflows/envoy-gateway-poc.yml)

在真实的 Kubernetes 集群（k3s）上部署 **Envoy Gateway**，并用 134 条断言把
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
docs/
  README.md                                文档索引：每个文件讲什么、覆盖哪些用例
  routing.md                               路由拓扑、路径改写、L4 TCPRoute、PROXY 协议
  request.md                               客户端侧与后端侧的旋钮、请求头、上游连接
  gateway.md                               优雅退出、合网关与后端、扩展 API 覆盖情况
  traffic.md                               金丝雀、权重、规则顺序、负载均衡、响应压缩
  health.md                                主动与被动健康检查、GRPC 探针、健康检查日志
  protocols.md                             前端 TLS、CONNECT、gRPC 超时、UDP、IP 黑白名单
  extensions.md                            认证与授权、CSRF、扩展 API、外部 SDS、Lua
  traffic-control.md                       限流、缓冲、过滤器顺序、Overload Manager
  operations.md                            镜像、ServiceLB、证书与凭据、日志与指标
  pitfalls.md                              写这个 POC 时真正踩到的坑
  manifests.md                            文档 ↔ 清单文件的双向对照（真源表 + 反向表）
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
4. `poc.sh all` → apply 清单、等待 Gateway Programmed、跑 134 条断言
5. `always()` 导出状态快照 + 访问日志 + Envoy config_dump（artifact）
6. `always()` 删除 namespace 与 Helm release

也可以手动触发并指定版本：

```bash
gh workflow run envoy-gateway-poc.yml -f eg_version=v1.10.1
```

### Gateway API conformance

**这一段还没进仓库** —— `.github/workflows/` 里目前只有两条流水线：
`envoy-gateway-poc.yml`（跑这个 POC 自己的 134 条断言）和 `docs-check.yml`（跑离线
单测）。**没有**跑官方 conformance 套件的那条。

官方 Gateway API 的 conformance 套件要 clone 外部仓库、自己建 Gateway / Route /
echo 后端，跑一遍比 POC 矩阵长得多，所以它是**另一条流水线**的事（拆出去的那次
提交是 `6820cc9`，结论是"需要单独确认外部来源后再加入"）。要单独跑的话是这样：

```bash
git clone --depth 1 --branch v1.6.1 https://github.com/kubernetes-sigs/gateway-api.git
cd gateway-api && go test ./conformance -run TestConformance -args \
    --gateway-class=eg-poc --organization=dyrnq --report-output=conformance-report.yaml
```

- 单独成作业是有意的：一条 conformance 用例挂掉不应该掩盖 POC 的结果，
  反过来也一样
- Gateway API 版本跟着 Envoy Gateway 走（v1.10.1 → Gateway API v1.6.1），
  见下面那张[验证矩阵](#验证矩阵)
- `--allow-crds-mismatch`：Envoy Gateway 装的是 experimental 通道的 CRD，
  与套件默认的 standard 通道不一致，这个开关让通道差异不至于直接判失败

### 本地

只跑离线单元测试：

```bash
bash tests/unit/run.sh
```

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

## 文档

134 条用例的详细说明按主题拆在 [`docs/`](docs/README.md) 里：每个文件讲一个主题，
里面的每一节对应一条（或一组）用例。这一页只留两样东西——**矩阵**（每条用例证明了
什么）和**怎么跑**。

| 文件 | 讲什么 |
|---|---|
| [docs/routing.md](docs/routing.md) | 路由拓扑、路径改写、L4 的 TCPRoute、下游 PROXY 协议、标准 API 的缺口 |
| [docs/request.md](docs/request.md) | 客户端侧与后端侧的旋钮、改 Host 与优先级、请求头的有序操作、上游连接 |
| [docs/gateway.md](docs/gateway.md) | 优雅退出、合网关与合后端、后端的 SNI 与 CORS、指向 Service 的后端、扩展 API 的覆盖情况 |
| [docs/traffic.md](docs/traffic.md) | 金丝雀、权重的边界、规则的顺序、负载均衡的算法、响应压缩 |
| [docs/health.md](docs/health.md) | 主动健康检查、GRPC 健康探针、探针的协议、健康检查日志、被动健康检查与熔断 |
| [docs/protocols.md](docs/protocols.md) | 前端 TLS、TCP 上的 TLS 终止、HTTP CONNECT 隧道、gRPC 的超时、UDP 的授权、IP 黑白名单 |
| [docs/extensions.md](docs/extensions.md) | 认证与授权、CSRF、EnvoyExtensionPolicy、EnvoyPatchPolicy、外部 SDS、Lua 校验级别 |
| [docs/traffic-control.md](docs/traffic-control.md) | 限流与故障注入、全局限流、请求缓冲、过滤器顺序、Overload Manager |
| [docs/operations.md](docs/operations.md) | 三种后端镜像、k3s ServiceLB、证书与凭据的运行时生成、访问日志与指标、版本固定 |
| [docs/pitfalls.md](docs/pitfalls.md) | 写这个 POC 时真正踩到的坑（101 条） |
| [docs/manifests.md](docs/manifests.md) | 文档 ↔ 清单文件的双向对照：每条用例的对象由哪个 yaml 部署（真源表 + 按清单查的反向表） |

每条用例在哪个文件里：[文档索引](docs/README.md)。

---

## 验证矩阵

`tests/e2e/gateway/poc.sh` 中每个用例独立记录结果，**任何一条失败都不会中断**，
最后统一输出 `PASS/FAIL` 汇总，退出码非 0 表示存在失败。

| # | 用例 | 清单 | 验证了什么 |
|---|---|---|---|
| T01 | cluster node is Ready | — | 集群节点就绪（k3s 安装成功） |
| T02 | Envoy Gateway controller is Available | — | 控制面 Deployment 可用 |
| T03 | GatewayClass is Accepted | [`20-gatewayclass.yaml`](tests/e2e/gateway/manifests/20-gatewayclass.yaml) | `status.conditions[Accepted]=True` |
| T04 | Gateway is Programmed | [`22-gateway.yaml`](tests/e2e/gateway/manifests/22-gateway.yaml) | `Programmed=True` **且每个 listener 都 Programmed**，并拿到地址 |
| T05 | Envoy proxy fleet is ready | [`22-gateway.yaml`](tests/e2e/gateway/manifests/22-gateway.yaml) | 数据面 Deployment 有 ready 副本 |
| T06 | HTTPRoutes are Accepted | [`23-httproute.yaml`](tests/e2e/gateway/manifests/23-httproute.yaml) | 两条 HTTPRoute 均 `Accepted=True` + `ResolvedRefs=True` |
| T07 | path prefix routing | [`23-httproute.yaml`](tests/e2e/gateway/manifests/23-httproute.yaml) | `/v1` → backend-v1，`/v2` → backend-v2 |
| T08 | header match routing | [`23-httproute.yaml`](tests/e2e/gateway/manifests/23-httproute.yaml) | `/hdr` + `x-route: v2` → backend-v2，否则 → backend-v1（规则优先级） |
| T09 | weighted traffic split | [`23-httproute.yaml`](tests/e2e/gateway/manifests/23-httproute.yaml) | `/split` 100 次请求，v1/v2 均分（容差 ±20%） |
| T10 | hostname routing | [`24-httproute-host.yaml`](tests/e2e/gateway/manifests/24-httproute-host.yaml) | `Host: v2.example.com` → backend-v2；其它 Host → 404 |
| T11 | URLRewrite filter | [`23-httproute.yaml`](tests/e2e/gateway/manifests/23-httproute.yaml) | `/rewrite` 到达后端时路径已被改写成 `/v1` |
| T12 | request header propagation | [`23-httproute.yaml`](tests/e2e/gateway/manifests/23-httproute.yaml) | 自定义头 `x-probe` 原样到达后端 |
| T13 | RequestRedirect filter | [`23-httproute.yaml`](tests/e2e/gateway/manifests/23-httproute.yaml) | `/old` 返回 301 且 `Location: /v1` |
| T14 | unmatched path returns 404 | [`23-httproute.yaml`](tests/e2e/gateway/manifests/23-httproute.yaml) | 无匹配规则 → 404（未被兜底路由吞掉） |
| T15 | HTTPS listener | [`22-gateway.yaml`](tests/e2e/gateway/manifests/22-gateway.yaml) | 443 端口 TLS 终止后 200（自签证书，`curl -k`） |
| T16 | external LoadBalancer access | [`22-gateway.yaml`](tests/e2e/gateway/manifests/22-gateway.yaml) | 集群外经 k3s ServiceLB 主机端口访问 80/443 均 200 |
| T17 | Envoy access log emitted | [`21-envoyproxy.yaml`](tests/e2e/gateway/manifests/21-envoyproxy.yaml) | Envoy stdout 日志里能查到该请求的访问日志 |
| T18 | Envoy Prometheus metrics | [`21-envoyproxy.yaml`](tests/e2e/gateway/manifests/21-envoyproxy.yaml) | admin 口 `/stats/prometheus` 有请求计数器 |
| T19 | backend down returns 503 | [`23-httproute.yaml`](tests/e2e/gateway/manifests/23-httproute.yaml) | 后端缩容到 0 → Envoy 返回 503（no healthy upstream） |
| T20 | backend recovery returns 200 | [`23-httproute.yaml`](tests/e2e/gateway/manifests/23-httproute.yaml) | 后端扩容回来 → 恢复 200 |
| T21 | TCP payload round-trips | [`25-tcproute.yaml`](tests/e2e/gateway/manifests/25-tcproute.yaml) | TCP 负载经 Envoy 原样回到客户端（TCPRoute，L4 代理） |
| T22 | TCP cluster has both replicas | [`25-tcproute.yaml`](tests/e2e/gateway/manifests/25-tcproute.yaml) | Envoy 为 TCPRoute 建了 L4 cluster，两个副本都是 endpoint |
| T23 | TCP external LoadBalancer access | [`25-tcproute.yaml`](tests/e2e/gateway/manifests/25-tcproute.yaml) | 集群外经 k3s ServiceLB 主机端口的 TCP 回环 |
| T24 | gRPC call routed (GRPCRoute) | [`26-grpcroute.yaml`](tests/e2e/gateway/manifests/26-grpcroute.yaml) | gRPC 调用按 method 匹配路由到 v1 后端；兜底规则指向 v2，响应里的 Pod 名证明命中的是 method 匹配那条 |
| T25 | TLS passthrough (TLSRoute) | [`27-tlsroute.yaml`](tests/e2e/gateway/manifests/27-tlsroute.yaml) | TLS 透传：Envoy 按 SNI 选路，密文原样转发给后端由其终止 TLS |
| T26 | proxy rollout without traffic loss | [`21-envoyproxy.yaml`](tests/e2e/gateway/manifests/21-envoyproxy.yaml) | 逐个替换 Envoy 代理 Pod，全程 150 个请求零失败，Pod UID 确实变了 |
| T27 | control plane restart self-heals | [`22-gateway.yaml`](tests/e2e/gateway/manifests/22-gateway.yaml) | 删掉 Envoy Gateway 控制面 Pod，Gateway 重新 Programmed，流量恢复 |
| T28 | basic auth enforced (SecurityPolicy) | [`28-securitypolicy-basic-auth.yaml`](tests/e2e/gateway/manifests/28-securitypolicy-basic-auth.yaml) | `SecurityPolicy` 的 basicAuth：没凭据 → 401，带凭据 → 200 |
| T29 | CORS enforced (SecurityPolicy) | [`29-securitypolicy-cors.yaml`](tests/e2e/gateway/manifests/29-securitypolicy-cors.yaml) | `SecurityPolicy` 的 CORS：带 Origin 的请求放行并回 CORS 头，预检请求由网关直接应答 |
| T30 | direct response (HTTPRouteFilter) | [`30-httproutefilter-direct-response.yaml`](tests/e2e/gateway/manifests/30-httproutefilter-direct-response.yaml) | `HTTPRoute` 的 directResponse 过滤器：不碰后端，由网关自己应答 |
| T31 | response headers modified (filter) | [`31-httproute-response-headers.yaml`](tests/e2e/gateway/manifests/31-httproute-response-headers.yaml) | 响应头改写过滤器：后端返回的头被网关改写/追加 |
| T32 | request timeout (BackendTrafficPolicy) | [`32-backendtrafficpolicy-timeout.yaml`](tests/e2e/gateway/manifests/32-backendtrafficpolicy-timeout.yaml) | 后端要 5s、策略限 1s → 约 1s 后网关自己超时 |
| T33 | retry on 5xx (BackendTrafficPolicy) | [`33-backendtrafficpolicy-retry.yaml`](tests/e2e/gateway/manifests/33-backendtrafficpolicy-retry.yaml) | 后端先返 5xx，策略重试 → 最终 200 |
| T34 | consistent hash (BackendTrafficPolicy) | [`34-backendtrafficpolicy-consistent-hash.yaml`](tests/e2e/gateway/manifests/34-backendtrafficpolicy-consistent-hash.yaml) | 一致性哈希：同一个会话标识总是落到同一个后端副本 |
| T35 | backend TLS validated (BackendTLSPolicy) | [`35-backendtlspolicy.yaml`](tests/e2e/gateway/manifests/35-backendtlspolicy.yaml) | `BackendTLSPolicy`：CA 对得上 → 200，对不上 → 握手被拒 |
| T36 | insecureSkipVerify (Backend CRD) | [`36-backend-insecure-skip-verify.yaml`](tests/e2e/gateway/manifests/36-backend-insecure-skip-verify.yaml) | Backend CRD 的 `insecureSkipVerify`（nginx 的 `proxy_ssl_verify off`）：自签证书也认；换成不对的 CA 则被拒 |
| T37 | failover on unhealthy backend | [`37-failover.yaml`](tests/e2e/gateway/manifests/37-failover.yaml) | Backend 的 fallback + 主动健康检查：主后端不健康时请求落到备用后端 |
| T38 | consistent hash by cookie | [`38-consistent-hash-cookie.yaml`](tests/e2e/gateway/manifests/38-consistent-hash-cookie.yaml) | 按 cookie 的一致性哈希：同一个 cookie 落到同一个副本 |
| T39 | upstream error replaced | [`39-response-override.yaml`](tests/e2e/gateway/manifests/39-response-override.yaml) | `BackendTrafficPolicy` 的 responseOverride：上游 503 被换成 418，正常响应不受影响 |
| T40 | external auth (extAuth) | [`40-ext-auth.yaml`](tests/e2e/gateway/manifests/40-ext-auth.yaml) | `SecurityPolicy` 的 extAuth（nginx 的 `auth_request`）：放行与否由外部认证服务决定 |
| T41 | upstream from Host header | [`41-dynamic-resolver.yaml`](tests/e2e/gateway/manifests/41-dynamic-resolver.yaml) | Backend CRD 的 DynamicResolver：上游地址从请求的 Host 头取 |
| T42 | mTLS to the backend | [`42-mtls-backend.yaml`](tests/e2e/gateway/manifests/42-mtls-backend.yaml) | 网关向上游出示客户端证书（`Backend.spec.tls.clientCertificateRef`）；后端要求证书，不带就握手失败 |
| T43 | client certificate required | [`43-client-cert-frontend.yaml`](tests/e2e/gateway/manifests/43-client-cert-frontend.yaml) | 网关要求客户端出示证书（Gateway API 的 frontend validation，nginx 的 `ssl_verify_client on`） |
| T44 | Lua filter (EnvoyExtensionPolicy) | [`44-lua-extension.yaml`](tests/e2e/gateway/manifests/44-lua-extension.yaml) | `EnvoyExtensionPolicy` 把一段 Lua 脚本装进数据面：脚本在请求和响应两个方向上都留下标记 |
| T45 | Lua filter calls a backend | [`45-lua-backend.yaml`](tests/e2e/gateway/manifests/45-lua-backend.yaml) | Lua 脚本回调一个 lookup 服务问"这请求能过吗"，并按答复放行或自己回 403 |
| T46 | external processing (extProc) | [`46-extproc.yaml`](tests/e2e/gateway/manifests/46-extproc.yaml) | 请求和响应被交给一个外部 gRPC 服务，它看到的请求路径和它改过的头都生效 |
| T47 | rate limit (BackendTrafficPolicy) | [`47-rate-limit.yaml`](tests/e2e/gateway/manifests/47-rate-limit.yaml) | 令牌桶限流：窗口内前几个请求放行、其余 429；不带租户头的请求不受限 |
| T48 | circuit breaker (BackendTrafficPolicy) | [`48-circuit-breaker.yaml`](tests/e2e/gateway/manifests/48-circuit-breaker.yaml) | 熔断：超出并发上限的请求立刻被拒（503），而不是排队等慢后端 |
| T49 | fault injection (BackendTrafficPolicy) | [`49-fault-injection.yaml`](tests/e2e/gateway/manifests/49-fault-injection.yaml) | 故障注入：延迟两秒 / 直接以 503 中止，演练下游的降级逻辑 |
| T50 | cross-namespace reference (ReferenceGrant) | [`50-shared-namespace.yaml`](tests/e2e/gateway/manifests/50-shared-namespace.yaml) | 跨 namespace 引用后端：被 ReferenceGrant 点名的可以引，没点名的被拒 |
| T51 | client IP detection (ClientTrafficPolicy) | [`51-client-traffic-policy.yaml`](tests/e2e/gateway/manifests/51-client-traffic-policy.yaml) | 用 X-Forwarded-For 还原真实客户端 IP，且不再往转发出去的头里追加对端地址 |
| T52 | path normalization (ClientTrafficPolicy) | [`51-client-traffic-policy.yaml`](tests/e2e/gateway/manifests/51-client-traffic-policy.yaml) | 转义斜杠（%2F）直接拒掉，相邻斜杠合并掉 |
| T53 | PROXY protocol (BackendTrafficPolicy) | [`53-proxy-protocol.yaml`](tests/e2e/gateway/manifests/53-proxy-protocol.yaml) | 网关用 PROXY 协议把客户端地址告诉后端（nginx 的 `proxy_protocol` 对标） |
| T54 | gRPC JSON transcoder (HTTPRouteFilter) | [`54-grpc-json-transcoder.yaml`](tests/e2e/gateway/manifests/54-grpc-json-transcoder.yaml) | JSON 请求转成 gRPC 调下游、答复再转回 JSON（nginx 做不到） |
| T55 | credential injection (HTTPRouteFilter) | [`55-credential-injection.yaml`](tests/e2e/gateway/manifests/55-credential-injection.yaml) | 网关在转发前给请求注入凭据，调用方自己不用管 |
| T56 | traffic mirroring (RequestMirror) | [`56-request-mirror.yaml`](tests/e2e/gateway/manifests/56-request-mirror.yaml) | 请求照常服务，同时复制一份给另一个后端 |
| T57 | session persistence (HTTPRoute) | [`57-session-persistence.yaml`](tests/e2e/gateway/manifests/57-session-persistence.yaml) | 标准 Gateway API 的会话保持：同一个 cookie 总是落到同一个后端 |
| T58 | bandwidth limit (BackendTrafficPolicy) | [`58-bandwidth-limit.yaml`](tests/e2e/gateway/manifests/58-bandwidth-limit.yaml) | 限后端传输的带宽（nginx 的 `limit_rate` 对标） |
| T59 | response compression (BackendTrafficPolicy) | [`59-compression.yaml`](tests/e2e/gateway/manifests/59-compression.yaml) | 按客户端的 Accept-Encoding 压缩响应（nginx 的 `gzip` 对标） |
| T60 | Wasm extension (EnvoyExtensionPolicy) | [`60-wasm.yaml`](tests/e2e/gateway/manifests/60-wasm.yaml) | 装一个 Wasm 插件进数据面（扩展 API 里唯一有沙箱的那种） |
| T61 | RewritePath (path regex rewrite) | [`61-rewrite-path.yaml`](tests/e2e/gateway/manifests/61-rewrite-path.yaml) | 用正则改写路径：`/api/users/42` → `/v2/users/42`（SCG `RewritePath` 对标） |
| T62 | StripPrefix (URLRewrite / regex) | [`62-strip-prefix.yaml`](tests/e2e/gateway/manifests/62-strip-prefix.yaml) | 剥掉开头的一段（标准 API）或两段（正则）路径段（SCG `StripPrefix` 对标） |
| T63 | PrefixPath (URLRewrite / regex) | [`63-prefix-path.yaml`](tests/e2e/gateway/manifests/63-prefix-path.yaml) | 给路径换上/加上前缀（SCG `PrefixPath` 对标） |
| T64 | SetPath (ReplaceFullPath) | [`64-set-path.yaml`](tests/e2e/gateway/manifests/64-set-path.yaml) | 整条路径换成一个固定值，原路径一点不留（SCG `SetPath` 对标） |
| T65 | StripContextPath (path regex) | [`65-strip-context-path.yaml`](tests/e2e/gateway/manifests/65-strip-context-path.yaml) | 按位置砍掉第一段，路由并不知道那一段叫什么（SCG `StripContextPath` 对标） |
| T66 | EnvoyPatchPolicy (xDS JSON patch) | [`66-envoy-patch-policy.yaml`](tests/e2e/gateway/manifests/66-envoy-patch-policy.yaml) | 直接改 Envoy Gateway 生成出来的 xDS：给一个专属 listener 的响应加上补丁加进去的头 |
| T67 | SDS certificate from an external server | [`67-sds-certificate.yaml`](tests/e2e/gateway/manifests/67-sds-certificate.yaml) | 证书不从 Kubernetes 来：Envoy 自己去外部 SDS 服务器取；取到的就是那台服务器手上那张，换证书不用重启代理 |
| T68 | extProc without the processor (failOpen) | [`68-extproc-failopen.yaml`](tests/e2e/gateway/manifests/68-extproc-failopen.yaml) | 外部处理器被下线：一条路由放行（`failOpen`），一条路由拦下（`statusOnError`）。处理器**真的没了**才算数（Service 的端点空了），拦下的那条路由要**重试到它被拦**为止 —— 干净的关闭不是错误 |
| T69 | API key enforced (SecurityPolicy) | [`69-api-key-auth.yaml`](tests/e2e/gateway/manifests/69-api-key-auth.yaml) | API key 认证：没带、带错都拒；带对了放行，而且只有客户端 id 到达后端（`x-api-client`），key 本身被剥掉 |
| T70 | JWT enforced (SecurityPolicy) | [`70-jwt-auth.yaml`](tests/e2e/gateway/manifests/70-jwt-auth.yaml) | JWT 认证：签名对着 ConfigMap 里的 JWKS 验（`localJWKS`，不联网取）；没带 token、拿别的 key 签的 token 都拒，对了才放行，`sub` 声明转发到 `x-jwt-sub` |
| T71 | authorization rules (SecurityPolicy) | [`71-securitypolicy-authorization.yaml`](tests/e2e/gateway/manifests/71-securitypolicy-authorization.yaml) | `SecurityPolicy` 的 `authorization`：读一律放行，写只放行一个团队（按请求头匹配），其余 403；规则按顺序比对，**第一条命中的说了算** |
| T72 | CSRF protection (SecurityPolicy) | [`72-securitypolicy-csrf.yaml`](tests/e2e/gateway/manifests/72-securitypolicy-csrf.yaml) | `SecurityPolicy` 的 `csrf`：改写类请求（POST 等）的 `Origin` 既不是本站也不在白名单里 → 403；GET 一律放行 |
| T73 | downstream PROXY protocol (ClientTrafficPolicy) | [`73-client-traffic-policy-proxy-protocol.yaml`](tests/e2e/gateway/manifests/73-client-traffic-policy-proxy-protocol.yaml) | 下游方向的 PROXY 协议：四层负载均衡器把真实客户端地址写进 PROXY 头，网关从里面取出来放进 `X-Forwarded-For`；不带 PROXY 头的请求在"必须要"的 listener 上被掐掉，在"可带可不带"的 listener 上照常放行 |
| T74 | request header handling (ClientTrafficPolicy) | [`74-client-traffic-policy-headers.yaml`](tests/e2e/gateway/manifests/74-client-traffic-policy-headers.yaml) | `ClientTrafficPolicy.spec.headers`：头名带下划线的放行还是拒绝、客户端的 `X-Request-ID` 留不留、Envoy 自己的 `x-envoy-*` 头发不发、Host 末尾的点去不去、请求头超限回 431 |
| T75 | passive health check (BackendTrafficPolicy) | [`75-backendtrafficpolicy-passive-health-check.yaml`](tests/e2e/gateway/manifests/75-backendtrafficpolicy-passive-health-check.yaml) | 被动健康检查（异常点检测）：后端连续返 5xx 就把它从负载均衡里摘出去，过一会儿再放回来 |
| T76 | circuit breaker thresholds (BackendTrafficPolicy) | [`76-backendtrafficpolicy-circuit-breaker-thresholds.yaml`](tests/e2e/gateway/manifests/76-backendtrafficpolicy-circuit-breaker-thresholds.yaml) | 熔断阈值：`maxConnections`（对后端开几条连接）和 `maxPendingRequests`（几个请求可以排队等连接），队列满了就立刻被拒 |
| T77 | retry timeout and trigger (BackendTrafficPolicy) | [`77-backendtrafficpolicy-retry-per-try.yaml`](tests/e2e/gateway/manifests/77-backendtrafficpolicy-retry-per-try.yaml) | 重试的两个边角：每次尝试自己的时限（超时回 504）和到底什么算"值得重试"（409 只有 `retriable-4xx` 认） |
| T78 | global rate limit (BackendTrafficPolicy) | [`78-backendtrafficpolicy-global-rate-limit.yaml`](tests/e2e/gateway/manifests/78-backendtrafficpolicy-global-rate-limit.yaml) | 全局限流：计数器放在 Redis 里，**所有副本共用一份预算**（本地限流是每个副本各算各的）；超预算的请求回 429，响应头带 `x-ratelimit-remaining: 0`（注意**没有** `x-envoy-ratelimited`） |
| T79 | request buffer limit (BackendTrafficPolicy) | [`79-backendtrafficpolicy-request-buffer.yaml`](tests/e2e/gateway/manifests/79-backendtrafficpolicy-request-buffer.yaml) | 请求缓冲上限：`BufferAndLimit` 先把整个 body 收下来再转发，超限回 413；`LimitOnly` 只抬高缓冲上限、自己不缓存 body，body 直接流给后端 |
| T80 | filter order (EnvoyProxy) | [`80-envoyproxy-filter-order.yaml`](tests/e2e/gateway/manifests/80-envoyproxy-filter-order.yaml) | 过滤器顺序（`EnvoyProxy.spec.filterOrder`）：默认顺序里**故障注入在 CORS 之前**，所以预检请求被注入的 503 掐掉；把 CORS 挪到故障注入前面，预检就有人答了（200），普通请求照样撞上注入的故障（503） |
| T81 | Lua validation level (EnvoyProxy) | [`81-envoyproxy-lua-validation.yaml`](tests/e2e/gateway/manifests/81-envoyproxy-lua-validation.yaml) | Lua 校验级别（`EnvoyProxy.spec.lua.validationType`）：`Strict`（默认）下控制面**把脚本在沙箱里跑一遍**，用了沙箱抹掉的函数的脚本在那里就被拒了（策略 `Accepted=False` / `reason=Invalid`），根本进不了数据面，挂在它上面的路由直接 500；`InsecureSyntax` 只查语法，同一个脚本直接下发到代理里跑 |
| T82 | loopback Host denied (DynamicResolver) | [`41-dynamic-resolver.yaml`](tests/e2e/gateway/manifests/41-dynamic-resolver.yaml) | Backend CRD 的 DynamicResolver：Host 头指向回环地址（`localhost` / `127.0.0.1` / `::1`）时网关直接拒（403）；同一条路由的正常 Host 照常走 |
| T83 | client-side timeouts (ClientTrafficPolicy) | [`83-client-traffic-policy-timeout.yaml`](tests/e2e/gateway/manifests/83-client-traffic-policy-timeout.yaml) | 客户端侧的两个计时器：**请求头**要在这个时限内收齐（`requestHeadersReceivedTimeout`，从第一个字节开始算、最后一个字节到达就解除），**整个请求**（头 + body）要在这个时限内收齐（`requestReceivedTimeout`）。客户端只发一半就停住，网关到点自己断（408）；两个计时器各由各的计数器作证（`downstream_rq_header_timeout` / `downstream_rq_timeout`）。后端得**故意慢**（`?delay=30s`），不然它先答，408 根本轮不到 |
| T84 | connection limit (ClientTrafficPolicy) | [`84-client-traffic-policy-connection-limit.yaml`](tests/e2e/gateway/manifests/84-client-traffic-policy-connection-limit.yaml) | 连接数上限（`connection.connectionLimit.value`）：监听器同时只接这么多条连接，超出的那条**在建连后就被关掉**（客户端连回应都收不到）；Envoy 的 `limited_connections` 计数器作证 |
| T85 | adjacent slashes (ClientTrafficPolicy) | [`85-client-traffic-policy-merge-slashes.yaml`](tests/e2e/gateway/manifests/85-client-traffic-policy-merge-slashes.yaml) | 相邻斜杠的归一化：默认 `/headers//x` 会被并成 `/headers/x`（路由匹配和后端看到的都是合并后的）；`disableMergeSlashes: true` 之后原样送到后端 |
| T86 | request scheme (ClientTrafficPolicy) | [`86-client-traffic-policy-scheme.yaml`](tests/e2e/gateway/manifests/86-client-traffic-policy-scheme.yaml) | `:scheme` 伪头：`Preserve`（默认）把客户端的 scheme 原样传下去，`MatchBackend` 改成**上游传输协议**（后端走 TLS 就是 `https`）。上游是 HTTP/1.1、没有伪头，所以看的是代理的访问日志里那个 scheme |
| T87 | x-forwarded-client-cert (ClientTrafficPolicy) | [`87-client-traffic-policy-xfcc.yaml`](tests/e2e/gateway/manifests/87-client-traffic-policy-xfcc.yaml) | 客户端证书信息往下游带（`headers.xForwardedClientCert`）：`SanitizeSet` 把头换成证书的 Subject/Issuer；没有客户端证书的 listener（同一个网关的另一个监听器）这个头就是空的 |
| T88 | routing type (BackendTrafficPolicy) | [`88-backendtrafficpolicy-routing-type.yaml`](tests/e2e/gateway/manifests/88-backendtrafficpolicy-routing-type.yaml) | 上游地址是 Service 的 **ClusterIP** 还是 **Pod IP**：`routingType: Endpoint`（默认）Envoy 直接找 Pod，`routingType: Service` 则连 ClusterIP、把挑 Pod 的活儿交给 kube-proxy。地址在代理的访问日志里（`upstream_host`） |
| T89 | upstream protocol (BackendTrafficPolicy) | [`89-backendtrafficpolicy-use-client-protocol.yaml`](tests/e2e/gateway/manifests/89-backendtrafficpolicy-use-client-protocol.yaml) | 往上游用哪个 HTTP 版本：默认按 backendRef 走（Service 上的 `appProtocol: kubernetes.io/h2c` → 上游说 h2c）；`useClientProtocol: true` 则**跟着客户端**说 —— 客户端是 HTTP/1.1，后端的 h2c 端口就回一句 `400 Expected h2c request` |
| T90 | preconnect (BackendTrafficPolicy) | [`90-backendtrafficpolicy-preconnect.yaml`](tests/e2e/gateway/manifests/90-backendtrafficpolicy-preconnect.yaml) | 预连接（`connection.preconnect.perEndpointPercent: 300`）：每条在途的流对应三条到后端的连接（一条在用、两条等着）。对照组那条路由只有一个连接。计数器得**在请求还在飞的时候**读 —— 比例是按在途的流算的 |
| T91 | admission control (BackendTrafficPolicy) | [`91-backendtrafficpolicy-admission-control.yaml`](tests/e2e/gateway/manifests/91-backendtrafficpolicy-admission-control.yaml) | 按成功率概率拒：后端连续返 5xx 之后，网关自己开始拒（503）。两种 503 靠后端那个 `backend-5xx` 的响应体区分开，再加上过滤器自己的计数器 `admission_control.rq_rejected` |
| T92 | rewrite hostname (HTTPRouteFilter) | [`92-httproutefilter-rewrite-hostname.yaml`](tests/e2e/gateway/manifests/92-httproutefilter-rewrite-hostname.yaml) | 往上游改写 Host（`urlRewrite.hostname`）：`Header` 型取请求头 `x-poc-host` 的值，`PathRegex` 型用正则从路径里算出来（`/tenant/acme/api` → `acme.example.internal`）。原始 Host 默认追加进 `X-Forwarded-Host`，`appendXForwardedHost: false` 之后那个头就没有了。跟 T24 区分：那是拿 Host **匹配**路由，这是把 Host **改掉** |
| T93 | backend priority (HTTPRouteFilter) | [`93-httproutefilter-backend-priority.yaml`](tests/e2e/gateway/manifests/93-httproutefilter-backend-priority.yaml) | 同一条规则的两个 backendRef 靠优先级做故障转移（`backendPriority`）：0 是最高优先级，Envoy 先往**数字小的**发，健康度掉了才轮到数字大的。优先级只在高优先级的后端**不健康**时才有用，所以这条路由还挂了主动健康检查；没挂检查的对照路由永远走优先级 0 那个 |
| T94 | Lua filter context (EnvoyExtensionPolicy) | [`94-envoyextensionpolicy-lua-filter-context.yaml`](tests/e2e/gateway/manifests/94-envoyextensionpolicy-lua-filter-context.yaml) | 控制面把一段 JSON 塞进 Lua 过滤器的 filter context，脚本用 `filterContext():get("greeting")` 取值 —— filter context 是个**包装对象**，用下标取值只会得到 nil |
| T95 | extProc shadow mode (EnvoyExtensionPolicy) | [`95-envoyextensionpolicy-extproc-shadow.yaml`](tests/e2e/gateway/manifests/95-envoyextensionpolicy-extproc-shadow.yaml) | 影子模式（`shadowMode`）：外部处理器照样收到请求和响应，但它的答复**不生效** —— 它加的请求头后端看不到，它加的响应头客户端也看不到。处理器自己的日志证明它确实跑了 |
| T96 | graceful shutdown (EnvoyProxy) | [`96-envoyproxy-shutdown.yaml`](tests/e2e/gateway/manifests/96-envoyproxy-shutdown.yaml) | 优雅退出（`EnvoyProxy.spec.shutdown`）：Pod 被删的时候，shutdown manager 把 listener 排空 —— **在飞的请求照样拿到 200**（连接是被排空的，不是被砍断的）；比排空超时还长的请求则被砍断，而且砍断的时间落在超时（20 秒）附近。"在飞"是从数据面看的（cluster 上的在飞请求），动手之前先确认路由配置还在数据面里、请求路径也真的匹配这条路由 |
| T97 | merged Gateways (EnvoyProxy) | [`97-envoyproxy-merge-gateways.yaml`](tests/e2e/gateway/manifests/97-envoyproxy-merge-gateways.yaml) | 合网关（`EnvoyProxy.spec.mergeGateways`）：同一个 GatewayClass 下的所有 Gateway 共用**一份**代理资源（一个 Deployment、一个 Service），Service 把每个网关的 listener 都开出来。listener 的（端口, 协议, 主机名）三元组必须唯一 —— 清单里故意放了两个同端口的网关，**较新的那个被拒**（`Accepted=False`） |
| T98 | merged backends (EnvoyProxy) | [`98-envoyproxy-merge-backends.yaml`](tests/e2e/gateway/manifests/98-envoyproxy-merge-backends.yaml) | 合后端（`EnvoyProxy.spec.mergeBackends`）：默认**一条路由规则一个 cluster**，两条路由指向同一个后端就是两个 cluster；开了这个设置之后它们共用一个。对照组是同样两条路由、但没有这个设置的另一个网关类 |
| T99 | backend SNI (Backend) | [`99-backend-tls-sni.yaml`](tests/e2e/gateway/manifests/99-backend-tls-sni.yaml) | 网关连后端时用哪个名字做 SNI：写死的 `sni`（**不是** endpoint 的主机名）和 `autoSNIFromEndpointHostname`（跟着 endpoint 的主机名走）**不是一回事** —— 后端把客户端给的 SNI 原样报出来，两条路由各报各的 |
| T100 | CORS credentials, exposed headers and origin regex (SecurityPolicy) | [`100-securitypolicy-cors-more.yaml`](tests/e2e/gateway/manifests/100-securitypolicy-cors-more.yaml) | CORS 剩下的三个字段：`allowCredentials`（响应带 `access-control-allow-credentials: true`）、`exposeHeaders`（**实际请求**的响应带 `access-control-expose-headers`）、`allowOriginRegexes`（正则匹配的来源放行，**多一个端口就不算了** —— 正则要匹配整个来源，含端口） |
| T101 | extAuth without the auth service (failOpen) | [`101-securitypolicy-extauth-failopen.yaml`](tests/e2e/gateway/manifests/101-securitypolicy-extauth-failopen.yaml) | 认证服务**调不通**的时候：`failOpen: false` 把请求拦下（状态码由 `statusOnError` 定，默认 403），`failOpen: true` 放行。服务还在、它说"不"的时候，两条路由**都是** 403 —— `failOpen` 管的是"服务没了"，不是"服务说不" |
| T102 | policies attached by label (targetSelectors) | [`102-policy-target-selectors.yaml`](tests/e2e/gateway/manifests/102-policy-target-selectors.yaml) | 四种策略都能**按标签**挂上去（`matchLabels`），不用点名（`targetRefs`）：SecurityPolicy 的 CORS 头、BackendTrafficPolicy 的 503 改写、EnvoyExtensionPolicy 的 Lua 头、ClientTrafficPolicy 的响应头，在**打了标签**的那条路由上生效；标签不一样的那条不受影响 |
| T103 | a Backend that points at a Service (KubernetesService) | [`103-backend-kubernetes-service.yaml`](tests/e2e/gateway/manifests/103-backend-kubernetes-service.yaml) | `Backend.spec.type: KubernetesService`：端点从 EndpointSlice 里取，是**Pod 的 IP**，**没有主机名**。于是 `autoSNIFromEndpointHostname` 没有名字可跟 —— API 服务器直接拒（"KubernetesService type cannot use autoSNIFromEndpointHostname"）；握手里的 SNI 是**下游 Host 头**（Envoy 的 `auto_sni`），既不是 Service 的 DNS 名字，也不是 Pod 的名字。对照组是 FQDN endpoint：那里 endpoint 的主机名**就是** Service 的 DNS 名字，SNI 也是它 |
| T104 | the protocol of the backend (appProtocols) | [`104-backend-app-protocols.yaml`](tests/e2e/gateway/manifests/104-backend-app-protocols.yaml) | `Backend.spec.appProtocols` 声明上游说哪种协议，**压过** Service 端口上的 `appProtocol`：Backend 写 `h2c`、Service 端口写 `ws` 时上游是 HTTP/2（后端报 `HTTP/2.0`）；Backend 不写时轮到 Service 端口说了算（`ws` → HTTP/1.1，h2c 端口回 `400 Expected h2c request`；`h2c` → HTTP/2） |
| T105 | merging a route's policy into the one of its Gateway (mergeType) | [`105-securitypolicy-merge-type.yaml`](tests/e2e/gateway/manifests/105-securitypolicy-merge-type.yaml) | `SecurityPolicy.spec.mergeType`：路由上的策略**并进**网关上的那份 —— **按字段**并：父策略的 `allowOrigins` 留着，子策略的 `allowMethods` 把父策略的那份**整个换掉**（CRD 的列表没有合并策略）。不写 `mergeType` 就是**不并**：最具体的那份说了算，父策略的来源没了（连 `access-control-allow-origin` 都不写）。`Replace` 不是合法的合并类型，API 服务器拒 |
| T106 | request timeout (HTTPRoute timeouts.request) | [`106-httproute-timeouts.yaml`](tests/e2e/gateway/manifests/106-httproute-timeouts.yaml) | 标准 API 的请求超时（`timeouts.request`）：后端要 5s、路由限 2s → 约 2s 后网关自己回 504；写成 `"0s"` 是**关掉**超时（不是"立刻超时"），请求一路等到后端答完（200，用了 5s）。config_dump 里两条规则分别是 `timeout: 2s` 和 `timeout: 0s` |
| T107 | backend request timeout (HTTPRoute timeouts.backendRequest) | [`106-httproute-timeouts.yaml`](tests/e2e/gateway/manifests/106-httproute-timeouts.yaml) | `timeouts.backendRequest` **看有没有重试**：没有重试 → 它就是整个请求的超时（`upstream_rq_timeout` 动）；有重试 → 它变成**单次尝试**的超时（Envoy 的 `per_try_timeout`，`upstream_rq_per_try_timeout` 动），整个请求的超时不动。config_dump 里：一条规则有 `timeout: 2s` 没有重试策略，另一条规则**没有** timeout、只有 `retry_policy.per_try_timeout: 2s` |
| T108 | the timeout of the route wins over the one of the policy | [`106-httproute-timeouts.yaml`](tests/e2e/gateway/manifests/106-httproute-timeouts.yaml) | 标准 API 的 `timeouts.request`（2s）和 `BackendTrafficPolicy.spec.timeout.http.requestTimeout`（30s）**抢同一个 Envoy 设置** —— **标准 API 赢**：请求 2s 后就 504；路由自己不写超时的时候策略的 30s 生效（后端 5s 就答完了，200）。config_dump 里是 `timeout: 2s` 和 `timeout: 30s` |
| T109 | routing by query parameter (HTTPRoute queryParams) | [`109-httproute-query-params.yaml`](tests/e2e/gateway/manifests/109-httproute-query-params.yaml) | 按查询参数选路（`matches[].queryParams`）：`?team=blue` → backend-v1，`?team=red` 和不带参数 → 兜底规则 backend-v2。config_dump 里是 `match.query_parameters`（name `team`、exact `blue`） |
| T110 | a filter that fires for a given cookie (HTTPRouteFilter matches) | [`110-httproutefilter-cookie-match.yaml`](tests/e2e/gateway/manifests/110-httproutefilter-cookie-match.yaml) | 过滤器只对带某个 cookie 的请求生效（`HTTPRouteFilter.spec.matches`）：`Cookie: session=v1` → 过滤器自己回 418，别的请求 → 兜底规则 backend-v2。这个匹配条件**只能匹配 cookie** —— 字段里没有别的种类 |
| T111 | a UDP route round-trips its payload (UDPRoute) | [`111-udproute.yaml`](tests/e2e/gateway/manifests/111-udproute.yaml) | UDP 路由（`UDPRoute`）：数据报原样回来（后端是个 socat，读到什么写回什么）。计数器 `udp.service.downstream_sess_rx_datagrams` / `_tx_datagrams` 各 +1，`downstream_sess_no_route` 不动 |
| T112 | a canary release (header match and weighted split) | [`112-canary-routing.yaml`](tests/e2e/gateway/manifests/112-canary-routing.yaml) | 金丝雀的**两件事**：**定向**（`matches[].headers` → 带 `x-canary: true` 的请求**确定**走新后端，20 次请求 20 次都是 backend-v2）和**放量**（兜底规则按 `weight` 90:10 分摊，200 次请求新后端拿到约 20 次）。两者不是一回事：定向是确定性的，放量是按请求抽签的。config_dump 里定向规则是 `match.headers`（`x-canary` = `true`），放量的权重落在 **EDS 的 locality** 上（`backend/0=90`、`backend/1=10`），不是 `weighted_clusters` |
| T113 | the active health check (criterion, thresholds, probe timeout) | [`113-active-health-check.yaml`](tests/e2e/gateway/manifests/113-active-health-check.yaml) | 主动健康检查（`BackendTrafficPolicy.spec.healthCheck.active`）的**五件事**：**判据**（不写 `expectedStatuses` 时，config_dump 里是 `expected_statuses: 200-201`，**只认 200** —— Envoy 自己会认 200-399）、**阈值**（答复的状态码一旦不在判据里，**阈值被忽略**，实测 1 次失败就出池，阈值写的是 3）、**探针超时**（超时算一次失败，**也算**一次"没有答复"的失败：`health_check.failure` 和 `health_check.network_failure` 一起涨）、**恢复**（要连续 `healthyThreshold` 次成功才回池，实测 3 次）、**探针类型**（TCP 探针**只看连接**：后端答 302、答 5 秒，它一次都没失败过）。证据是**计数器**不是流量 —— 出池的主机照样接请求 |
| T114 | the boundaries of the weight (90:10, 50:50, 100:0 and a rule without a backend) | [`114-weight-boundaries.yaml`](tests/e2e/gateway/manifests/114-weight-boundaries.yaml) | 权重的**四个边界**：90:10 的普通分流、50:50 的对半分、100:0（份额是 0 的后端**根本不在 EDS 的 locality 里**），以及一条**只有一个 backendRef、而它的权重是 0** 的规则 —— 那不是"这条规则不分到流量"，而是"这条规则**没有后端**"：网关自己回 **500**，响应体是空的（不是 404，也不是 503） |
| T115 | the order of the rules of a route (preserveRouteOrder) | [`115-preserve-route-order.yaml`](tests/e2e/gateway/manifests/115-preserve-route-order.yaml) | 规则的**顺序**：Envoy Gateway 默认按"匹配条件多少"给规则排序（路径类型 → 路径长度 → 头 → cookie → 查询参数），所以**带头的规则必须写在前面**才轮得到；`EnvoyProxy.spec.preserveRouteOrder: true` 把排序关掉，规则按**写下来的顺序**检查。同样的两条规则放在两个网关上：默认的那个**带头的规则先被检查**（带 `x-canary: true` 的请求到新后端），开了设置的那个**兜底规则先被检查**（同一个请求到旧后端）。config_dump 里两条 `/order` 路由的**相对位置**正好相反 |
| T116 | the GRPC health check (the third probe type) | [`116-active-health-check-grpc.yaml`](tests/e2e/gateway/manifests/116-active-health-check-grpc.yaml) | 第三种探针（`healthCheck.active.type: GRPC`）：探针说的是 gRPC 的健康协议（`grpc.health.v1.Health/Check`），后端答 SERVING 或 NOT_SERVING。config_dump 里是 `grpc_health_check`，**不是** `http_health_check`。**阈值还是不算**：后端答一次 NOT_SERVING 主机就出池（策略写的 `unhealthyThreshold: 3` 没用），**恢复的阈值照算**（连续 3 次 SERVING 才回池）—— GRPC 探针没有 `retriableStatuses` 这个字段，想让阈值算数都没有办法。后端是 Go 写的：一个端口同时说 h2c HTTP 和 gRPC 健康服务，按 content-type 分流；它用 HTTP 请求换自己的答复（`/control/break`、`/control/heal`），地址不变、计数器不清零 |
| T119 | the upstream connection parameters (http1, http2, dns, compressor) | [`119-backendtrafficpolicy-upstream-params.yaml`](tests/e2e/gateway/manifests/119-backendtrafficpolicy-upstream-params.yaml) | `BackendTrafficPolicy.spec.http1/http2/dns/compressor` 四件事：**协议不归策略管** —— `http1: {}` 落在说 h2c 的后端上，上游**还是** HTTP/2（后端报 `HTTP/2.0`），`http2` 落在说 HTTP/1.1 的后端上**整块被丢掉**（cluster 里只剩 `http_protocol_options: {}`）；同名协议的设置才有效（`http1.enableTrailers` → `enable_trailers: true`，`http2.maxConcurrentStreams: 42` → `max_concurrent_streams: 42`）。**dns** 三项都不是默认值（`90s` / `ALL` / `respectDnsTtl: false` **不出现**；默认是 `30s` / `V4_PREFERRED` / `true`）。**compressor**：`minContentLength` 落在**整个 listener** 的压缩过滤器里（路由自己的 per-route 配置是空的），所以一个 listener 上两个策略的两个阈值**只能活一个**，输的那个路由的阈值**被忽略**（两条路由对同一个 80 字节的答复行为一致）；没有压缩策略的路由**永远**不被压缩 |
| T120 | the ordered header operations and the limit of the request headers | [`120-clienttrafficpolicy-header-mutations.yaml`](tests/e2e/gateway/manifests/120-clienttrafficpolicy-header-mutations.yaml) | `ClientTrafficPolicy.spec.headers.{earlyRequestHeaders,lateResponseHeaders}.mutations` 是 v1.10 新增的**有序**操作列表：先 `write` A 再 `write` B（追加）→ 后端看到 `A,B`；先 `remove` 再 `write` C → 后端看到 `C`（客户端发的值没了）。扁平的 `set/add/addIfAbsent/remove/removeOnMatch` 在列表**之后**生效，但**一个头只能有一个动作** —— 列表碰过的头（`x-seq`），扁平的 `add` 被**丢掉**（策略仍然 `Accepted=True`，没人报错）；列表没碰过的头（`x-flat`），扁平的 `add` 照常生效。请求头的操作落在 **listener** 上（HCM 的 `early_header_mutation_extensions`），响应的落在 `envoy.filters.http.header_mutation` 过滤器里（`response_mutations`）。`maxRequestHeaderLimit: 1Ki` → config_dump 里是 `max_request_headers_kb: 1`，超了是 **431**（实测一个 930 字节的头就超了，一个 920 字节的还在限额之内） |
| T122 | the protocol of the probe and its connection (BackendTrafficPolicy) | [`122-health-check-protocol-and-connection.yaml`](tests/e2e/gateway/manifests/122-health-check-protocol-and-connection.yaml) | 探针的**两个新旋钮**（都是 v1.10 才有的）：`healthCheck.active.http.protocol`（探针用哪种 HTTP 版本 —— 默认 `Auto`，**跟着后端走**：h2c 后端 → HTTP/2，别的 → HTTP/1.1；`HTTP1`/`HTTP2` 钉死）和 `healthCheck.active.disableConnectionReuse`（每次探针都开自己的连接）。后端会**说出来**：h2c 端口收到不是 h2c 的请求回 `400 Expected h2c request`，所以探针用哪种协议不是猜的。config_dump 里 `codec_client_type` **只有 HTTP/2 才写**（HTTP/1.1 的探针没这个字段，dump 分不出"钉死的 HTTP1"和"后端算出来的 HTTP1"）。连接复用的计数器是 `cluster.X.http2.nghttp2_upstream_connections`（**不是** `upstream_cx_total` —— 探针不走集群的连接池） |
| T123 | the compression of the response (the algorithms, the choice, the floor, the ETag) | [`123-response-compression-algorithms.yaml`](tests/e2e/gateway/manifests/123-response-compression-algorithms.yaml) | 响应压缩的**四件事**。**算法有三种**（`spec.compressor[].type` 的枚举就 Gzip / Brotli / Zstd 三个）：客户端说 `br` / `gzip` / `zstd`，网关就用那个答。**q 值决定用哪个**（`br;q=1.0, gzip;q=0.8` → `br`；反过来 → `gzip`）。**q 值打平时，`spec.compressor` 列表里的顺序说了算，请求头里的顺序不算**（CRD 原文：*"Order matters: The first compressor in the list is preferred when q-values in Accept-Encoding are equal."*）：策略写成 `[Brotli, Gzip, Zstd]` 时 `Accept-Encoding: gzip, br` 答 **br**，写成 `[Gzip, Brotli]` 时**同一个请求头**答 **gzip** —— 数据面上的机制是**每个算法一个压缩过滤器、链的顺序固定**（brotli → gzip → zstd，跟列表无关），而**列表里第一个**的那个过滤器带 `choose_first: true`。**调优落在路由上**（`gzip.compressionLevel: 1` → 路由的 per-route 覆盖里是 `compression_level: BEST_SPEED`），**阈值落在 listener 上**（`min_content_length`，跟 T119 一样）。**"30 字节"是默认值、不是下限**：手册说 Envoy 强制它，实际那个 30 只是 `minContentLength` 的默认值 —— CRD 的 pattern 只要求一个正数，写 10 就照 10 算（10 字节的答复**被压缩**了，9 字节的没有），API 服务器和 Envoy Gateway 都不吭声。**压缩会把强 ETag 弄掉**（答复变了，强 ETag 就不成立，Envoy 直接删），**弱 ETag 留着**（`W/"poc-weak-etag"` 压完还在） |
| T117 | a security policy on a UDP route (client CIDRs) | [`117-udproute-securitypolicy.yaml`](tests/e2e/gateway/manifests/117-udproute-securitypolicy.yaml) | UDP 上的授权（`SecurityPolicy` 挂 `UDPRoute`）：数据报**原样回来**还是**被悄悄丢掉**（不是 403，是**什么都没有**，客户端只能等到超时）。计数器说得很直白：`downstream_sess_no_route` **+1**，而 `downstream_sess_rx_datagrams` / `_tx_datagrams` / `_total` 和后端集群的计数器**都不动** —— 被拒的数据报**连会话都没建**，访问日志里也没有它。但"放行一个网段"**分不出集群内外的客户端**：网关看到的源地址**可能被改写**（CI 里 k3s 就装在跑测试的机器上，runner 就是节点本身，它的数据报被 kube-proxy 伪装成节点的 cni0 地址 `10.42.0.1`，**落在 Pod 网段里**），所以用例在跑的时候把规则**改窄成一个具体的地址**：先改成一个谁都不拥有的地址（客户端的数据报被丢），再改成客户端自己的地址（**同一个**客户端、**同一个**监听器，下一个数据报就回来了）。UDP 的授权**不是** RBAC 过滤器，是 UDP 代理自己的匹配器（`SourceIPInput` + `Ip`，只有 `on_match`、**没有** `on_no_match`）。规则只能用 `clientCIDRs`：拿请求头做 principal 的策略 **API 服务器收**（CRD 里没这条校验）、**控制面拒**（`Accepted=False`，`Invalid SecurityPolicy for UDP route: rule 0: headers not supported for UDP.`），而那条路由**因此完全没有授权** —— 同一个客户端、同一个网关：数据报发到 8111 **被丢**，发到 8112 **原样回来** |
| T118 | a client IP allowlist (SecurityPolicy clientCIDRs) | [`118-securitypolicy-client-cidr.yaml`](tests/e2e/gateway/manifests/118-securitypolicy-client-cidr.yaml) | HTTP 侧的客户端 IP 黑白名单（`principal.clientCIDRs`）：放行的网段 → 200，不在的 → **403**；规则**按顺序**比，**第一条命中的说了算**（同样的网段写两遍、先 Deny 后 Allow → 403）；一条都没命中 → 落到 `defaultAction`（显式写 Allow → 200，**不写 → 是 Deny**，不是 Allow）。但先得知道 Envoy 看到的"客户端地址"是谁：k3s 的 ServiceLB 在 TCP 上是**用户态代理**，Envoy 看到的是 ServiceLB 那个 Pod 的地址（**在 Pod 网段里**），不是外面那台机器的（`172.17.0.1`）—— 所以 IP 黑白名单在这条路上**分不出"集群内"和"集群外"**；线索只有 `X-Forwarded-For`，而它**由客户端自己写**（config_dump 里没有 `xff_num_trusted_hops`，所以头里的**最后一条**算数） |
| T121 | the load balancer algorithms (round robin, least request, random, hash, ORCA) | [`121-backendtrafficpolicy-load-balancer.yaml`](tests/e2e/gateway/manifests/121-backendtrafficpolicy-load-balancer.yaml) | `BackendTrafficPolicy.spec.loadBalancer` 的**五种算法**（五种写法，五条路由，同一批后端）：`RoundRobin` **不管忙不忙**（慢的那台照样拿它的 1/4：60 个请求里 15 个）；`LeastRequest` **照顾忙的那台**（同样 60 个请求，慢的那台只拿到 2 到 7 个 —— Envoy 从**随机抽的两台**里挑"在途请求少的"，忙的那台被抽中的概率是它份额的**平方**：四台里 1/16）；`Random` 就是**抽签**（48 个请求 21 : 27）；`ConsistentHash`（`type: Headers`）**同一个头**永远落到同一台后端（落成 Envoy 的 **maglev**）；`BackendUtilization`（ORCA）**听后端自己报的**负载（响应头 `endpoint-load-metrics`，`JSON {"cpu_utilization": 0.1, "rps_fractional": 1000}`）—— 空闲的那台权重 **1111** 对 **10000**，40 个请求里拿了 **36** 个。**一个坑**：这些算法只在**一个 locality 内部**挑后端，而 Envoy Gateway 给**每个 backendRef 一个 locality**，所以两个 backendRef 会被 50:50 切开 —— 这一对后端必须挂在**同一个 Service** 上，比较才有意义 |
| T129 | the metadata of the Gateway API resources in the xDS configuration | [`129-gateway-api-metadata.yaml`](tests/e2e/gateway/manifests/129-gateway-api-metadata.yaml) | 一份 config_dump 能看出**每个 xDS 资源是从哪个 Gateway API 对象翻译过来的**：`metadata.filter_metadata["envoy-gateway"]` 里有 `resources`（来源：kind / name / namespace / sectionName）和 `policies`（挂在它上面的策略）。**只有带 `gateway.envoyproxy.io/` 前缀的注解**进得来（另一个前缀的注解被丢掉），**sectionName 只有 listener 有**（路由的来源里没有 —— 哪怕它的 `parentRefs` 写了 `sectionName`），**策略挂在路由的 match 上**（不是挂在 cluster 上 —— cluster 只带来源不带策略） |
| T124 | the TLS parameters of the frontend (the versions and the ciphers) | [`124-clienttrafficpolicy-tls.yaml`](tests/e2e/gateway/manifests/124-clienttrafficpolicy-tls.yaml) | `ClientTrafficPolicy.spec.tls` 的三个旋钮（nginx 的 `ssl-protocols` / `ssl-ciphers`）：**版本范围是策略写进配置的，不是网关自己写的**（没有策略的 listener，config_dump 里**连 `tls_params` 都没有**；范围靠握手证明）；**只要有策略碰着 listener，范围就会被写进去 —— 哪怕那份策略的 `tls` 一节一个字都没有**（写的是 TLS 1.2 到 1.3，**密码套件列表是空的** —— 空的意思是"用 Envoy 自己那一份"，不是"不许用"）；`minVersion` 和 `maxVersion` **各管一头**（写 `minVersion: "1.3"` 只升地板，写 `maxVersion: "1.2"` 只降天花板）；**握手能看出来**：被拒的客户端**没有答复**（状态码 000，alert protocol version），不是错误页；**密码套件列表是收窄不是替换**（只提供列表外那个套件的客户端 —— 哪怕它在 Envoy 的默认列表里 —— 没有共同套件，握手失败）；**它管不到 TLS 1.3**（CRD：*"This setting has no effect for TLS 1.3"* —— TLS 1.3 的客户端照样通）；CRD 里的 CEL **直接拒掉**两种组合（`minVersion: "1.3"` + `ciphers`、`minVersion` 大于 `maxVersion`）—— 策略**根本不会被创建** |
| T125 | the TLS termination on a TCP listener (the gateway decrypts, the backend gets plain bytes) | [`125-tcp-tls-termination.yaml`](tests/e2e/gateway/manifests/125-tcp-tls-termination.yaml) | `listener.tls.mode` 的两个值（nginx 的 `listen 443 ssl` 和 `listen 443`）：**Terminate** 是网关握手、后端收到**明文**（后端是个只会说 HTTP 的应用，它能答就是证据）；**Passthrough** 是密文原样过去、后端自己终止 TLS（后端是个 `socat -v` 的裸 TCP 回声，**它自己的日志**里有 ClientHello 的 SNI、**没有** `GET /`）；**选后端的方式不一样**：**TCPRoute 不看 SNI**（一个 listener 只能一个后端），**TLSRoute 看 SNI**（一个 listener 挂多个后端，客户端要的名字决定去哪一个）；**Passthrough 那条客户端没有答复**（000，后端答不了密文），所以要靠**集群计数器**（`upstream_cx_total`）证明连接确实到了后端；**Passthrough 的 listener 连传输套接字都没有**（网关没有证书可握手） |
| T126 | the HTTP CONNECT tunnel (the gateway proxies the CONNECT, or terminates it) | [`126-http-connect-tunnel.yaml`](tests/e2e/gateway/manifests/126-http-connect-tunnel.yaml) | `BackendTrafficPolicy.spec.httpUpgrade` 的 CONNECT（nginx 的 `proxy_connect`）：**转发**（默认）是**后端**终结 CONNECT —— 后端（`socat -v`）的**日志**里有 CONNECT 请求行，客户端拿到 **200**（后端给的，Envoy 转手）；**网关终结**（`connect: {terminate: true}`）是**网关**终结 —— 请求头被剥掉、负载当**裸 TCP** 转过去，后端的日志里**只有负载**，客户端拿到网关自己编的 **200**；**没有策略的那条是 404**（那条路由还是 path match，而 HTTP/1.1 的 CONNECT **没有路径**，压根匹配不上）；有 CONNECT 升级的路由在 config_dump 里**不是 path match**（是 `connect_matcher`：HTTP/1.1 的 CONNECT **没有路径**）；`terminate` 在 xDS 里是**空的 `connect_config: {}`**（Envoy 的 `ConnectConfig` 里没有这个字段，**它在不在**才是区别）；上游那头**得答 2xx** 才把连接当成隧道（**101 是临时答复**，隧道起不来，负载回不来）；后端的答复写成 **ConfigMap 里的脚本**（socat 的参数撑不住 `printf` 的引号和换行，shell 死了后端就一个字节也不答，网关拿到 **503**） |
| T127 | the timeouts of a gRPC call (the request timeout, the maximum duration of a stream, the idle timeout) | [`127-grpc-timeouts.yaml`](tests/e2e/gateway/manifests/127-grpc-timeouts.yaml) | `BackendTrafficPolicy.spec.timeout.http` 的三个字段（**GRPCRoute 自己没有超时字段** —— 手册：*"the Gateway API GRPCRoute resource does not (yet) expose a native timeouts field"*）：**`requestTimeout`** 是**整个答复**的时限（**Envoy 默认 15 秒**，而且它盖的是"上游答复被处理完为止"，所以长流会被砍）；**`maxStreamDuration`** 是**整条流**从发出到读完（**只管流式的请求**，非流式不管；`0s` 是无限）；**`streamIdleTimeout`** 是**没动静**的时限（**流在动就不算空闲**）；一条 GRPCRoute **只能挂一条** BackendTrafficPolicy（多一条是 Conflicted）—— 所以三条路由三条策略；对照组（没有策略）**config_dump 里连超时都没有**（用的是 Envoy 的默认值）；被砍的那次调用客户端拿到 **200 + grpc-status 14**（UNAVAILABLE）—— gRPC 的答复把状态放在 **trailer** 里，所以那是个 **trailers-only** 的答复（HTTP 200），Envoy 自己那个 504 按 gRPC 的对照表就是 UNAVAILABLE；答复头已经到过的流被砍，是**流重置**（不是 408） |
| T128 | the health check log (a line per probe, a line per transition) | [`128-health-check-log.yaml`](tests/e2e/gateway/manifests/128-health-check-log.yaml) | Envoy 能把**每一次探针的结果**写成日志（每个事件是**一行 JSON**，Envoy 的 `HealthCheckEvent` 消息的转储），Envoy Gateway 有**两个地方**能开这个日志：`EnvoyProxy.spec.telemetry.healthCheckLog`（**这个网关的所有 xRoute 集群**）和 `BackendTrafficPolicy.spec.healthCheck.active.healthCheckLog`（**一个集群**，并且**它赢** —— 手册：*"takes precedence over the EnvoyProxy.spec.telemetry.healthCheckLog for that specific cluster"*）。旋钮是**去哪儿**（`sinks`，默认 `/dev/stdout`，也就是**容器自己的日志**）和**记什么**（`matches`，四个值，**失败的和成功的必须各写一个**）。实测：**网关那条设置**（`Success` + `Failure`）是**一次探针一行**；**策略那条设置**（`FailureSeriesStart` + `HealthyTransition`）是**一次转折一行** —— 一串失败只记**第一行**，探针一直成功就**一行都不记**（除了主机被加进池子的那一次）。事件本身带探针类型、主机、集群名、时间戳和**恰好一种**事件 |
| T130 | the defaults of the overload manager (the connections, the heap, the actions) | [`130-overload-manager-defaults.yaml`](tests/e2e/gateway/manifests/130-overload-manager-defaults.yaml) | Envoy Gateway 往**每一个**代理的 **bootstrap** 里写一个 **overload manager**（过载管理器）：它在进程撑不住之前先**卸掉一部分负载**。**没有字段能配它**（手册指向上游 issue #3604，说这些是**实现上的默认值**），所以这一条钉的是**默认值**：**连接数**（每个代理都有：`envoy.resource_monitors.global_downstream_max_connections`，**50000** 条活动的下游连接，**所有 listener 共用**；到了那个数 Envoy **不再接受新的连接**）；**堆**（**只有容器带内存限额的时候才有**：`envoy.resource_monitors.fixed_heap`，最大堆是限额的 **80%**）；**两个动作**（`shrink_heap` 在堆压力 **95%**、`stop_accepting_requests` 在 **98%** —— 后者让**每个新的** HTTP 请求拿到 **503** 和正文 `envoy overloaded`，**已经在跑的**请求和 TCP/UDP 不受影响）；**bypass 的两个 listener**（**就绪探针**和**指标**都写着 `bypass_overload_manager: true` —— **过载的代理照样报 ready**；数据面那个**没有**这个字段）。**没有内存限额是默认**：那个代理**既没有堆的监控，也没有堆的动作**，只有连接数那一条 |
| T131 | global rate limit per user (BackendTrafficPolicy) | [`78-backendtrafficpolicy-global-rate-limit.yaml`](tests/e2e/gateway/manifests/78-backendtrafficpolicy-global-rate-limit.yaml) | 全局限流**按用户分桶**：选择器是 `type: Distinct` 的请求头 —— 头的**值就是桶的名字**（不是拿它跟什么比），所以每个用户一份预算；预算在 Redis 里，**跨副本共享**。一个用户把预算花光（**429**）**不影响别人**：另一个用户照常 200，而且响应头里的 `x-ratelimit-remaining` 是**他自己**的余额 |
| T132 | the HTTP/3 advertisement (the alt-svc header of the Gateway and the one of a backend) | [`132-http3-alt-svc.yaml`](tests/e2e/gateway/manifests/132-http3-alt-svc.yaml) | `ClientTrafficPolicy.spec.http3` 的**通告**：网关在 HTTPS listener 的端口上听 QUIC，用一个 `alt-svc` 响应头告诉客户端（CDN 用的同一个头）。**通告是 listener 的属性**，不是网关的：策略挂在一个 listener 上（`targetRefs[].sectionName`），`http3: {}` → 头里写 **listener 自己的端口**（8453），`http3: {advertisedPort: 443}` → 头里写 **443**（前面那台负载均衡器的端口 —— listener 和 Service 的端口**不动**），**没有策略的 listener 一个头都不写**（客户端只能退回 HTTP/1.1 或 HTTP/2）。**后端自己通告的那个到不了客户端**：它写的是**后端**的端口，客户端会当成**网关**的端口读 —— Envoy Gateway 把它**记下来**（集群里的 `alternate_protocols_cache_options` 就是记它的地方）**再摘掉**：客户端看到的是网关自己那个 8453，**看不到**后端的 8443；网关这一头没有 HTTP/3 的话，**连头都没有**。**端口必须是对的那个**：Envoy 只认**它拨号的那个端口**（Service 后端是 Pod IP + **targetPort**，不是 Service 端口）—— 后端通告 `h3=":443"` 而 Service 把 443 转到 8443，这条通告**根本不会被记下来**（Auto 模式就一直走 TCP） |
| T133 | the ways the HTTP/3 towards a backend stays off (three warnings and two refusals) | [`133-http3-off.yaml`](tests/e2e/gateway/manifests/133-http3-off.yaml) | `BackendTrafficPolicy.spec.http3` 想跟后端说 HTTP/3，有**五种开不了**的情况。前三种是**警告**：策略**照样被接受**、**其余部分照样生效**（用例里的证人是一条策略里的负载均衡算法），策略自己报一个 `Warning` 条件（reason `UnsupportedHTTP3Backend`），消息里**点名那条路由** —— **后端没有 TLS**（QUIC 永远跑在 TLS 上）、**后端不验证证书**（`insecureSkipVerify`）、**后端说的是 HTTP/2 或 gRPC**（`appProtocol`；Backend 的 `appProtocols` 和 Service 端口的 `appProtocol` **两处都认** —— 而且 h2c 后端是**明文**的，所以它一次撞上**两条**理由，一条警告里就是**两个分句**）。后两种是**准入拒绝**：API 服务器**根本不收**这个策略（`http3` + `useClientProtocol`、`http3` + `proxyProtocol`）—— 那是 CRD 里的一条 **CEL 规则**，看的是 **`http3` 这个字段在不在**，跟 `mode` 设了没有无关 |
| T135 | the CORS filter of the standard API (and the CORS of a SecurityPolicy on the same route) | [`135-cors-filter.yaml`](tests/e2e/gateway/manifests/135-cors-filter.yaml) | Gateway API **自己**就有 CORS 过滤器：`HTTPRoute.spec.rules[].filters[]` 里的 `type: CORS` —— 它**v1.5.0 才进标准通道**（v1.3.0、v1.4.0 的标准 CRD 里没有它，只有实验通道的有），所以光装标准通道的 Gateway API 就自带 CORS 过滤器，不必用 Envoy Gateway 的扩展。它和 SecurityPolicy 的 `cors` **字段不一样**：`maxAge` 在过滤器里是**整数**（秒，最小 1，默认 5），在策略里是**时长**（`"222s"`）；`allowOriginRegexes` **只有策略有**，写进过滤器是**未知字段**。**同一条路由上两种都写，赢的是路由级那份** —— 不是合并，是**整个替换**：策略的来源、方法、请求头、暴露头、max age **一个都不进**数据面（那条路由的 `CorsPolicy` 里只有路由级那份的字段）；而被盖掉的那份策略**一声不吭**：状态还是 `Accepted=True`，**一条警告都没有**。用例摆三条路由（只有过滤器 / 两种都有 / 只有策略当对照组），三份配置**每个字段都不同**，所以应答里的每一个头都能说出网关用的是哪一份 |

「清单」列是这个用例的**对象**由哪个清单文件部署；共用的后端和基础设施清单（`10-backends.yaml` 之类）不在这一列里。全部 116 个清单文件的反向对照，以及每条用例的完整依赖，见 [docs/manifests.md](docs/manifests.md)。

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

---

## 参考

- [Envoy Gateway 文档](https://gateway.envoyproxy.io/)
- [Gateway API 规范](https://gateway-api.sigs.k8s.io/)
- [k3s ServiceLB](https://docs.k3s.io/networking/networking-services#service-load-balancer)

## License

Apache License 2.0，见 [LICENSE](LICENSE)。
