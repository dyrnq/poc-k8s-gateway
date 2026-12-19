#!/usr/bin/env bash
#
# tests/unit/test_tls_params_helpers.sh
#
# Offline unit test for the helpers of the TLS parameters case:
#
#   tls_listener_params — the TLS versions and the cipher suites of a
#                         listener, as Envoy has them
#
# The helper reads the transport socket of a listener. Read it wrong
# and the case measures the wrong object: the version range of one
# listener read as the range of another one, or the cipher list of the
# whole proxy read as the list of a single listener — and the case
# still passes.
#
#   bash tests/unit/test_tls_params_helpers.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# shellcheck source=../e2e/gateway/poc.sh
. "${REPO_ROOT}/tests/e2e/gateway/poc.sh"

fail=0
check() {
    local what="$1" expected="$2" actual="$3"
    if [ "${expected}" = "${actual}" ]; then
        echo "  ok   ${what}"
    else
        echo "  FAIL ${what}: expected '${expected}', got '${actual}'"
        fail=$((fail + 1))
    fi
}

# A cut down config dump: the shape of the transport socket of a TLS
# listener, copied from a real one — plus a listener without TLS and
# a listener with a cipher list of its own.
#
# The `default` listener has **no** `tls_params` at all: that is what
# a listener without a ClientTrafficPolicy looks like. The range of
# the versions is only written into the configuration when a policy
# touches the listener.
DUMP="$(cat <<'DUMP'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.ListenersConfigDump",
      "dynamic_listeners": [
        {
          "name": "eg-poc/eg-poc-tls/default",
          "active_state": {
            "listener": {
              "filter_chains": [
                {
                  "name": "eg-poc/eg-poc-tls/default",
                  "transport_socket": {
                    "name": "envoy.transport_sockets.tls",
                    "typed_config": {
                      "@type": "type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.DownstreamTlsContext",
                      "common_tls_context": {
                        "alpn_protocols": ["h2", "http/1.1"],
                        "tls_certificate_sds_secret_configs": [
                          {"name": "eg-poc/eg-poc-tls", "sds_config": {"ads": {}, "resource_api_version": "V3"}}
                        ]
                      }
                    }
                  }
                }
              ]
            }
          }
        },
        {
          "name": "eg-poc/eg-poc-tls/tls13",
          "active_state": {
            "listener": {
              "filter_chains": [
                {
                  "name": "eg-poc/eg-poc-tls/tls13",
                  "transport_socket": {
                    "name": "envoy.transport_sockets.tls",
                    "typed_config": {
                      "@type": "type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.DownstreamTlsContext",
                      "common_tls_context": {
                        "tls_params": {
                          "tls_minimum_protocol_version": "TLSv1_3",
                          "tls_maximum_protocol_version": "TLSv1_3"
                        }
                      }
                    }
                  }
                }
              ]
            }
          }
        },
        {
          "name": "eg-poc/eg-poc-tls/tls12",
          "active_state": {
            "listener": {
              "filter_chains": [
                {
                  "name": "eg-poc/eg-poc-tls/tls12",
                  "transport_socket": {
                    "name": "envoy.transport_sockets.tls",
                    "typed_config": {
                      "@type": "type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.DownstreamTlsContext",
                      "common_tls_context": {
                        "tls_params": {
                          "tls_minimum_protocol_version": "TLSv1_2",
                          "tls_maximum_protocol_version": "TLSv1_3",
                          "cipher_suites": ["ECDHE-RSA-AES128-GCM-SHA256"]
                        }
                      }
                    }
                  }
                }
              ]
            }
          }
        },
        {
          "name": "eg-poc/eg-poc-tls/legacy",
          "active_state": {
            "listener": {
              "filter_chains": [
                {
                  "name": "eg-poc/eg-poc-tls/legacy",
                  "transport_socket": {
                    "name": "envoy.transport_sockets.tls",
                    "typed_config": {
                      "@type": "type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.DownstreamTlsContext",
                      "common_tls_context": {
                        "tls_params": {
                          "tls_minimum_protocol_version": "TLSv1_2",
                          "tls_maximum_protocol_version": "TLSv1_3",
                          "tls_cipher_suites": ["ECDHE-RSA-AES256-GCM-SHA384"]
                        }
                      }
                    }
                  }
                }
              ]
            }
          }
        },
        {
          "name": "eg-poc/eg-poc-tls/http",
          "active_state": {
            "listener": {
              "filter_chains": [
                {
                  "name": "eg-poc/eg-poc-tls/http",
                  "filters": [
                    {"name": "envoy.filters.network.http_connection_manager", "typed_config": {}}
                  ]
                }
              ]
            }
          }
        }
      ]
    }
  ]
}
DUMP
)"

echo "== the TLS parameters of a listener =="
check "the listener without a policy is there" "true" \
    "$(tls_listener_params "${DUMP}" "default" | jq -r '.found')"
check "the minimum version of the listener without a policy" "" \
    "$(tls_listener_params "${DUMP}" "default" | jq -r '.min')"
check "the maximum version of the listener without a policy" "" \
    "$(tls_listener_params "${DUMP}" "default" | jq -r '.max')"
check "the cipher list of the listener without a policy" "" \
    "$(tls_listener_params "${DUMP}" "default" | jq -r '.ciphers | join(",")')"
check "the minimum version of the listener with minVersion 1.3" "TLSv1_3" \
    "$(tls_listener_params "${DUMP}" "tls13" | jq -r '.min')"
check "the maximum version of the listener with minVersion 1.3" "TLSv1_3" \
    "$(tls_listener_params "${DUMP}" "tls13" | jq -r '.max')"
check "the cipher list of the listener with one" "ECDHE-RSA-AES128-GCM-SHA256" \
    "$(tls_listener_params "${DUMP}" "tls12" | jq -r '.ciphers | join(",")')"
check "the minimum version of the listener with a cipher list" "TLSv1_2" \
    "$(tls_listener_params "${DUMP}" "tls12" | jq -r '.min')"
check "the cipher list of the listener with the old field name" "ECDHE-RSA-AES256-GCM-SHA384" \
    "$(tls_listener_params "${DUMP}" "legacy" | jq -r '.ciphers | join(",")')"

echo "== the listeners without TLS =="
check "a listener without a transport socket" "false" \
    "$(tls_listener_params "${DUMP}" "http" | jq -r '.found')"
check "a listener that is not there" "false" \
    "$(tls_listener_params "${DUMP}" "nothing" | jq -r '.found')"
check "a dump without a listener configuration" "false" \
    "$(tls_listener_params '{"configs":[{"@type":"type.googleapis.com/envoy.admin.v3.RoutesConfigDump"}]}' "default" | jq -r '.found')"
check "a dump that is not a dump" "false" \
    "$(tls_listener_params 'not json at all' "default" | jq -r '.found')"

echo
if [ "${fail}" -eq 0 ]; then
    echo "tls parameters helpers: ALL TESTS PASSED"
else
    echo "tls parameters helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
