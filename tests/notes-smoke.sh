#!/usr/bin/env bash
# NOTES.txt smoke test: verify rendered notes content for various scenarios
# Validates: merged apps+compose, actual names/namespace, services/routes, next steps,
# configured route hostnames, internal Service DNS, runbooks, PVC caveat,
# no secret values, empty case, bounded output.
#
# Since `helm template` doesn't render NOTES.txt (it's a special Helm file shown
# only on install/upgrade), this test uses `helm lint` to verify the template
# renders without errors for each scenario, plus static content checks.
#
# Usage:
#   ./tests/notes-smoke.sh                    # run all scenarios
#   ./tests/notes-smoke.sh <scenario>         # run specific scenario by name
#
# Exit codes:
#   0 = all checks passed
#   1 = any check failed
set -euo pipefail

CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TESTS_DIR="${CHART_DIR}/tests"
OUT_DIR="${TESTS_DIR}/.out/notes"
mkdir -p "${OUT_DIR}"

# Scenario definitions: name -> values file (relative to CHART_DIR)
# Use "none" as sentinel for empty scenario (no values file)
declare -A SCENARIOS=(
    ["full-stack"]="examples/full-stack/values.yaml"
    ["compose"]="examples/compose/values.yaml"
    ["gateway-api"]="examples/gateway-api/values.yaml"
    ["minimal"]="examples/minimal/values.yaml"
    ["empty"]="none"
)

RELEASE_NAME="notes-smoke"
NAMESPACE="notes-smoke-ns"

lint_scenario() {
    local values_file="$1"
    local args=()
    if [ "${values_file}" != "none" ] && [ -n "${values_file}" ]; then
        args+=(-f "${CHART_DIR}/${values_file}")
    fi
    helm lint "${CHART_DIR}" "${args[@]}" > "${OUT_DIR}/lint.log" 2>&1
}

check_static_content() {
    local scenario="$1"
    local notes_file="${CHART_DIR}/templates/NOTES.txt"
    local errors=0

    echo "==> Static content checks for scenario: ${scenario}"

    # Check file exists and is not empty
    if [ ! -s "${notes_file}" ]; then
        echo "  FAIL: NOTES.txt file is empty or missing"
        return 1
    fi

    local lines
    lines=$(wc -l < "${notes_file}" | tr -d ' ')
    echo "  NOTES.txt lines: ${lines}"

    # Check for required template elements - some are fixed strings, some are regex patterns
    local fixed_elements=(
        "uchart.allApps"           # Merged apps + compose
        "uchart.namespace"         # Actual namespace
        "Release:"                 # Release name
        "Namespace:"               # Namespace
        "Applications (merged"     # Apps section header
        "No applications defined"  # Empty case
        "Service (auto)"           # Auto service
        "Gateway API Routes:"      # Routes section
        "ConfigMaps:"              # ConfigMaps section
        "PVCs:"                    # PVCs section
        "svc.cluster.local"        # Internal Service DNS
        "Configured hostname(s):"  # Configured route hostname, not reachability proof
        "docs/troubleshooting.md"   # Troubleshooting runbook
        "docs/storage.md"          # Storage runbook
        "rollback does not restore persistent data" # PVC recovery caveat
        "Autoscaling:"             # Autoscaling
        "NetworkPolicy:"           # NetworkPolicy
        "Root shared services:"    # Root services
        "ExternalSecrets:"         # ExternalSecrets count
        "SealedSecrets:"           # SealedSecrets count
        "Next steps:"              # Next steps section
        "Documentation: https://github.com/tldr-devops/universal-helm-chart"
    )

    for elem in "${fixed_elements[@]}"; do
        if grep -qF "${elem}" "${notes_file}"; then
            echo "  OK: found '${elem}'"
        else
            echo "  FAIL: missing '${elem}'"
            errors=$((errors + 1))
        fi
    done

    # Route hostnames must be described as configured, without claiming that
    # DNS, reachability, or TLS have been verified.
    if grep -qF "not evidence of DNS resolution, reachability, or TLS validity" "${notes_file}"; then
        echo "  OK: route hostnames are explicitly not presented as verified"
    else
        echo "  FAIL: configured hostname disclaimer missing"
        errors=$((errors + 1))
    fi

    # Regex patterns
    local regex_elements=(
        "kubectl.*get pods"        # Workload verification
        "kubectl.*get svc"         # Service verification
    )

    for elem in "${regex_elements[@]}"; do
        if grep -qE "${elem}" "${notes_file}"; then
            echo "  OK: found regex '${elem}'"
        else
            echo "  FAIL: missing regex '${elem}'"
            errors=$((errors + 1))
        fi
    done

    # Check for bounded output markers
    if grep -q "more apps not shown" "${notes_file}"; then
        echo "  OK: app truncation marker present"
    else
        echo "  FAIL: app truncation marker missing"
        errors=$((errors + 1))
    fi

    if grep -q "more ports not shown" "${notes_file}"; then
        echo "  OK: port truncation marker present"
    else
        echo "  FAIL: port truncation marker missing"
        errors=$((errors + 1))
    fi

    if grep -q "more services not shown" "${notes_file}"; then
        echo "  OK: service truncation marker present"
    else
        echo "  FAIL: service truncation marker missing"
        errors=$((errors + 1))
    fi

    if grep -q "more routes not shown" "${notes_file}"; then
        echo "  OK: route truncation marker present"
    else
        echo "  FAIL: route truncation marker missing"
        errors=$((errors + 1))
    fi

    if grep -q "more ConfigMaps not shown" "${notes_file}"; then
        echo "  OK: ConfigMap truncation marker present"
    else
        echo "  FAIL: ConfigMap truncation marker missing"
        errors=$((errors + 1))
    fi

    if grep -q "more PVCs not shown" "${notes_file}"; then
        echo "  OK: PVC truncation marker present"
    else
        echo "  FAIL: PVC truncation marker missing"
        errors=$((errors + 1))
    fi

    # No secret VALUES check - template should only show counts, not values
    if grep -E "(password|secret|token|key).*:" "${notes_file}" | grep -vE "(Secrets:|ExternalSecrets:|SealedSecrets:|ConfigMaps:|PVCs:)" | grep -q .; then
        echo "  FAIL: potential secret values exposed in template (found key:value patterns)"
        grep -E "(password|secret|token|key).*:" "${notes_file}" | grep -vE "(Secrets:|ExternalSecrets:|SealedSecrets:|ConfigMaps:|PVCs:)"
        errors=$((errors + 1))
    else
        echo "  OK: no secret values exposed in template (only summary counts)"
    fi

    # Check for compose example guidance
    if grep -q "compose:" "${notes_file}" && grep -q "nginx:1.27" "${notes_file}"; then
        echo "  OK: compose example guidance present"
    else
        echo "  FAIL: compose example guidance missing"
        errors=$((errors + 1))
    fi

    # Check for apps example guidance
    if grep -q "apps:" "${notes_file}" && grep -q "image: ghcr.io/example/api:1.0" "${notes_file}"; then
        echo "  OK: apps example guidance present"
    else
        echo "  FAIL: apps example guidance missing"
        errors=$((errors + 1))
    fi

    # Check helper usage - should reuse uchart helpers
    local helper_refs=(
        "uchart.resourceName"
        "uchart.allApps"
        "uchart.namespace"
    )
    for helper in "${helper_refs[@]}"; do
        if grep -q "${helper}" "${notes_file}"; then
            echo "  OK: uses helper '${helper}'"
        else
            echo "  FAIL: missing helper '${helper}'"
            errors=$((errors + 1))
        fi
    done

    if [ "${errors}" -eq 0 ]; then
        echo "  PASS: static content checks for ${scenario}"
        return 0
    else
        echo "  FAIL: static content checks for ${scenario} (${errors} errors)"
        return 1
    fi
}

check_lint() {
    local scenario="$1"
    local values_file="${SCENARIOS[${scenario}]}"

    echo "==> Lint check for scenario: ${scenario}"
    local args=()
    if [ "${values_file}" != "none" ] && [ -n "${values_file}" ]; then
        args+=(-f "${CHART_DIR}/${values_file}")
    fi

    if helm lint "${CHART_DIR}" "${args[@]}" > "${OUT_DIR}/${scenario}.lint.log" 2>&1; then
        echo "  PASS: lint for ${scenario}"
        return 0
    else
        echo "  FAIL: lint for ${scenario}"
        cat "${OUT_DIR}/${scenario}.lint.log"
        return 1
    fi
}

check_template_render() {
    local scenario="$1"
    local values_file="${SCENARIOS[${scenario}]}"

    echo "==> Template render check for scenario: ${scenario}"
    local args=()
    if [ "${values_file}" != "none" ] && [ -n "${values_file}" ]; then
        args+=(-f "${CHART_DIR}/${values_file}")
    fi

    # Render full chart to verify no template errors
    if helm template "${RELEASE_NAME}" "${CHART_DIR}" "${args[@]}" --namespace "${NAMESPACE}" > "${OUT_DIR}/${scenario}.yaml" 2>&1; then
        local doc_count
        doc_count=$(grep -c "^---" "${OUT_DIR}/${scenario}.yaml" || echo "0")
        echo "  OK: template renders (${doc_count} documents)"
        return 0
    else
        echo "  FAIL: template render failed"
        cat "${OUT_DIR}/${scenario}.yaml"
        return 1
    fi
}

main() {
    local scenarios_to_run=()

    if [ $# -eq 0 ]; then
        # Run all scenarios
        for s in "${!SCENARIOS[@]}"; do
            scenarios_to_run+=("${s}")
        done
    else
        scenarios_to_run=("$@")
    fi

    local failed=0
    local passed=0

    for scenario in "${scenarios_to_run[@]}"; do
        if [ -z "${SCENARIOS[${scenario}]:-}" ]; then
            echo "Unknown scenario: ${scenario}"
            echo "Available: ${!SCENARIOS[@]}"
            exit 2
        fi

        echo "=== Scenario: ${scenario} ==="

        if check_lint "${scenario}" && check_template_render "${scenario}" && check_static_content "${scenario}"; then
            passed=$((passed + 1))
        else
            failed=$((failed + 1))
        fi
        echo
    done

    echo "=== Summary ==="
    echo "Passed: ${passed}"
    echo "Failed: ${failed}"

    if [ "${failed}" -gt 0 ]; then
        exit 1
    fi
}

main "$@"
