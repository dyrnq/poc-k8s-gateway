# 运维：镜像、证书、凭据与版本

[← README](../README.md) · [文档索引](README.md)

这一页讲的用例，以及每个用例的对象由哪个清单文件部署（全量对照见 [manifests.md](manifests.md)）：

| 清单 | 用例 |
|---|---|
| [`21-envoyproxy.yaml`](../tests/e2e/gateway/manifests/21-envoyproxy.yaml) | T17、T18 |
| [`22-gateway.yaml`](../tests/e2e/gateway/manifests/22-gateway.yaml) | T16 |
| [`28-securitypolicy-basic-auth.yaml`](../tests/e2e/gateway/manifests/28-securitypolicy-basic-auth.yaml) | T28 |
| [`55-credential-injection.yaml`](../tests/e2e/gateway/manifests/55-credential-injection.yaml) | T55 |
| [`69-api-key-auth.yaml`](../tests/e2e/gateway/manifests/69-api-key-auth.yaml) | T69 |
| [`70-jwt-auth.yaml`](../tests/e2e/gateway/manifests/70-jwt-auth.yaml) | T70 |
| [`78-backendtrafficpolicy-global-rate-limit.yaml`](../tests/e2e/gateway/manifests/78-backendtrafficpolicy-global-rate-limit.yaml) | T78 |

---

## 后端为什么用三种镜像

| 镜像 | 作用 |
|------|------|
| `hashicorp/http-echo:1.0` | 响应体固定（`backend-v1` / `backend-v2`），用来断言"请求打到了哪个后端" |
| `nginx:alpine` | 把 method/path/host/自定义头原样反射出来，用来断言"路径改写和请求头确实穿过了 Envoy"；也用作"答完不关连接"的慢后端（反代 socat） |
| `alpine/socat:1.7.4.3-r0` | TCP 回显，兼作 TCP 客户端（集群内外都用它，runner 上不需要额外工具） |
| `redis:7-alpine` | 全局限流的计数器存放处（T78） |

## 集群外访问依赖 k3s ServiceLB

EnvoyProxy 把网关 Service 设成 `type: LoadBalancer`；k3s 内置的 ServiceLB
（klipper-lb）会把它变成节点上的主机端口绑定，所以 CI runner 上直接
`curl http://<节点IP>/v1` 就能打通外部路径。这也是选 k3s 而不是裸 kind 的原因。

## TLS 证书运行时生成

`/old` 之外的自签证书在 `poc.sh setup` 阶段用 `openssl` 现生成
（CN=eg-poc.local，SAN 含 `localhost` / `v2.example.com`），**不入库**，
避免仓库里出现私钥和将来过期的证书。

## 凭据也是运行时生成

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

## 访问日志与指标

`EnvoyProxy` 里显式配置了 JSON 格式访问日志（`%REQ(:METHOD)%`、
`%RESPONSE_CODE%`、`%UPSTREAM_CLUSTER%` …）落到 `/dev/stdout`，因此
`kubectl logs <envoy-pod>` 就是可检索的访问日志；同时开启
`telemetry.metrics.prometheus`，Envoy admin 口 19000 暴露
`/stats/prometheus`。

## 版本固定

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
