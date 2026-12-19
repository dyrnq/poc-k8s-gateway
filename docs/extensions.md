# 扩展 API：EnvoyExtensionPolicy、EnvoyPatchPolicy 与它们之外的

[← README](../README.md) · [文档索引](README.md)

这一页讲的用例，以及每个用例的对象由哪个清单文件部署（全量对照见 [manifests.md](manifests.md)）：

| 清单 | 用例 |
|---|---|
| [`28-securitypolicy-basic-auth.yaml`](../tests/e2e/gateway/manifests/28-securitypolicy-basic-auth.yaml) | T28 |
| [`40-ext-auth.yaml`](../tests/e2e/gateway/manifests/40-ext-auth.yaml) | T40 |
| [`44-lua-extension.yaml`](../tests/e2e/gateway/manifests/44-lua-extension.yaml) | T44 |
| [`45-lua-backend.yaml`](../tests/e2e/gateway/manifests/45-lua-backend.yaml) | T45 |
| [`46-extproc.yaml`](../tests/e2e/gateway/manifests/46-extproc.yaml) | T46 |
| [`60-wasm.yaml`](../tests/e2e/gateway/manifests/60-wasm.yaml) | T60 |
| [`66-envoy-patch-policy.yaml`](../tests/e2e/gateway/manifests/66-envoy-patch-policy.yaml) | T66 |
| [`67-sds-certificate.yaml`](../tests/e2e/gateway/manifests/67-sds-certificate.yaml) | T67 |
| [`69-api-key-auth.yaml`](../tests/e2e/gateway/manifests/69-api-key-auth.yaml) | T69 |
| [`70-jwt-auth.yaml`](../tests/e2e/gateway/manifests/70-jwt-auth.yaml) | T70 |
| [`71-securitypolicy-authorization.yaml`](../tests/e2e/gateway/manifests/71-securitypolicy-authorization.yaml) | T71 |
| [`72-securitypolicy-csrf.yaml`](../tests/e2e/gateway/manifests/72-securitypolicy-csrf.yaml) | T72 |
| [`81-envoyproxy-lua-validation.yaml`](../tests/e2e/gateway/manifests/81-envoyproxy-lua-validation.yaml) | T81 |
| [`94-envoyextensionpolicy-lua-filter-context.yaml`](../tests/e2e/gateway/manifests/94-envoyextensionpolicy-lua-filter-context.yaml) | T94 |
| [`95-envoyextensionpolicy-extproc-shadow.yaml`](../tests/e2e/gateway/manifests/95-envoyextensionpolicy-extproc-shadow.yaml) | T95 |

---

## 认证和授权是两回事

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

## CSRF：只管改写类请求

`csrf` 字段打开的是 Envoy 的 CSRF 过滤器：它检查 **POST/PUT/DELETE/PATCH**
的 `Origin` 头，跟"请求自己的来源"或 `additionalOrigins` 比对，对不上就 403。
**GET/HEAD 一律放行** —— 跨站读不是它要解决的问题（那是 SameSite cookie
属性管的事）。

Envoy 比对时**只看 host 和 port，scheme 不看**：`http://www.example.com` 和
`https://www.example.com` 在这里是同一个来源。请求不带 `Origin` 也会被拒
（没有 `Referer` 可以退守）。

## 扩展 API：EnvoyExtensionPolicy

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
还是"连不上"（见[坑 43](pitfalls.md)）。

T44/T45 是 **Lua**（T45 还演示了脚本回调另一个服务），T60 是 **Wasm**
（扩展 API 里唯一有沙箱的那种：插件跑在自己的沙箱里，可以用任何能编译
到 Wasm 的语言写）。四种里只剩 **dynamicModule**（运行时加载 `.so`，
例如 Coraza WAF）还没碰 —— 它要往 Envoy 容器里塞 `.so` 并开白名单，比
其它三种重得多。

## 逃生舱：EnvoyPatchPolicy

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

## 证书从外部 SDS 服务器来（enableSDSSecretRef）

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

## Lua 校验级别：控制面先把脚本跑一遍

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
