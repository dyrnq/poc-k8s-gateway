# poc-k8s-gateway — Envoy Gateway on Kubernetes 完整 POC 验证

[![Envoy Gateway POC](https://github.com/dyrnq/poc-k8s-gateway/actions/workflows/envoy-gateway-poc.yml/badge.svg)](https://github.com/dyrnq/poc-k8s-gateway/actions/workflows/envoy-gateway-poc.yml)

在真实的 Kubernetes 集群（k3s）上部署 **Envoy Gateway**，并用 20 条断言把
Gateway API 的核心能力逐条验证一遍。整条流水线约 1-2 分钟跑完。

CI 流水线参考了 [mntrs](../mntrs) 项目中 `workflow` 的 **k3s 部分**：
每次运行都新建一个一次性的 k3s 集群，安装控制面，跑完整验证矩阵，
失败时导出状态快照，最后清理干净。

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
4. `poc.sh all` → apply 清单、等待 Gateway Programmed、跑 20 条断言
5. `always()` 导出状态快照 + 访问日志 + Envoy config_dump（artifact）
6. `always()` 删除 namespace 与 Helm release

也可以手动触发并指定版本：

```bash
gh workflow run envoy-gateway-poc.yml -f eg_version=v1.10.1
```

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

---

## 关键实现说明

### 路由拓扑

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

### 后端为什么用两种镜像

| 镜像 | 作用 |
|------|------|
| `hashicorp/http-echo:1.0` | 响应体固定（`backend-v1` / `backend-v2`），用来断言"请求打到了哪个后端" |
| `nginx:alpine` | 把 method/path/host/自定义头原样反射出来，用来断言"路径改写和请求头确实穿过了 Envoy" |

### 集群外访问依赖 k3s ServiceLB

EnvoyProxy 把网关 Service 设成 `type: LoadBalancer`；k3s 内置的 ServiceLB
（klipper-lb）会把它变成节点上的主机端口绑定，所以 CI runner 上直接
`curl http://<节点IP>/v1` 就能打通外部路径。这也是选 k3s 而不是裸 kind 的原因。

### TLS 证书运行时生成

`/old` 之外的自签证书在 `poc.sh setup` 阶段用 `openssl` 现生成
（CN=eg-poc.local，SAN 含 `localhost` / `v2.example.com`），**不入库**，
避免仓库里出现私钥和将来过期的证书。

### 访问日志与指标

`EnvoyProxy` 里显式配置了 JSON 格式访问日志（`%REQ(:METHOD)%`、
`%RESPONSE_CODE%`、`%UPSTREAM_CLUSTER%` …）落到 `/dev/stdout`，因此
`kubectl logs <envoy-pod>` 就是可检索的访问日志；同时开启
`telemetry.metrics.prometheus`，Envoy admin 口 19000 暴露
`/stats/prometheus`。

### 版本固定

| 组件 | 版本 | 原因 |
|------|------|------|
| k3s | `v1.36.5+k3s1` | `get.k3s.io` 默认装浮动的 `stable` 通道，结果会随"哪天跑的"漂移；固定版本与 mntrs 的 k3s 作业保持一致 |
| Envoy Gateway | `v1.10.1` | Helm chart 版本与 release tag 一一对应 |
| Gateway API | 随 chart 安装 | chart 的 `crds/` 目录自带 Gateway API（experimental 通道）+ Envoy Gateway CRD |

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

前两条都有对应的离线单测（`tests/unit/`），跑 CI 时几秒钟就能发现，不用等
集群搭好。

---

## 参考

- [Envoy Gateway 文档](https://gateway.envoyproxy.io/)
- [Gateway API 规范](https://gateway-api.sigs.k8s.io/)
- [k3s ServiceLB](https://docs.k3s.io/networking/networking-services#service-load-balancer)
- 参考实现：[mntrs](../mntrs) 的 `.github/actions/setup-k3s-test-env` 与
  `.github/workflows/csi-e2e.yml`

## License

Apache License 2.0，见 [LICENSE](LICENSE)。
