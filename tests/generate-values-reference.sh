#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
python3 "${ROOT}/tools/generate-values-reference.py" --check
python3 - "${ROOT}" <<'PY'
import importlib.util
import json
import pathlib
import tempfile

root = pathlib.Path(__import__('sys').argv[1])
spec = importlib.util.spec_from_file_location('reference', root / 'tools/generate-values-reference.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
defaults = module.parse_defaults(root / 'values.yaml')
assert defaults['global']['containerSecurityContext']['capabilities']['drop'] == ['ALL']
assert isinstance(defaults['global']['terminationGracePeriodSeconds'], int)

schema = {'type': 'object', 'properties': {
    'explicitNull': {'type': 'object', 'description': 'null'},
    'absent': {'type': 'string', 'description': 'absent'},
    'clearList': {'type': 'array', 'description': 'empty list'},
    'clearMap': {'type': 'object', 'description': 'empty map'},
    'patches': {'type': 'array', 'items': {'type': 'object', 'required': ['target'],
        'properties': {'target': {'type': 'object', 'required': ['kind'],
            'properties': {'kind': {'type': 'string', 'description': 'kind'}}}}}},
    'nested': {'type': 'object', 'properties': {'apiToken': {'type': 'string', 'description': 'secret'}}},
    'global': {'type': 'object', 'properties': {'imagePullSecrets': {'type': 'array', 'description': 'refs'}}},
}}
synthetic = {'explicitNull': None, 'clearList': [], 'clearMap': {},
             'patches': [{'target': {'kind': 'synthetic-kind'}}],
             'nested': {'apiToken': 'SYNTHETIC_SECRET_VALUE'},
             'global': {'imagePullSecrets': [{'name': 'synthetic-registry'}]}}
rendered, _ = module.generate(schema, synthetic)
assert '`explicitNull` | object | null |' in rendered
assert '`absent` | string | — |' in rendered
assert '`clearList` | array | [] |' in rendered
assert '`clearMap` | object | {} |' in rendered
assert '`patches.[].target.kind` | string | "synthetic-kind" | yes |' in rendered
assert '[REDACTED]' in rendered
assert 'SYNTHETIC_SECRET_VALUE' not in rendered
assert 'synthetic-registry' not in rendered

app_schema = {
    'type': 'object',
    'properties': {
        'apps': {
            'type': 'object',
            'additionalProperties': {
                'type': 'object', 'additionalProperties': True,
                'properties': {'replicas': {'type': 'integer', 'description': 'count'}},
            },
        },
    },
}
app_rendered, _ = module.generate(app_schema, {})
assert '`apps.<name>` | object |' in app_rendered
assert '`apps.<name>.replicas` | integer |' in app_rendered

with tempfile.TemporaryDirectory() as directory:
    invalid = pathlib.Path(directory) / 'invalid.yaml'
    invalid.write_text('broken: [unterminated', encoding='utf-8')
    try:
        module.parse_defaults(invalid)
    except module.yaml.YAMLError:
        pass
    else:
        raise AssertionError('malformed YAML must fail closed')
PY
TMP="$(mktemp)"
trap 'rm -f "${TMP}"' EXIT
python3 "${ROOT}/tools/generate-values-reference.py"
cp "${ROOT}/docs/values-schema-reference.md" "${TMP}"
python3 "${ROOT}/tools/generate-values-reference.py"
cmp -s "${TMP}" "${ROOT}/docs/values-schema-reference.md"
python3 "${ROOT}/tools/generate-values-reference.py" --check
echo "deterministic generation: identical across two runs"
