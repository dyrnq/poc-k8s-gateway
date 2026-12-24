# 文档索引

README 是这个仓库的**目录**（每条用例证明了什么），这里是**细节**（每条用例怎么测的、测出来是什么）。

| 文件 | 讲什么 | 覆盖的用例 |
|---|---|---|
| [routing.md](routing.md) | 路由拓扑、路径改写、L4 的 TCPRoute、下游 PROXY 协议、标准 API 的缺口 | T06–T14、T19–T24、T32、T41、T53、T61–T66、T73–T74、T82、T97–T98、T106–T111 |
| [request.md](request.md) | 客户端侧与后端侧的旋钮、改 Host 与优先级、请求头的有序操作、上游连接 | T24、T30–T31、T39、T52、T54–T55、T83–T95、T104、T119–T120 |
| [gateway.md](gateway.md) | 优雅退出、合网关与合后端、后端的 SNI 与 CORS、标准 API 的 CORS 过滤器、指向 Service 的后端、扩展 API 的覆盖情况 | T03–T05、T17–T18、T26–T27、T29、T35–T36、T42、T50、T68、T96–T105、T129、T135 |
| [traffic.md](traffic.md) | 金丝雀、权重的边界、规则的顺序、负载均衡的算法、响应压缩 | T34、T38、T56–T57、T59、T112、T114–T115、T119、T121、T123 |
| [health.md](health.md) | 主动健康检查、GRPC 健康探针、探针的协议、健康检查日志、被动健康检查与熔断 | T33、T37、T75–T77、T113、T116、T122、T128 |
| [protocols.md](protocols.md) | 前端 TLS、TCP 上的 TLS 终止、HTTP CONNECT 隧道、gRPC 的超时、UDP 的授权、IP 黑白名单、HTTP/3 的通告、HTTP/3 不开的边界 | T15、T25、T43、T51、T71、T117–T118、T124–T127、T132–T133 |
| [extensions.md](extensions.md) | 认证与授权、CSRF、EnvoyExtensionPolicy、EnvoyPatchPolicy、外部 SDS、Lua 校验级别 | T28、T40、T44–T46、T60、T66–T67、T69–T72、T81、T94–T95 |
| [traffic-control.md](traffic-control.md) | 限流与故障注入、全局限流、请求缓冲、过滤器顺序、Overload Manager | T47–T49、T58、T75–T81、T130–T131 |
| [operations.md](operations.md) | 三种后端镜像、k3s ServiceLB、证书与凭据的运行时生成、访问日志与指标、版本固定 | T16–T18、T28、T55、T69–T70、T78 |
| [pitfalls.md](pitfalls.md) | 写这个 POC 时真正踩到的坑（111 条） | 全部 |
| [manifests.md](manifests.md) | 文档 ↔ 清单文件的双向对照：每条用例的对象由哪个 yaml 部署 | 全部 |

## routing.md — 路由：拓扑、路径改写、L4 与 PROXY 协议

- [路由拓扑](routing.md#路由拓扑)
- [路径改写：Spring Cloud Gateway 的五个路径过滤器](routing.md#路径改写spring-cloud-gateway-的五个路径过滤器)
- [L4：TCPRoute](routing.md#l4tcproute)
- [下游 PROXY 协议与请求头处理](routing.md#下游-proxy-协议与请求头处理)
- [标准 API 的缺口：超时、查询参数、cookie 匹配和 UDP](routing.md#标准-api-的缺口超时查询参数cookie-匹配和-udp)

## request.md — 请求：客户端侧与后端侧的旋钮

- [客户端侧的超时、连接上限、斜杠与 scheme](request.md#客户端侧的超时连接上限斜杠与-scheme)
- [后端侧的路由方式、协议、预连接与准入控制](request.md#后端侧的路由方式协议预连接与准入控制)
- [改 Host、按优先级转移、参数化的脚本、影子模式](request.md#改-host按优先级转移参数化的脚本影子模式)
- [上游连接的四件事：协议不归策略管，压缩阈值归 listener 管](request.md#上游连接的四件事协议不归策略管压缩阈值归-listener-管)
- [请求头的有序操作：一个头只能有一个动作，扁平的字段会被丢掉](request.md#请求头的有序操作一个头只能有一个动作扁平的字段会被丢掉)

## gateway.md — 网关：优雅退出、合网关与后端

- [优雅退出、合网关与合后端](gateway.md#优雅退出合网关与合后端)
- [后端的 SNI、CORS 剩下的字段、认证服务没了和按标签挂策略](gateway.md#后端的-snicors-剩下的字段认证服务没了和按标签挂策略)
- [指向 Service 的后端、后端的协议、策略的合并](gateway.md#指向-service-的后端后端的协议策略的合并)
- [网关 API 的元数据：这份配置是从哪个对象来的](gateway.md#网关-api-的元数据这份配置是从哪个对象来的)
- [标准 API 的 CORS 过滤器：路由级的赢过策略级的](gateway.md#标准-api-的-cors-过滤器路由级的赢过策略级的)
- [扩展 API 覆盖情况（gateway.envoyproxy.io/v1alpha1）](gateway.md#扩展-api-覆盖情况gatewayenvoyproxyiov1alpha1)

## traffic.md — 流量：金丝雀、权重、规则顺序与负载均衡

- [金丝雀：定向和放量是两回事](traffic.md#金丝雀定向和放量是两回事)
- [权重的边界：份额是零不是没有份额，而是没有后端](traffic.md#权重的边界份额是零不是没有份额而是没有后端)
- [规则的顺序：排序出来的 vs 写下来的](traffic.md#规则的顺序排序出来的-vs-写下来的)
- [负载均衡的算法：策略写的是"怎么挑"，挑的是"在哪儿挑"](traffic.md#负载均衡的算法策略写的是怎么挑挑的是在哪儿挑)
- [响应压缩：三种算法、q 值、顺序、阈值和 ETag](traffic.md#响应压缩三种算法q-值顺序阈值和-etag)

## health.md — 健康检查：主动、被动与日志

- [主动健康检查：判据、阈值、超时、恢复、探针类型](health.md#主动健康检查判据阈值超时恢复探针类型)
- [第三种探针：GRPC 健康检查](health.md#第三种探针grpc-健康检查)
- [探针的协议和它的连接](health.md#探针的协议和它的连接)
- [健康检查日志：每一次探针一行，还是只有转折那一行](health.md#健康检查日志每一次探针一行还是只有转折那一行)
- [被动健康检查、熔断阈值与重试的细节](health.md#被动健康检查熔断阈值与重试的细节)

## protocols.md — 协议：TLS、CONNECT、gRPC 与 UDP

- [前端 TLS 的版本与密码套件](protocols.md#前端-tls-的版本与密码套件)
- [TCP 上的 TLS 终止：网关解密，还是把密文原样搬过去](protocols.md#tcp-上的-tls-终止网关解密还是把密文原样搬过去)
- [HTTP CONNECT 隧道：网关转发 CONNECT，还是网关终结 CONNECT](protocols.md#http-connect-隧道网关转发-connect还是网关终结-connect)
- [gRPC 的三个超时：请求超时、流的最长时长、空闲超时](protocols.md#grpc-的三个超时请求超时流的最长时长空闲超时)
- [UDP 上的授权：被拒的数据报是"没有回答"，不是 403](protocols.md#udp-上的授权被拒的数据报是没有回答不是-403)
- [客户端 IP 黑白名单：先得知道 Envoy 看到的是谁](protocols.md#客户端-ip-黑白名单先得知道-envoy-看到的是谁)
- [HTTP/3 的通告：alt-svc 头说的是哪个端口](protocols.md#http3-的通告alt-svc-头说的是哪个端口)
- [HTTP/3 不开的五种情形：警告还是拒绝](protocols.md#http3-不开的五种情形警告还是拒绝)

## extensions.md — 扩展 API：EnvoyExtensionPolicy、EnvoyPatchPolicy 与它们之外的

- [认证和授权是两回事](extensions.md#认证和授权是两回事)
- [CSRF：只管改写类请求](extensions.md#csrf只管改写类请求)
- [扩展 API：EnvoyExtensionPolicy](extensions.md#扩展-apienvoyextensionpolicy)
- [逃生舱：EnvoyPatchPolicy](extensions.md#逃生舱envoypatchpolicy)
- [证书从外部 SDS 服务器来（enableSDSSecretRef）](extensions.md#证书从外部-sds-服务器来enablesdssecretref)
- [Lua 校验级别：控制面先把脚本跑一遍](extensions.md#lua-校验级别控制面先把脚本跑一遍)

## traffic-control.md — 流控：限流、缓冲、过滤器顺序与过载

- [流控：限流、熔断、故障注入](traffic-control.md#流控限流熔断故障注入)
- [全局限流：预算得放在 Redis 里](traffic-control.md#全局限流预算得放在-redis-里)
- [全局限流按用户分桶：头的值就是桶的名字](traffic-control.md#全局限流按用户分桶头的值就是桶的名字)
- [请求缓冲：两种模式差在"缓不缓存 body"](traffic-control.md#请求缓冲两种模式差在缓不缓存-body)
- [过滤器顺序：谁先跑，谁说了算](traffic-control.md#过滤器顺序谁先跑谁说了算)
- [Overload Manager 的默认值：连接数、堆的监控和两个动作](traffic-control.md#overload-manager-的默认值连接数堆的监控和两个动作)

## operations.md — 运维：镜像、证书、凭据与版本

- [后端为什么用三种镜像](operations.md#后端为什么用三种镜像)
- [集群外访问依赖 k3s ServiceLB](operations.md#集群外访问依赖-k3s-servicelb)
- [TLS 证书运行时生成](operations.md#tls-证书运行时生成)
- [凭据也是运行时生成](operations.md#凭据也是运行时生成)
- [访问日志与指标](operations.md#访问日志与指标)
- [版本固定](operations.md#版本固定)

## pitfalls.md — 踩过的坑

- [写这个 POC 时真正踩到的坑](pitfalls.md#写这个-poc-时真正踩到的坑) — 全部用例的坑

## manifests.md — 文档与清单文件的双向对照

- [怎么读这一页](manifests.md#怎么读这一页) — 主清单是什么、那 5 条例外、共用的基础设施
- [按用例查](manifests.md#按用例查) — 真源表，134 行，一行一条用例
- [按清单查](manifests.md#按清单查) — 反向表，116 行，一行一个清单文件
