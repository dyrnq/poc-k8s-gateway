# 踩过的坑

[← README](../README.md) · [文档索引](README.md)

写这个 POC 时真正踩到的坑，一条一个。**每一组解析都有对应的离线单测**（`tests/unit/`），跑 CI 时几秒钟就能发现，不用等集群搭好。

---

## 写这个 POC 时真正踩到的坑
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
    连接关了，[被动健康检查、熔断阈值与重试的细节](health.md#被动健康检查熔断阈值与重试的细节)（T76）里排队等连接的那个请求会被放回那条正要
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
102. **`Distinct` 的桶在哪儿，取决于走的是本地还是全局**。`type: Distinct` 的
    选择器把请求头的**值变成桶的名字**（不是拿它跟什么比）：带 `x-poc-user: alice`
    的请求落到 alice 那个桶里，各人有各的预算。**全局**限流里这些桶在 Redis 里，
    所以**跨副本共享**；**本地**限流里它们在**每个代理自己的内存**里（每条规则
    一个上限一万条的 LRU 缓存），所以**每个副本一份**、代理重启就满格。同一个
    选择器，两条路径的语义不一样（T47、T131）。
103. **不带那个头的请求不进任何桶**。`Distinct` 的选择器匹配不上没有这个头的
    请求，它既不被计数也不被限 —— 回 **200**，而且**不占**任何人的预算。桶的
    名字是头的值，没有头就没有名字（T131）。
104. **`alt-svc` 里的 `h3` 有一个 `3`，它不是端口**。头长这样：
    `alt-svc: h3=":8453"; ma=86400`。按 `h3="..."` 整个 token 抓数字的话，
    客户端会拿到**两个**"端口"：一个是**协议名里的 3**，一个是真正的端口。
    断言"没有通告"（一个头都没有）于是**永远失败** —— 而它失败的样子是
    "客户端明明没有通告，却被说有通告"。端口要从冒号**后面**取。
105. **后端通告的端口必须是 Envoy 拨号的那个端口**。Envoy 只认**端口对得上、
    又不带主机名**的通告：Service 后端是 **Pod IP + targetPort**，**不是**
    Service 端口。后端通告 `h3=":443"` 而 Service 把 443 转到 8443 的话，
    这条通告**根本不会被记下来** —— Auto 模式就一直走 TCP，而且**什么警告都
    没有**。
106. **后端自己通告的 `alt-svc` 不会到客户端，但那不是"压根没记"**。Envoy
    Gateway 把它**记下来**（集群里的 `alternate_protocols_cache_options` 就是
    记它的地方）**再摘掉**。只看响应头的话，"摘掉了"和"压根没记"读出来的
    样子是一样的 —— 而这正是要证明的差别。
107. **没有负载均衡策略的路由，默认算法是 `LeastRequest`，不是 `RoundRobin`**。
    想证明"HTTP/3 关掉了、**策略的其余部分照样生效**"，就得拿一条**不是默认值**
    的设置当证人 —— 拿 `LeastRequest` 当证人等于**什么都没证明**：策略写着
    `LeastRequest`，没写策略的路由**也是** `LeastRequest`，两边一样，看不出策略
    有没有到集群里。证人得挑 `Random` 这种**别的**算法。
108. **一条警告里可能有**两个**理由**。h2c 的后端既是**明文**的（没有 TLS），又
    声明了 **HTTP/2** 的 `appProtocol`，于是两条理由**在同一条消息里**，用 `; `
    连着。只查其中一条的断言**漏掉**另一半 —— 而漏掉的那一半正是"这个后端差两样
    东西"的事实。
109. **CEL 规则看的是字段在不在，不是值**。`http3` 和 `useClientProtocol` 冲突的
    那条规则是 `!has(self.http3) || !has(self.useClientProtocol) ||
    !self.useClientProtocol` —— `http3: {}`（**空的**）跟 `http3: {mode: Always}`
    **一样**算数。想"避开"这条规则，唯一的办法是**整个字段不写**。
110. **被盖掉的那份策略一声不吭**。路由上写了标准通道的 `filters[].type: CORS`
    **又**挂了 SecurityPolicy 的 `cors`，赢的是**路由级那份**（不是合并，是**整个
    替换**）—— 而那份 SecurityPolicy 的状态还是 `Accepted=True`，**一条 `Warning`
    都没有**。控制面**不提**自己被盖掉了：想知道自己被盖掉，只能去数据面看那条
    路由的 `typed_per_filter_config["envoy.filters.http.cors"]` 里装的是谁的配置。
    所以用例里**必须有一条对照组**（只有策略、没有路由级过滤器的那条路由）——
    没有它，"策略被扔掉了"和"策略本来就是坏的"分不开。
111. **两种 CORS 写法不是同一个 schema**。标准通道的 `filters[].type: CORS` 里，
    `maxAge` 是**整数**（秒，最小 1，默认 5），SecurityPolicy 的 `cors.maxAge` 是
    **时长**（`"222s"`）；反过来，`allowOriginRegexes` **只有策略有**，标准过滤器
    里是**未知字段**（`strict decoding error: unknown field
    "spec.rules[0].filters[0].cors.allowOriginRegexes"`）。两份配置**互相抄不过
    去**：从策略抄到过滤器，`maxAge` 存不进去；从过滤器抄到策略，正则存不进去。
    标准过滤器要"一批来源"用的是**通配**（`allowOrigins: ["http://*.foo.com"]`，
    主机名里的 `*`），**不是正则**。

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

HTTP/3 通告那条用例（T132）的解析助手归 `tests/unit/test_http3_helpers.sh`
管：**从响应头里取出 `alt-svc` 点的端口**、**这个列表里有没有某个端口**、
以及**某个集群有没有 alt-svc 缓存**。
读错了的话，"这个响应有通告"和"这个响应没有通告"读出来是一样的 —— 而那正是
这一条要证明的差别（网关通告的是自己的端口，后端通告的那个被摘掉了）；更要紧
的是**把协议名 `h3` 里的 `3` 当成端口**：那样"没有通告"的响应会被读成"有一个
端口是 3"，断言"没有通告"于是永远失败。单测里还有**两个通告**的响应（网关
的和后端的），以及**不是 config_dump 的东西** —— 解析助手不能因为输入不是
dump 就整个崩掉。

T133 那条用例的解析助手也归 `tests/unit/test_http3_helpers.sh` 管：**数一个集群里
有多少个 HTTP/3 的设置**（`http3_protocol_options` 和 `alternate_protocols_cache_options`，
两个都算）。
读错了的话，"这个集群的 HTTP/3 关着"和"这个集群开着 HTTP/3"读出来的**数字**是
一样的 —— 而那正是这一条要证明的差别；更要紧的是**忘了按集群的名字筛**：整个
dump 里数出来的是**所有集群的总数**，而"这个集群是 0"和"别的集群是 0"读出来的
样子是一样的。单测里还有**一个带 `auto_config` 但没有 HTTP/3 的集群**（那个 TLS
后端的形状 —— 它有 `auto_config`，只是里面没有 HTTP/3 那一档），以及**不是
config_dump 的东西** —— 解析助手不能因为输入不是 dump 就整个崩掉。

Overload Manager 那条用例（T130）的解析助手归
`tests/unit/test_overload_manager_helpers.sh` 管：**从 config_dump 里取出 overload
manager**、**某个监控的某个字段**（连接数、堆）、**监控和动作的名字**、**动作的
阈值**，以及**某个 listener 是不是 bypass 掉了这个管理器**。
读错了的话，"这个代理有堆的监控"和"这个代理没有"读出来是一样的 —— 而那正是这一条
要证明的差别（两个代理只差一个内存限额）；更要紧的是**把一个代理的结论读成另一个
代理的**：连接数那个数**两个代理都一样**（50000），所以**读错代理也看不出来**。
单测里还有**两份 config_dump**（一份带堆的监控和两个动作，一份不带），以及**不是
config_dump 的东西** —— 解析助手不能因为输入不是 dump 就整个崩掉。

T135 那条用例（标准 API 的 CORS 过滤器）的解析助手归
`tests/unit/test_cors_helpers.sh` 管：**从响应头里取出某一个头的值**，以及
**从 config_dump 里取出某一条路由的 CORS 设置**。
读错了的话，"这条路由的 CORS 是路由级那份"和"这条路由的 CORS 是策略那份"读出来
是一样的 —— 而那正是这一条要证明的差别；更要紧的是**头的名字是另一个头的开头**
（`access-control-allow-origin` 和 `access-control-allow-origin-extra`）：匹配
的时候**不带冒号**，就会把另一个头的值当成答案。单测里还有**CRLF 行尾**（curl
打印响应头就是那样 —— 值末尾的 `\r` 不去掉，**每个**比较都会失败）、**同一个头
出现两次**（取最后一个）、**没有那个头的应答**，以及**不是 config_dump 的东西**
—— 解析助手不能因为输入不是 dump 就整个崩掉。
