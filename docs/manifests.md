# 清单对照表：文档 ↔ 部署用的清单文件

[← README](../README.md) · [文档索引](README.md)

134 条用例的对象各由哪个清单文件部署，这一页是全仓库的对照表。**按用例查**那张表是
唯一的真源；[README 的验证矩阵](../README.md#验证矩阵)和各文档文件开头的落点表都是
从它核对出来的，有一条离线单测守着（`tests/unit/test_doc_crossrefs.sh`）。

---

## 怎么读这一页

**主清单** = 这条用例的**对象**由哪个清单文件部署。约定是**文件名前缀 = 用例编号**
（`T61` → `61-rewrite-path.yaml`）。少数几处不成立，单独列出来，不藏着：

| 用例 | 主清单 | 为什么 |
|---|---|---|
| T52 | `51-client-traffic-policy.yaml` | 没有 `52-*.yaml` |
| T82 | `41-dynamic-resolver.yaml` | 没有 `82-*.yaml` |
| T107、T108 | `106-httproute-timeouts.yaml` | 超时那三条共用一份清单 |
| T30 | `30-httproutefilter-direct-response.yaml` | 同前缀的 `30-client.yaml` 是共用的客户端 Pod，不是 T30 的对象 |
| T01、T02 | — | 一个只读节点，一个看 helm 装的控制面，都不碰 `tests/e2e/gateway/manifests/` |

**其它清单** = 这条用例还要用到的共用清单（基础设施、后端镜像）。有 6 个文件从来
不是谁的主清单，只是被别的用例当依赖：

| 清单文件 | 干什么 |
|---|---|
| `00-namespace.yaml` | `eg-poc` 这个 namespace |
| `10-backends.yaml` | 三个 echo 后端（`backend-v1` / `backend-v2` / 慢的那个） |
| `11-tcp-backend.yaml` | TCP 回显后端（2 副本） |
| `12-grpc-backend.yaml` | gRPC 回显后端 |
| `13-tls-backend.yaml` | TLS 后端 |
| `30-client.yaml` | 集群里那个装了 socat 的客户端 Pod |

**主清单是文档里的分组，不是部署单位** —— `tests/e2e/gateway/poc.sh` 的 setup 阶段
是一次 `kubectl apply -f tests/e2e/gateway/manifests/`，116 个文件**全** apply 了。

## 按用例查

真源表。134 行，一行一条用例。

| 用例 | 主清单 | 其它清单 | 用例函数 | 文档 |
|---|---|---|---|---|
| T01 | — | — | `case_cluster_node_ready` | [README](../README.md#验证矩阵) |
| T02 | — | — | `case_controller_ready` | [README](../README.md#验证矩阵) |
| T03 | [`20-gatewayclass.yaml`](../tests/e2e/gateway/manifests/20-gatewayclass.yaml) | `00-namespace.yaml`、`21-envoyproxy.yaml` | `case_gatewayclass_accepted` | [gateway.md](gateway.md) |
| T04 | [`22-gateway.yaml`](../tests/e2e/gateway/manifests/22-gateway.yaml) | `00-namespace.yaml`、`20-gatewayclass.yaml`、`21-envoyproxy.yaml` | `case_gateway_programmed` | [gateway.md](gateway.md) |
| T05 | [`22-gateway.yaml`](../tests/e2e/gateway/manifests/22-gateway.yaml) | `20-gatewayclass.yaml`、`21-envoyproxy.yaml` | `case_envoy_proxy_ready` | [gateway.md](gateway.md) |
| T06 | [`23-httproute.yaml`](../tests/e2e/gateway/manifests/23-httproute.yaml) | `24-httproute-host.yaml` | `case_httproute_accepted` | [routing.md](routing.md) |
| T07 | [`23-httproute.yaml`](../tests/e2e/gateway/manifests/23-httproute.yaml) | `10-backends.yaml` | `case_path_prefix_routing` | [routing.md](routing.md) |
| T08 | [`23-httproute.yaml`](../tests/e2e/gateway/manifests/23-httproute.yaml) | `10-backends.yaml` | `case_header_match_routing` | [routing.md](routing.md) |
| T09 | [`23-httproute.yaml`](../tests/e2e/gateway/manifests/23-httproute.yaml) | `10-backends.yaml` | `case_weighted_traffic_split` | [routing.md](routing.md) |
| T10 | [`24-httproute-host.yaml`](../tests/e2e/gateway/manifests/24-httproute-host.yaml) | `10-backends.yaml` | `case_hostname_routing` | [routing.md](routing.md) |
| T11 | [`23-httproute.yaml`](../tests/e2e/gateway/manifests/23-httproute.yaml) | `10-backends.yaml` | `case_url_rewrite_filter` | [routing.md](routing.md) |
| T12 | [`23-httproute.yaml`](../tests/e2e/gateway/manifests/23-httproute.yaml) | `10-backends.yaml` | `case_header_propagation_to_backend` | [routing.md](routing.md) |
| T13 | [`23-httproute.yaml`](../tests/e2e/gateway/manifests/23-httproute.yaml) | `10-backends.yaml` | `case_request_redirect_filter` | [routing.md](routing.md) |
| T14 | [`23-httproute.yaml`](../tests/e2e/gateway/manifests/23-httproute.yaml) | `10-backends.yaml` | `case_unmatched_path_404` | [routing.md](routing.md) |
| T15 | [`22-gateway.yaml`](../tests/e2e/gateway/manifests/22-gateway.yaml) | `10-backends.yaml`、`23-httproute.yaml` | `case_https_listener` | [protocols.md](protocols.md) |
| T16 | [`22-gateway.yaml`](../tests/e2e/gateway/manifests/22-gateway.yaml) | `21-envoyproxy.yaml`、`23-httproute.yaml` | `case_external_loadbalancer_access` | [operations.md](operations.md) |
| T17 | [`21-envoyproxy.yaml`](../tests/e2e/gateway/manifests/21-envoyproxy.yaml) | `10-backends.yaml`、`22-gateway.yaml`、`23-httproute.yaml` | `case_access_log_emitted` | [gateway.md](gateway.md)、[operations.md](operations.md) |
| T18 | [`21-envoyproxy.yaml`](../tests/e2e/gateway/manifests/21-envoyproxy.yaml) | `22-gateway.yaml` | `case_prometheus_metrics` | [gateway.md](gateway.md)、[operations.md](operations.md) |
| T19 | [`23-httproute.yaml`](../tests/e2e/gateway/manifests/23-httproute.yaml) | `10-backends.yaml` | `case_backend_unavailable_503` | [routing.md](routing.md) |
| T20 | [`23-httproute.yaml`](../tests/e2e/gateway/manifests/23-httproute.yaml) | `10-backends.yaml` | `case_backend_recovery_200` | [routing.md](routing.md) |
| T21 | [`25-tcproute.yaml`](../tests/e2e/gateway/manifests/25-tcproute.yaml) | `11-tcp-backend.yaml`、`30-client.yaml` | `case_tcp_proxy_routing` | [routing.md](routing.md) |
| T22 | [`25-tcproute.yaml`](../tests/e2e/gateway/manifests/25-tcproute.yaml) | `11-tcp-backend.yaml` | `case_tcp_cluster_endpoints` | [routing.md](routing.md) |
| T23 | [`25-tcproute.yaml`](../tests/e2e/gateway/manifests/25-tcproute.yaml) | `11-tcp-backend.yaml`、`22-gateway.yaml` | `case_tcp_external_access` | [routing.md](routing.md) |
| T24 | [`26-grpcroute.yaml`](../tests/e2e/gateway/manifests/26-grpcroute.yaml) | `12-grpc-backend.yaml` | `case_grpc_route` | [routing.md](routing.md)、[request.md](request.md) |
| T25 | [`27-tlsroute.yaml`](../tests/e2e/gateway/manifests/27-tlsroute.yaml) | `13-tls-backend.yaml`、`30-client.yaml` | `case_tls_passthrough` | [protocols.md](protocols.md) |
| T26 | [`21-envoyproxy.yaml`](../tests/e2e/gateway/manifests/21-envoyproxy.yaml) | `22-gateway.yaml`、`23-httproute.yaml`、`30-client.yaml` | `case_rolling_update_no_loss` | [gateway.md](gateway.md) |
| T27 | [`22-gateway.yaml`](../tests/e2e/gateway/manifests/22-gateway.yaml) | `23-httproute.yaml`、`30-client.yaml` | `case_control_plane_restart` | [gateway.md](gateway.md) |
| T28 | [`28-securitypolicy-basic-auth.yaml`](../tests/e2e/gateway/manifests/28-securitypolicy-basic-auth.yaml) | `10-backends.yaml` | `case_basic_auth` | [extensions.md](extensions.md)、[operations.md](operations.md) |
| T29 | [`29-securitypolicy-cors.yaml`](../tests/e2e/gateway/manifests/29-securitypolicy-cors.yaml) | `10-backends.yaml` | `case_cors` | [gateway.md](gateway.md) |
| T30 | [`30-httproutefilter-direct-response.yaml`](../tests/e2e/gateway/manifests/30-httproutefilter-direct-response.yaml) | `10-backends.yaml` | `case_direct_response` | [request.md](request.md) |
| T31 | [`31-httproute-response-headers.yaml`](../tests/e2e/gateway/manifests/31-httproute-response-headers.yaml) | `10-backends.yaml` | `case_response_header_modifier` | [request.md](request.md) |
| T32 | [`32-backendtrafficpolicy-timeout.yaml`](../tests/e2e/gateway/manifests/32-backendtrafficpolicy-timeout.yaml) | — | `case_request_timeout` | [routing.md](routing.md) |
| T33 | [`33-backendtrafficpolicy-retry.yaml`](../tests/e2e/gateway/manifests/33-backendtrafficpolicy-retry.yaml) | — | `case_retry` | [health.md](health.md) |
| T34 | [`34-backendtrafficpolicy-consistent-hash.yaml`](../tests/e2e/gateway/manifests/34-backendtrafficpolicy-consistent-hash.yaml) | — | `case_consistent_hash` | [traffic.md](traffic.md) |
| T35 | [`35-backendtlspolicy.yaml`](../tests/e2e/gateway/manifests/35-backendtlspolicy.yaml) | `13-tls-backend.yaml` | `case_backend_tls_validation` | [gateway.md](gateway.md) |
| T36 | [`36-backend-insecure-skip-verify.yaml`](../tests/e2e/gateway/manifests/36-backend-insecure-skip-verify.yaml) | `13-tls-backend.yaml` | `case_insecure_skip_verify` | [gateway.md](gateway.md) |
| T37 | [`37-failover.yaml`](../tests/e2e/gateway/manifests/37-failover.yaml) | — | `case_failover` | [health.md](health.md) |
| T38 | [`38-consistent-hash-cookie.yaml`](../tests/e2e/gateway/manifests/38-consistent-hash-cookie.yaml) | `34-backendtrafficpolicy-consistent-hash.yaml` | `case_consistent_hash_cookie` | [traffic.md](traffic.md) |
| T39 | [`39-response-override.yaml`](../tests/e2e/gateway/manifests/39-response-override.yaml) | `37-failover.yaml` | `case_response_override` | [request.md](request.md) |
| T40 | [`40-ext-auth.yaml`](../tests/e2e/gateway/manifests/40-ext-auth.yaml) | `10-backends.yaml` | `case_ext_auth` | [extensions.md](extensions.md) |
| T41 | [`41-dynamic-resolver.yaml`](../tests/e2e/gateway/manifests/41-dynamic-resolver.yaml) | `37-failover.yaml` | `case_dynamic_resolver` | [routing.md](routing.md) |
| T42 | [`42-mtls-backend.yaml`](../tests/e2e/gateway/manifests/42-mtls-backend.yaml) | — | `case_mtls_backend` | [gateway.md](gateway.md) |
| T43 | [`43-client-cert-frontend.yaml`](../tests/e2e/gateway/manifests/43-client-cert-frontend.yaml) | `22-gateway.yaml` | `case_client_certificate_validation` | [protocols.md](protocols.md) |
| T44 | [`44-lua-extension.yaml`](../tests/e2e/gateway/manifests/44-lua-extension.yaml) | `10-backends.yaml` | `case_lua_extension` | [extensions.md](extensions.md) |
| T45 | [`45-lua-backend.yaml`](../tests/e2e/gateway/manifests/45-lua-backend.yaml) | `10-backends.yaml` | `case_lua_extension_backend` | [extensions.md](extensions.md) |
| T46 | [`46-extproc.yaml`](../tests/e2e/gateway/manifests/46-extproc.yaml) | `10-backends.yaml` | `case_ext_proc` | [extensions.md](extensions.md) |
| T47 | [`47-rate-limit.yaml`](../tests/e2e/gateway/manifests/47-rate-limit.yaml) | `10-backends.yaml` | `case_rate_limit` | [traffic-control.md](traffic-control.md) |
| T48 | [`48-circuit-breaker.yaml`](../tests/e2e/gateway/manifests/48-circuit-breaker.yaml) | `32-backendtrafficpolicy-timeout.yaml` | `case_circuit_breaker` | [traffic-control.md](traffic-control.md) |
| T49 | [`49-fault-injection.yaml`](../tests/e2e/gateway/manifests/49-fault-injection.yaml) | `10-backends.yaml` | `case_fault_injection` | [traffic-control.md](traffic-control.md) |
| T50 | [`50-shared-namespace.yaml`](../tests/e2e/gateway/manifests/50-shared-namespace.yaml) | — | `case_reference_grant` | [gateway.md](gateway.md) |
| T51 | [`51-client-traffic-policy.yaml`](../tests/e2e/gateway/manifests/51-client-traffic-policy.yaml) | `31-httproute-response-headers.yaml` | `case_client_ip_detection` | [protocols.md](protocols.md) |
| T52 | [`51-client-traffic-policy.yaml`](../tests/e2e/gateway/manifests/51-client-traffic-policy.yaml) | `31-httproute-response-headers.yaml` | `case_path_normalization` | [request.md](request.md) |
| T53 | [`53-proxy-protocol.yaml`](../tests/e2e/gateway/manifests/53-proxy-protocol.yaml) | — | `case_proxy_protocol` | [routing.md](routing.md) |
| T54 | [`54-grpc-json-transcoder.yaml`](../tests/e2e/gateway/manifests/54-grpc-json-transcoder.yaml) | `12-grpc-backend.yaml` | `case_grpc_json_transcoder` | [request.md](request.md) |
| T55 | [`55-credential-injection.yaml`](../tests/e2e/gateway/manifests/55-credential-injection.yaml) | `10-backends.yaml` | `case_credential_injection` | [request.md](request.md)、[operations.md](operations.md) |
| T56 | [`56-request-mirror.yaml`](../tests/e2e/gateway/manifests/56-request-mirror.yaml) | `10-backends.yaml` | `case_request_mirror` | [traffic.md](traffic.md) |
| T57 | [`57-session-persistence.yaml`](../tests/e2e/gateway/manifests/57-session-persistence.yaml) | `34-backendtrafficpolicy-consistent-hash.yaml` | `case_session_persistence` | [traffic.md](traffic.md) |
| T58 | [`58-bandwidth-limit.yaml`](../tests/e2e/gateway/manifests/58-bandwidth-limit.yaml) | `10-backends.yaml` | `case_bandwidth_limit` | [traffic-control.md](traffic-control.md) |
| T59 | [`59-compression.yaml`](../tests/e2e/gateway/manifests/59-compression.yaml) | `10-backends.yaml` | `case_response_compression` | [traffic.md](traffic.md) |
| T60 | [`60-wasm.yaml`](../tests/e2e/gateway/manifests/60-wasm.yaml) | `10-backends.yaml` | `case_wasm_extension` | [extensions.md](extensions.md) |
| T61 | [`61-rewrite-path.yaml`](../tests/e2e/gateway/manifests/61-rewrite-path.yaml) | `10-backends.yaml` | `case_rewrite_path` | [routing.md](routing.md) |
| T62 | [`62-strip-prefix.yaml`](../tests/e2e/gateway/manifests/62-strip-prefix.yaml) | `10-backends.yaml` | `case_strip_prefix` | [routing.md](routing.md) |
| T63 | [`63-prefix-path.yaml`](../tests/e2e/gateway/manifests/63-prefix-path.yaml) | `10-backends.yaml` | `case_prefix_path` | [routing.md](routing.md) |
| T64 | [`64-set-path.yaml`](../tests/e2e/gateway/manifests/64-set-path.yaml) | `10-backends.yaml` | `case_set_path` | [routing.md](routing.md) |
| T65 | [`65-strip-context-path.yaml`](../tests/e2e/gateway/manifests/65-strip-context-path.yaml) | `10-backends.yaml` | `case_strip_context_path` | [routing.md](routing.md) |
| T66 | [`66-envoy-patch-policy.yaml`](../tests/e2e/gateway/manifests/66-envoy-patch-policy.yaml) | `22-gateway.yaml` | `case_envoy_patch_policy` | [routing.md](routing.md)、[extensions.md](extensions.md) |
| T67 | [`67-sds-certificate.yaml`](../tests/e2e/gateway/manifests/67-sds-certificate.yaml) | `30-client.yaml` | `case_sds_certificate` | [extensions.md](extensions.md) |
| T68 | [`68-extproc-failopen.yaml`](../tests/e2e/gateway/manifests/68-extproc-failopen.yaml) | `46-extproc.yaml` | `case_ext_proc_fail_open` | [gateway.md](gateway.md) |
| T69 | [`69-api-key-auth.yaml`](../tests/e2e/gateway/manifests/69-api-key-auth.yaml) | `10-backends.yaml` | `case_api_key_auth` | [extensions.md](extensions.md)、[operations.md](operations.md) |
| T70 | [`70-jwt-auth.yaml`](../tests/e2e/gateway/manifests/70-jwt-auth.yaml) | `10-backends.yaml` | `case_jwt_auth` | [extensions.md](extensions.md)、[operations.md](operations.md) |
| T71 | [`71-securitypolicy-authorization.yaml`](../tests/e2e/gateway/manifests/71-securitypolicy-authorization.yaml) | `10-backends.yaml` | `case_authorization` | [protocols.md](protocols.md)、[extensions.md](extensions.md) |
| T72 | [`72-securitypolicy-csrf.yaml`](../tests/e2e/gateway/manifests/72-securitypolicy-csrf.yaml) | `10-backends.yaml` | `case_csrf` | [extensions.md](extensions.md) |
| T73 | [`73-client-traffic-policy-proxy-protocol.yaml`](../tests/e2e/gateway/manifests/73-client-traffic-policy-proxy-protocol.yaml) | `10-backends.yaml` | `case_proxy_protocol_downstream` | [routing.md](routing.md) |
| T74 | [`74-client-traffic-policy-headers.yaml`](../tests/e2e/gateway/manifests/74-client-traffic-policy-headers.yaml) | `10-backends.yaml`、`23-httproute.yaml` | `case_client_traffic_policy_headers` | [routing.md](routing.md) |
| T75 | [`75-backendtrafficpolicy-passive-health-check.yaml`](../tests/e2e/gateway/manifests/75-backendtrafficpolicy-passive-health-check.yaml) | — | `case_passive_health_check` | [health.md](health.md)、[traffic-control.md](traffic-control.md) |
| T76 | [`76-backendtrafficpolicy-circuit-breaker-thresholds.yaml`](../tests/e2e/gateway/manifests/76-backendtrafficpolicy-circuit-breaker-thresholds.yaml) | — | `case_circuit_breaker_thresholds` | [health.md](health.md)、[traffic-control.md](traffic-control.md) |
| T77 | [`77-backendtrafficpolicy-retry-per-try.yaml`](../tests/e2e/gateway/manifests/77-backendtrafficpolicy-retry-per-try.yaml) | `32-backendtrafficpolicy-timeout.yaml` | `case_retry_per_try` | [health.md](health.md)、[traffic-control.md](traffic-control.md) |
| T78 | [`78-backendtrafficpolicy-global-rate-limit.yaml`](../tests/e2e/gateway/manifests/78-backendtrafficpolicy-global-rate-limit.yaml) | `10-backends.yaml` | `case_global_rate_limit` | [traffic-control.md](traffic-control.md)、[operations.md](operations.md) |
| T79 | [`79-backendtrafficpolicy-request-buffer.yaml`](../tests/e2e/gateway/manifests/79-backendtrafficpolicy-request-buffer.yaml) | `10-backends.yaml` | `case_request_buffer` | [traffic-control.md](traffic-control.md) |
| T80 | [`80-envoyproxy-filter-order.yaml`](../tests/e2e/gateway/manifests/80-envoyproxy-filter-order.yaml) | `21-envoyproxy.yaml`、`22-gateway.yaml` | `case_filter_order` | [traffic-control.md](traffic-control.md) |
| T81 | [`81-envoyproxy-lua-validation.yaml`](../tests/e2e/gateway/manifests/81-envoyproxy-lua-validation.yaml) | `10-backends.yaml` | `case_lua_validation` | [extensions.md](extensions.md)、[traffic-control.md](traffic-control.md) |
| T82 | [`41-dynamic-resolver.yaml`](../tests/e2e/gateway/manifests/41-dynamic-resolver.yaml) | `23-httproute.yaml`、`37-failover.yaml` | `case_dynamic_resolver_loopback_deny` | [routing.md](routing.md) |
| T83 | [`83-client-traffic-policy-timeout.yaml`](../tests/e2e/gateway/manifests/83-client-traffic-policy-timeout.yaml) | — | `case_client_traffic_policy_timeout` | [request.md](request.md) |
| T84 | [`84-client-traffic-policy-connection-limit.yaml`](../tests/e2e/gateway/manifests/84-client-traffic-policy-connection-limit.yaml) | `10-backends.yaml` | `case_client_traffic_policy_connection_limit` | [request.md](request.md) |
| T85 | [`85-client-traffic-policy-merge-slashes.yaml`](../tests/e2e/gateway/manifests/85-client-traffic-policy-merge-slashes.yaml) | `31-httproute-response-headers.yaml` | `case_client_traffic_policy_merge_slashes` | [request.md](request.md) |
| T86 | [`86-client-traffic-policy-scheme.yaml`](../tests/e2e/gateway/manifests/86-client-traffic-policy-scheme.yaml) | `13-tls-backend.yaml` | `case_client_traffic_policy_scheme` | [request.md](request.md) |
| T87 | [`87-client-traffic-policy-xfcc.yaml`](../tests/e2e/gateway/manifests/87-client-traffic-policy-xfcc.yaml) | `10-backends.yaml` | `case_client_traffic_policy_xfcc` | [request.md](request.md) |
| T88 | [`88-backendtrafficpolicy-routing-type.yaml`](../tests/e2e/gateway/manifests/88-backendtrafficpolicy-routing-type.yaml) | — | `case_backend_traffic_policy_routing_type` | [request.md](request.md) |
| T89 | [`89-backendtrafficpolicy-use-client-protocol.yaml`](../tests/e2e/gateway/manifests/89-backendtrafficpolicy-use-client-protocol.yaml) | — | `case_backend_traffic_policy_use_client_protocol` | [request.md](request.md) |
| T90 | [`90-backendtrafficpolicy-preconnect.yaml`](../tests/e2e/gateway/manifests/90-backendtrafficpolicy-preconnect.yaml) | `83-client-traffic-policy-timeout.yaml` | `case_backend_traffic_policy_preconnect` | [request.md](request.md) |
| T91 | [`91-backendtrafficpolicy-admission-control.yaml`](../tests/e2e/gateway/manifests/91-backendtrafficpolicy-admission-control.yaml) | `75-backendtrafficpolicy-passive-health-check.yaml` | `case_backend_traffic_policy_admission_control` | [request.md](request.md) |
| T92 | [`92-httproutefilter-rewrite-hostname.yaml`](../tests/e2e/gateway/manifests/92-httproutefilter-rewrite-hostname.yaml) | `10-backends.yaml` | `case_httproutefilter_rewrite_hostname` | [request.md](request.md) |
| T93 | [`93-httproutefilter-backend-priority.yaml`](../tests/e2e/gateway/manifests/93-httproutefilter-backend-priority.yaml) | — | `case_httproutefilter_backend_priority` | [request.md](request.md) |
| T94 | [`94-envoyextensionpolicy-lua-filter-context.yaml`](../tests/e2e/gateway/manifests/94-envoyextensionpolicy-lua-filter-context.yaml) | `10-backends.yaml` | `case_envoyextensionpolicy_lua_filter_context` | [request.md](request.md)、[extensions.md](extensions.md) |
| T95 | [`95-envoyextensionpolicy-extproc-shadow.yaml`](../tests/e2e/gateway/manifests/95-envoyextensionpolicy-extproc-shadow.yaml) | `46-extproc.yaml` | `case_envoyextensionpolicy_extproc_shadow` | [request.md](request.md)、[extensions.md](extensions.md) |
| T96 | [`96-envoyproxy-shutdown.yaml`](../tests/e2e/gateway/manifests/96-envoyproxy-shutdown.yaml) | — | `case_envoyproxy_shutdown` | [gateway.md](gateway.md) |
| T97 | [`97-envoyproxy-merge-gateways.yaml`](../tests/e2e/gateway/manifests/97-envoyproxy-merge-gateways.yaml) | `10-backends.yaml` | `case_envoyproxy_merge_gateways` | [routing.md](routing.md)、[gateway.md](gateway.md) |
| T98 | [`98-envoyproxy-merge-backends.yaml`](../tests/e2e/gateway/manifests/98-envoyproxy-merge-backends.yaml) | — | `case_envoyproxy_merge_backends` | [routing.md](routing.md)、[gateway.md](gateway.md) |
| T99 | [`99-backend-tls-sni.yaml`](../tests/e2e/gateway/manifests/99-backend-tls-sni.yaml) | — | `case_backend_tls_sni` | [gateway.md](gateway.md) |
| T100 | [`100-securitypolicy-cors-more.yaml`](../tests/e2e/gateway/manifests/100-securitypolicy-cors-more.yaml) | `10-backends.yaml` | `case_cors_more` | [gateway.md](gateway.md) |
| T101 | [`101-securitypolicy-extauth-failopen.yaml`](../tests/e2e/gateway/manifests/101-securitypolicy-extauth-failopen.yaml) | `10-backends.yaml` | `case_ext_auth_fail_open` | [gateway.md](gateway.md) |
| T102 | [`102-policy-target-selectors.yaml`](../tests/e2e/gateway/manifests/102-policy-target-selectors.yaml) | `22-gateway.yaml` | `case_policy_target_selectors` | [gateway.md](gateway.md) |
| T103 | [`103-backend-kubernetes-service.yaml`](../tests/e2e/gateway/manifests/103-backend-kubernetes-service.yaml) | `99-backend-tls-sni.yaml` | `case_backend_kubernetes_service` | [gateway.md](gateway.md) |
| T104 | [`104-backend-app-protocols.yaml`](../tests/e2e/gateway/manifests/104-backend-app-protocols.yaml) | `89-backendtrafficpolicy-use-client-protocol.yaml` | `case_backend_app_protocols` | [request.md](request.md)、[gateway.md](gateway.md) |
| T105 | [`105-securitypolicy-merge-type.yaml`](../tests/e2e/gateway/manifests/105-securitypolicy-merge-type.yaml) | `10-backends.yaml` | `case_securitypolicy_merge_type` | [gateway.md](gateway.md) |
| T106 | [`106-httproute-timeouts.yaml`](../tests/e2e/gateway/manifests/106-httproute-timeouts.yaml) | `32-backendtrafficpolicy-timeout.yaml` | `case_httproute_timeout_request` | [routing.md](routing.md) |
| T107 | [`106-httproute-timeouts.yaml`](../tests/e2e/gateway/manifests/106-httproute-timeouts.yaml) | `32-backendtrafficpolicy-timeout.yaml` | `case_httproute_timeout_backend_request` | [routing.md](routing.md) |
| T108 | [`106-httproute-timeouts.yaml`](../tests/e2e/gateway/manifests/106-httproute-timeouts.yaml) | `32-backendtrafficpolicy-timeout.yaml` | `case_httproute_timeout_priority` | [routing.md](routing.md) |
| T109 | [`109-httproute-query-params.yaml`](../tests/e2e/gateway/manifests/109-httproute-query-params.yaml) | `10-backends.yaml` | `case_httproute_query_param` | [routing.md](routing.md) |
| T110 | [`110-httproutefilter-cookie-match.yaml`](../tests/e2e/gateway/manifests/110-httproutefilter-cookie-match.yaml) | `10-backends.yaml` | `case_httproutefilter_cookie_match` | [routing.md](routing.md) |
| T111 | [`111-udproute.yaml`](../tests/e2e/gateway/manifests/111-udproute.yaml) | `30-client.yaml` | `case_udproute` | [routing.md](routing.md) |
| T112 | [`112-canary-routing.yaml`](../tests/e2e/gateway/manifests/112-canary-routing.yaml) | `10-backends.yaml`、`30-client.yaml` | `case_httproute_canary_routing` | [traffic.md](traffic.md) |
| T113 | [`113-active-health-check.yaml`](../tests/e2e/gateway/manifests/113-active-health-check.yaml) | — | `case_active_health_check` | [health.md](health.md) |
| T114 | [`114-weight-boundaries.yaml`](../tests/e2e/gateway/manifests/114-weight-boundaries.yaml) | — | `case_weight_boundaries` | [traffic.md](traffic.md) |
| T115 | [`115-preserve-route-order.yaml`](../tests/e2e/gateway/manifests/115-preserve-route-order.yaml) | — | `case_preserve_route_order` | [traffic.md](traffic.md) |
| T116 | [`116-active-health-check-grpc.yaml`](../tests/e2e/gateway/manifests/116-active-health-check-grpc.yaml) | — | `case_active_health_check_grpc` | [health.md](health.md) |
| T117 | [`117-udproute-securitypolicy.yaml`](../tests/e2e/gateway/manifests/117-udproute-securitypolicy.yaml) | — | `case_udproute_securitypolicy` | [protocols.md](protocols.md) |
| T118 | [`118-securitypolicy-client-cidr.yaml`](../tests/e2e/gateway/manifests/118-securitypolicy-client-cidr.yaml) | `10-backends.yaml` | `case_securitypolicy_client_cidr` | [protocols.md](protocols.md) |
| T119 | [`119-backendtrafficpolicy-upstream-params.yaml`](../tests/e2e/gateway/manifests/119-backendtrafficpolicy-upstream-params.yaml) | — | `case_backend_traffic_policy_upstream_params` | [request.md](request.md)、[traffic.md](traffic.md) |
| T120 | [`120-clienttrafficpolicy-header-mutations.yaml`](../tests/e2e/gateway/manifests/120-clienttrafficpolicy-header-mutations.yaml) | — | `case_client_traffic_policy_header_mutations` | [request.md](request.md) |
| T121 | [`121-backendtrafficpolicy-load-balancer.yaml`](../tests/e2e/gateway/manifests/121-backendtrafficpolicy-load-balancer.yaml) | — | `case_load_balancer_algorithms` | [traffic.md](traffic.md) |
| T122 | [`122-health-check-protocol-and-connection.yaml`](../tests/e2e/gateway/manifests/122-health-check-protocol-and-connection.yaml) | `89-backendtrafficpolicy-use-client-protocol.yaml` | `case_health_check_protocol_and_connection` | [health.md](health.md) |
| T123 | [`123-response-compression-algorithms.yaml`](../tests/e2e/gateway/manifests/123-response-compression-algorithms.yaml) | — | `case_response_compression_algorithms` | [traffic.md](traffic.md) |
| T124 | [`124-clienttrafficpolicy-tls.yaml`](../tests/e2e/gateway/manifests/124-clienttrafficpolicy-tls.yaml) | `10-backends.yaml` | `case_client_traffic_policy_tls` | [protocols.md](protocols.md) |
| T125 | [`125-tcp-tls-termination.yaml`](../tests/e2e/gateway/manifests/125-tcp-tls-termination.yaml) | — | `case_tcp_tls_termination` | [protocols.md](protocols.md) |
| T126 | [`126-http-connect-tunnel.yaml`](../tests/e2e/gateway/manifests/126-http-connect-tunnel.yaml) | — | `case_http_connect_tunnel` | [protocols.md](protocols.md) |
| T127 | [`127-grpc-timeouts.yaml`](../tests/e2e/gateway/manifests/127-grpc-timeouts.yaml) | — | `case_grpc_timeouts` | [protocols.md](protocols.md) |
| T128 | [`128-health-check-log.yaml`](../tests/e2e/gateway/manifests/128-health-check-log.yaml) | — | `case_health_check_log` | [health.md](health.md) |
| T129 | [`129-gateway-api-metadata.yaml`](../tests/e2e/gateway/manifests/129-gateway-api-metadata.yaml) | `10-backends.yaml` | `case_gateway_api_metadata` | [gateway.md](gateway.md) |
| T130 | [`130-overload-manager-defaults.yaml`](../tests/e2e/gateway/manifests/130-overload-manager-defaults.yaml) | `10-backends.yaml` | `case_overload_manager_defaults` | [traffic-control.md](traffic-control.md) |
| T131 | [`78-backendtrafficpolicy-global-rate-limit.yaml`](../tests/e2e/gateway/manifests/78-backendtrafficpolicy-global-rate-limit.yaml) | `10-backends.yaml` | `case_global_rate_limit_per_user` | [traffic-control.md](traffic-control.md) |
| T132 | [`132-http3-alt-svc.yaml`](../tests/e2e/gateway/manifests/132-http3-alt-svc.yaml) | `10-backends.yaml`、`30-client.yaml` | `case_http3_alt_svc` | [protocols.md](protocols.md) |
| T133 | [`133-http3-off.yaml`](../tests/e2e/gateway/manifests/133-http3-off.yaml) | `10-backends.yaml`、`13-tls-backend.yaml`、`89-backendtrafficpolicy-use-client-protocol.yaml` | `case_http3_off` | [protocols.md](protocols.md) |
| T135 | [`135-cors-filter.yaml`](../tests/e2e/gateway/manifests/135-cors-filter.yaml) | `10-backends.yaml` | `case_cors_standard` | [gateway.md](gateway.md) |

## 按清单查

反向表。116 行，一行一个清单文件 —— 仓库里没有哪个清单文件是不出现在这一页的。

| 清单文件 | 主清单的用例 | 被当依赖的用例数 | 文档 |
|---|---|---|---|
| [`00-namespace.yaml`](../tests/e2e/gateway/manifests/00-namespace.yaml) | — | 2 | — |
| [`10-backends.yaml`](../tests/e2e/gateway/manifests/10-backends.yaml) | — | 60 | — |
| [`11-tcp-backend.yaml`](../tests/e2e/gateway/manifests/11-tcp-backend.yaml) | — | 3 | — |
| [`12-grpc-backend.yaml`](../tests/e2e/gateway/manifests/12-grpc-backend.yaml) | — | 2 | — |
| [`13-tls-backend.yaml`](../tests/e2e/gateway/manifests/13-tls-backend.yaml) | — | 5 | — |
| [`20-gatewayclass.yaml`](../tests/e2e/gateway/manifests/20-gatewayclass.yaml) | T03 | 2 | [gateway.md](gateway.md) |
| [`21-envoyproxy.yaml`](../tests/e2e/gateway/manifests/21-envoyproxy.yaml) | T17、T18、T26 | 5 | [gateway.md](gateway.md)、[operations.md](operations.md) |
| [`22-gateway.yaml`](../tests/e2e/gateway/manifests/22-gateway.yaml) | T04、T05、T15、T16、T27 | 8 | [gateway.md](gateway.md)、[protocols.md](protocols.md)、[operations.md](operations.md) |
| [`23-httproute.yaml`](../tests/e2e/gateway/manifests/23-httproute.yaml) | T06、T07、T08、T09、T11、T12、T13、T14、T19、T20 | 7 | [routing.md](routing.md) |
| [`24-httproute-host.yaml`](../tests/e2e/gateway/manifests/24-httproute-host.yaml) | T10 | 1 | [routing.md](routing.md) |
| [`25-tcproute.yaml`](../tests/e2e/gateway/manifests/25-tcproute.yaml) | T21、T22、T23 | 0 | [routing.md](routing.md) |
| [`26-grpcroute.yaml`](../tests/e2e/gateway/manifests/26-grpcroute.yaml) | T24 | 0 | [routing.md](routing.md)、[request.md](request.md) |
| [`27-tlsroute.yaml`](../tests/e2e/gateway/manifests/27-tlsroute.yaml) | T25 | 0 | [protocols.md](protocols.md) |
| [`28-securitypolicy-basic-auth.yaml`](../tests/e2e/gateway/manifests/28-securitypolicy-basic-auth.yaml) | T28 | 0 | [extensions.md](extensions.md)、[operations.md](operations.md) |
| [`29-securitypolicy-cors.yaml`](../tests/e2e/gateway/manifests/29-securitypolicy-cors.yaml) | T29 | 0 | [gateway.md](gateway.md) |
| [`30-client.yaml`](../tests/e2e/gateway/manifests/30-client.yaml) | — | 8 | — |
| [`30-httproutefilter-direct-response.yaml`](../tests/e2e/gateway/manifests/30-httproutefilter-direct-response.yaml) | T30 | 0 | [request.md](request.md) |
| [`31-httproute-response-headers.yaml`](../tests/e2e/gateway/manifests/31-httproute-response-headers.yaml) | T31 | 3 | [request.md](request.md) |
| [`32-backendtrafficpolicy-timeout.yaml`](../tests/e2e/gateway/manifests/32-backendtrafficpolicy-timeout.yaml) | T32 | 5 | [routing.md](routing.md) |
| [`33-backendtrafficpolicy-retry.yaml`](../tests/e2e/gateway/manifests/33-backendtrafficpolicy-retry.yaml) | T33 | 0 | [health.md](health.md) |
| [`34-backendtrafficpolicy-consistent-hash.yaml`](../tests/e2e/gateway/manifests/34-backendtrafficpolicy-consistent-hash.yaml) | T34 | 2 | [traffic.md](traffic.md) |
| [`35-backendtlspolicy.yaml`](../tests/e2e/gateway/manifests/35-backendtlspolicy.yaml) | T35 | 0 | [gateway.md](gateway.md) |
| [`36-backend-insecure-skip-verify.yaml`](../tests/e2e/gateway/manifests/36-backend-insecure-skip-verify.yaml) | T36 | 0 | [gateway.md](gateway.md) |
| [`37-failover.yaml`](../tests/e2e/gateway/manifests/37-failover.yaml) | T37 | 3 | [health.md](health.md) |
| [`38-consistent-hash-cookie.yaml`](../tests/e2e/gateway/manifests/38-consistent-hash-cookie.yaml) | T38 | 0 | [traffic.md](traffic.md) |
| [`39-response-override.yaml`](../tests/e2e/gateway/manifests/39-response-override.yaml) | T39 | 0 | [request.md](request.md) |
| [`40-ext-auth.yaml`](../tests/e2e/gateway/manifests/40-ext-auth.yaml) | T40 | 0 | [extensions.md](extensions.md) |
| [`41-dynamic-resolver.yaml`](../tests/e2e/gateway/manifests/41-dynamic-resolver.yaml) | T41、T82 | 0 | [routing.md](routing.md) |
| [`42-mtls-backend.yaml`](../tests/e2e/gateway/manifests/42-mtls-backend.yaml) | T42 | 0 | [gateway.md](gateway.md) |
| [`43-client-cert-frontend.yaml`](../tests/e2e/gateway/manifests/43-client-cert-frontend.yaml) | T43 | 0 | [protocols.md](protocols.md) |
| [`44-lua-extension.yaml`](../tests/e2e/gateway/manifests/44-lua-extension.yaml) | T44 | 0 | [extensions.md](extensions.md) |
| [`45-lua-backend.yaml`](../tests/e2e/gateway/manifests/45-lua-backend.yaml) | T45 | 0 | [extensions.md](extensions.md) |
| [`46-extproc.yaml`](../tests/e2e/gateway/manifests/46-extproc.yaml) | T46 | 2 | [extensions.md](extensions.md) |
| [`47-rate-limit.yaml`](../tests/e2e/gateway/manifests/47-rate-limit.yaml) | T47 | 0 | [traffic-control.md](traffic-control.md) |
| [`48-circuit-breaker.yaml`](../tests/e2e/gateway/manifests/48-circuit-breaker.yaml) | T48 | 0 | [traffic-control.md](traffic-control.md) |
| [`49-fault-injection.yaml`](../tests/e2e/gateway/manifests/49-fault-injection.yaml) | T49 | 0 | [traffic-control.md](traffic-control.md) |
| [`50-shared-namespace.yaml`](../tests/e2e/gateway/manifests/50-shared-namespace.yaml) | T50 | 0 | [gateway.md](gateway.md) |
| [`51-client-traffic-policy.yaml`](../tests/e2e/gateway/manifests/51-client-traffic-policy.yaml) | T51、T52 | 0 | [protocols.md](protocols.md)、[request.md](request.md) |
| [`53-proxy-protocol.yaml`](../tests/e2e/gateway/manifests/53-proxy-protocol.yaml) | T53 | 0 | [routing.md](routing.md) |
| [`54-grpc-json-transcoder.yaml`](../tests/e2e/gateway/manifests/54-grpc-json-transcoder.yaml) | T54 | 0 | [request.md](request.md) |
| [`55-credential-injection.yaml`](../tests/e2e/gateway/manifests/55-credential-injection.yaml) | T55 | 0 | [request.md](request.md)、[operations.md](operations.md) |
| [`56-request-mirror.yaml`](../tests/e2e/gateway/manifests/56-request-mirror.yaml) | T56 | 0 | [traffic.md](traffic.md) |
| [`57-session-persistence.yaml`](../tests/e2e/gateway/manifests/57-session-persistence.yaml) | T57 | 0 | [traffic.md](traffic.md) |
| [`58-bandwidth-limit.yaml`](../tests/e2e/gateway/manifests/58-bandwidth-limit.yaml) | T58 | 0 | [traffic-control.md](traffic-control.md) |
| [`59-compression.yaml`](../tests/e2e/gateway/manifests/59-compression.yaml) | T59 | 0 | [traffic.md](traffic.md) |
| [`60-wasm.yaml`](../tests/e2e/gateway/manifests/60-wasm.yaml) | T60 | 0 | [extensions.md](extensions.md) |
| [`61-rewrite-path.yaml`](../tests/e2e/gateway/manifests/61-rewrite-path.yaml) | T61 | 0 | [routing.md](routing.md) |
| [`62-strip-prefix.yaml`](../tests/e2e/gateway/manifests/62-strip-prefix.yaml) | T62 | 0 | [routing.md](routing.md) |
| [`63-prefix-path.yaml`](../tests/e2e/gateway/manifests/63-prefix-path.yaml) | T63 | 0 | [routing.md](routing.md) |
| [`64-set-path.yaml`](../tests/e2e/gateway/manifests/64-set-path.yaml) | T64 | 0 | [routing.md](routing.md) |
| [`65-strip-context-path.yaml`](../tests/e2e/gateway/manifests/65-strip-context-path.yaml) | T65 | 0 | [routing.md](routing.md) |
| [`66-envoy-patch-policy.yaml`](../tests/e2e/gateway/manifests/66-envoy-patch-policy.yaml) | T66 | 0 | [routing.md](routing.md)、[extensions.md](extensions.md) |
| [`67-sds-certificate.yaml`](../tests/e2e/gateway/manifests/67-sds-certificate.yaml) | T67 | 0 | [extensions.md](extensions.md) |
| [`68-extproc-failopen.yaml`](../tests/e2e/gateway/manifests/68-extproc-failopen.yaml) | T68 | 0 | [gateway.md](gateway.md) |
| [`69-api-key-auth.yaml`](../tests/e2e/gateway/manifests/69-api-key-auth.yaml) | T69 | 0 | [extensions.md](extensions.md)、[operations.md](operations.md) |
| [`70-jwt-auth.yaml`](../tests/e2e/gateway/manifests/70-jwt-auth.yaml) | T70 | 0 | [extensions.md](extensions.md)、[operations.md](operations.md) |
| [`71-securitypolicy-authorization.yaml`](../tests/e2e/gateway/manifests/71-securitypolicy-authorization.yaml) | T71 | 0 | [protocols.md](protocols.md)、[extensions.md](extensions.md) |
| [`72-securitypolicy-csrf.yaml`](../tests/e2e/gateway/manifests/72-securitypolicy-csrf.yaml) | T72 | 0 | [extensions.md](extensions.md) |
| [`73-client-traffic-policy-proxy-protocol.yaml`](../tests/e2e/gateway/manifests/73-client-traffic-policy-proxy-protocol.yaml) | T73 | 0 | [routing.md](routing.md) |
| [`74-client-traffic-policy-headers.yaml`](../tests/e2e/gateway/manifests/74-client-traffic-policy-headers.yaml) | T74 | 0 | [routing.md](routing.md) |
| [`75-backendtrafficpolicy-passive-health-check.yaml`](../tests/e2e/gateway/manifests/75-backendtrafficpolicy-passive-health-check.yaml) | T75 | 1 | [health.md](health.md)、[traffic-control.md](traffic-control.md) |
| [`76-backendtrafficpolicy-circuit-breaker-thresholds.yaml`](../tests/e2e/gateway/manifests/76-backendtrafficpolicy-circuit-breaker-thresholds.yaml) | T76 | 0 | [health.md](health.md)、[traffic-control.md](traffic-control.md) |
| [`77-backendtrafficpolicy-retry-per-try.yaml`](../tests/e2e/gateway/manifests/77-backendtrafficpolicy-retry-per-try.yaml) | T77 | 0 | [health.md](health.md)、[traffic-control.md](traffic-control.md) |
| [`78-backendtrafficpolicy-global-rate-limit.yaml`](../tests/e2e/gateway/manifests/78-backendtrafficpolicy-global-rate-limit.yaml) | T78、T131 | 0 | [traffic-control.md](traffic-control.md)、[operations.md](operations.md) |
| [`132-http3-alt-svc.yaml`](../tests/e2e/gateway/manifests/132-http3-alt-svc.yaml) | T132 | 0 | [protocols.md](protocols.md) |
| [`133-http3-off.yaml`](../tests/e2e/gateway/manifests/133-http3-off.yaml) | T133 | 0 | [protocols.md](protocols.md) |
| [`135-cors-filter.yaml`](../tests/e2e/gateway/manifests/135-cors-filter.yaml) | T135 | 0 | [gateway.md](gateway.md) |
| [`79-backendtrafficpolicy-request-buffer.yaml`](../tests/e2e/gateway/manifests/79-backendtrafficpolicy-request-buffer.yaml) | T79 | 0 | [traffic-control.md](traffic-control.md) |
| [`80-envoyproxy-filter-order.yaml`](../tests/e2e/gateway/manifests/80-envoyproxy-filter-order.yaml) | T80 | 0 | [traffic-control.md](traffic-control.md) |
| [`81-envoyproxy-lua-validation.yaml`](../tests/e2e/gateway/manifests/81-envoyproxy-lua-validation.yaml) | T81 | 0 | [extensions.md](extensions.md)、[traffic-control.md](traffic-control.md) |
| [`83-client-traffic-policy-timeout.yaml`](../tests/e2e/gateway/manifests/83-client-traffic-policy-timeout.yaml) | T83 | 1 | [request.md](request.md) |
| [`84-client-traffic-policy-connection-limit.yaml`](../tests/e2e/gateway/manifests/84-client-traffic-policy-connection-limit.yaml) | T84 | 0 | [request.md](request.md) |
| [`85-client-traffic-policy-merge-slashes.yaml`](../tests/e2e/gateway/manifests/85-client-traffic-policy-merge-slashes.yaml) | T85 | 0 | [request.md](request.md) |
| [`86-client-traffic-policy-scheme.yaml`](../tests/e2e/gateway/manifests/86-client-traffic-policy-scheme.yaml) | T86 | 0 | [request.md](request.md) |
| [`87-client-traffic-policy-xfcc.yaml`](../tests/e2e/gateway/manifests/87-client-traffic-policy-xfcc.yaml) | T87 | 0 | [request.md](request.md) |
| [`88-backendtrafficpolicy-routing-type.yaml`](../tests/e2e/gateway/manifests/88-backendtrafficpolicy-routing-type.yaml) | T88 | 0 | [request.md](request.md) |
| [`89-backendtrafficpolicy-use-client-protocol.yaml`](../tests/e2e/gateway/manifests/89-backendtrafficpolicy-use-client-protocol.yaml) | T89 | 3 | [request.md](request.md) |
| [`90-backendtrafficpolicy-preconnect.yaml`](../tests/e2e/gateway/manifests/90-backendtrafficpolicy-preconnect.yaml) | T90 | 0 | [request.md](request.md) |
| [`91-backendtrafficpolicy-admission-control.yaml`](../tests/e2e/gateway/manifests/91-backendtrafficpolicy-admission-control.yaml) | T91 | 0 | [request.md](request.md) |
| [`92-httproutefilter-rewrite-hostname.yaml`](../tests/e2e/gateway/manifests/92-httproutefilter-rewrite-hostname.yaml) | T92 | 0 | [request.md](request.md) |
| [`93-httproutefilter-backend-priority.yaml`](../tests/e2e/gateway/manifests/93-httproutefilter-backend-priority.yaml) | T93 | 0 | [request.md](request.md) |
| [`94-envoyextensionpolicy-lua-filter-context.yaml`](../tests/e2e/gateway/manifests/94-envoyextensionpolicy-lua-filter-context.yaml) | T94 | 0 | [request.md](request.md)、[extensions.md](extensions.md) |
| [`95-envoyextensionpolicy-extproc-shadow.yaml`](../tests/e2e/gateway/manifests/95-envoyextensionpolicy-extproc-shadow.yaml) | T95 | 0 | [request.md](request.md)、[extensions.md](extensions.md) |
| [`96-envoyproxy-shutdown.yaml`](../tests/e2e/gateway/manifests/96-envoyproxy-shutdown.yaml) | T96 | 0 | [gateway.md](gateway.md) |
| [`97-envoyproxy-merge-gateways.yaml`](../tests/e2e/gateway/manifests/97-envoyproxy-merge-gateways.yaml) | T97 | 0 | [routing.md](routing.md)、[gateway.md](gateway.md) |
| [`98-envoyproxy-merge-backends.yaml`](../tests/e2e/gateway/manifests/98-envoyproxy-merge-backends.yaml) | T98 | 0 | [routing.md](routing.md)、[gateway.md](gateway.md) |
| [`99-backend-tls-sni.yaml`](../tests/e2e/gateway/manifests/99-backend-tls-sni.yaml) | T99 | 1 | [gateway.md](gateway.md) |
| [`100-securitypolicy-cors-more.yaml`](../tests/e2e/gateway/manifests/100-securitypolicy-cors-more.yaml) | T100 | 0 | [gateway.md](gateway.md) |
| [`101-securitypolicy-extauth-failopen.yaml`](../tests/e2e/gateway/manifests/101-securitypolicy-extauth-failopen.yaml) | T101 | 0 | [gateway.md](gateway.md) |
| [`102-policy-target-selectors.yaml`](../tests/e2e/gateway/manifests/102-policy-target-selectors.yaml) | T102 | 0 | [gateway.md](gateway.md) |
| [`103-backend-kubernetes-service.yaml`](../tests/e2e/gateway/manifests/103-backend-kubernetes-service.yaml) | T103 | 0 | [gateway.md](gateway.md) |
| [`104-backend-app-protocols.yaml`](../tests/e2e/gateway/manifests/104-backend-app-protocols.yaml) | T104 | 0 | [request.md](request.md)、[gateway.md](gateway.md) |
| [`105-securitypolicy-merge-type.yaml`](../tests/e2e/gateway/manifests/105-securitypolicy-merge-type.yaml) | T105 | 0 | [gateway.md](gateway.md) |
| [`106-httproute-timeouts.yaml`](../tests/e2e/gateway/manifests/106-httproute-timeouts.yaml) | T106、T107、T108 | 0 | [routing.md](routing.md) |
| [`109-httproute-query-params.yaml`](../tests/e2e/gateway/manifests/109-httproute-query-params.yaml) | T109 | 0 | [routing.md](routing.md) |
| [`110-httproutefilter-cookie-match.yaml`](../tests/e2e/gateway/manifests/110-httproutefilter-cookie-match.yaml) | T110 | 0 | [routing.md](routing.md) |
| [`111-udproute.yaml`](../tests/e2e/gateway/manifests/111-udproute.yaml) | T111 | 0 | [routing.md](routing.md) |
| [`112-canary-routing.yaml`](../tests/e2e/gateway/manifests/112-canary-routing.yaml) | T112 | 0 | [traffic.md](traffic.md) |
| [`113-active-health-check.yaml`](../tests/e2e/gateway/manifests/113-active-health-check.yaml) | T113 | 0 | [health.md](health.md) |
| [`114-weight-boundaries.yaml`](../tests/e2e/gateway/manifests/114-weight-boundaries.yaml) | T114 | 0 | [traffic.md](traffic.md) |
| [`115-preserve-route-order.yaml`](../tests/e2e/gateway/manifests/115-preserve-route-order.yaml) | T115 | 0 | [traffic.md](traffic.md) |
| [`116-active-health-check-grpc.yaml`](../tests/e2e/gateway/manifests/116-active-health-check-grpc.yaml) | T116 | 0 | [health.md](health.md) |
| [`117-udproute-securitypolicy.yaml`](../tests/e2e/gateway/manifests/117-udproute-securitypolicy.yaml) | T117 | 0 | [protocols.md](protocols.md) |
| [`118-securitypolicy-client-cidr.yaml`](../tests/e2e/gateway/manifests/118-securitypolicy-client-cidr.yaml) | T118 | 0 | [protocols.md](protocols.md) |
| [`119-backendtrafficpolicy-upstream-params.yaml`](../tests/e2e/gateway/manifests/119-backendtrafficpolicy-upstream-params.yaml) | T119 | 0 | [request.md](request.md)、[traffic.md](traffic.md) |
| [`120-clienttrafficpolicy-header-mutations.yaml`](../tests/e2e/gateway/manifests/120-clienttrafficpolicy-header-mutations.yaml) | T120 | 0 | [request.md](request.md) |
| [`121-backendtrafficpolicy-load-balancer.yaml`](../tests/e2e/gateway/manifests/121-backendtrafficpolicy-load-balancer.yaml) | T121 | 0 | [traffic.md](traffic.md) |
| [`122-health-check-protocol-and-connection.yaml`](../tests/e2e/gateway/manifests/122-health-check-protocol-and-connection.yaml) | T122 | 0 | [health.md](health.md) |
| [`123-response-compression-algorithms.yaml`](../tests/e2e/gateway/manifests/123-response-compression-algorithms.yaml) | T123 | 0 | [traffic.md](traffic.md) |
| [`124-clienttrafficpolicy-tls.yaml`](../tests/e2e/gateway/manifests/124-clienttrafficpolicy-tls.yaml) | T124 | 0 | [protocols.md](protocols.md) |
| [`125-tcp-tls-termination.yaml`](../tests/e2e/gateway/manifests/125-tcp-tls-termination.yaml) | T125 | 0 | [protocols.md](protocols.md) |
| [`126-http-connect-tunnel.yaml`](../tests/e2e/gateway/manifests/126-http-connect-tunnel.yaml) | T126 | 0 | [protocols.md](protocols.md) |
| [`127-grpc-timeouts.yaml`](../tests/e2e/gateway/manifests/127-grpc-timeouts.yaml) | T127 | 0 | [protocols.md](protocols.md) |
| [`128-health-check-log.yaml`](../tests/e2e/gateway/manifests/128-health-check-log.yaml) | T128 | 0 | [health.md](health.md) |
| [`129-gateway-api-metadata.yaml`](../tests/e2e/gateway/manifests/129-gateway-api-metadata.yaml) | T129 | 0 | [gateway.md](gateway.md) |
| [`130-overload-manager-defaults.yaml`](../tests/e2e/gateway/manifests/130-overload-manager-defaults.yaml) | T130 | 0 | [traffic-control.md](traffic-control.md) |

「被当依赖的用例数」是**个数**：比如 `10-backends.yaml` 被 56 条用例当后端用，把
56 个编号堆进一个格子没人看；要把编号列出来，在上面那张真源表里搜这个文件名。

「文档」列是这个清单的对象在哪个文件里被讲 —— 由它的主清单用例的落点推出来的；
被当依赖用的文件（上面那 6 个）本身没有专属用例，这一列是 `—`。
