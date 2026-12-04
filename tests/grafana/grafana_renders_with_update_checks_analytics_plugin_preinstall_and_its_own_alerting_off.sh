#!/usr/bin/env bash
# Spec: OPS-6. A cluster-free cell: the settings Grafana reads, as the render holds them in the ConfigMap that
# becomes its grafana.ini, switch off update checks, analytics, the preinstall of plugins and Grafana's own alerting.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
render=infrastructure/grafana/rendered.yaml
settings="$(mise exec -- yq --no-doc 'select(.kind == "ConfigMap" and .metadata.name == "grafana") | .data["grafana.ini"]' "$render")"
[ -n "$settings" ] || fail "$render holds no grafana.ini"
INI="$settings" python3 -I -c '
import configparser, os, sys
ini = configparser.ConfigParser()
ini.read_string(os.environ["INI"])
off = [("analytics", "check_for_updates"), ("analytics", "check_for_plugin_updates"), ("analytics", "reporting_enabled"),
       ("plugins", "preinstall_disabled"), ("unified_alerting", "enabled")]
# preinstall_disabled turns the preinstall off when true; every other setting turns its feature off when false.
wrong = [f"{s}.{k}" for s, k in off if ini.get(s, k, fallback=None) != ("true" if k == "preinstall_disabled" else "false")]
sys.exit("not off in the render: " + ", ".join(wrong) if wrong else 0)
' || fail "Grafana's rendered settings leave a feature on"
echo "Grafana's rendered settings switch off update checks, analytics, plugin preinstall and unified alerting"
