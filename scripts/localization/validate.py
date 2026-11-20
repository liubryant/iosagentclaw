#!/usr/bin/env python3
"""Validate complete UI catalogs and interpolation parity without contacting a service."""
import json
import pathlib
import re

root = pathlib.Path(__file__).resolve().parents[2]
locales = {'zh-Hans', 'en', 'ja', 'de', 'fr', 'es', 'zh-Hant-HK', 'ko', 'ar'}
errors = []
for path in (root / 'agentClaw/Localization').glob('*.xcstrings'):
    catalog = json.loads(path.read_text())
    for key, entry in catalog['strings'].items():
        values = entry.get('localizations', {})
        if set(values) != locales:
            errors.append(f'{path.name}: {key}: missing {locales - set(values)}')
        source = values['zh-Hans']['stringUnit']['value']
        placeholders = sorted(re.findall(r'\{\d+\}', source))
        for locale, unit in values.items():
            value = unit['stringUnit']['value']
            if not value.strip() or sorted(re.findall(r'\{\d+\}', value)) != placeholders:
                errors.append(f'{path.name}: {locale}: invalid placeholders/empty value: {key}')
    print(f'{path.name}: {len(catalog["strings"])} keys')
# Check call-site keys too, including Swift interpolation containing nested string literals.
def swift_literal(source, start):
    index = start + 1
    key = ""
    argument_count = 0
    while index < len(source):
        character = source[index]
        if character == '"':
            return index + 1, key
        if source[index:index + 2] == "\\(":
            index += 2
            depth = 1
            while depth:
                if source[index] == '"':
                    index, _ = swift_literal(source, index)
                    continue
                if source[index] == "(":
                    depth += 1
                elif source[index] == ")":
                    depth -= 1
                index += 1
            key += "{" + str(argument_count) + "}"
            argument_count += 1
        elif character == "\\":
            key += {"n": "\n", "r": "\r", "t": "\t"}.get(source[index + 1], source[index + 1])
            index += 2
        else:
            key += character
            index += 1
    raise ValueError("Unterminated Swift string")

catalog_keys = set(json.loads((root / 'agentClaw/Localization/Localizable.xcstrings').read_text())['strings'])
call_count = 0
for folder in ['agentClaw', 'AgentClawWidgets']:
    for path in (root / folder).rglob('*.swift'):
        source = path.read_text()
        for match in re.finditer(r'L10n\.text\(\s*"', source):
            _, key = swift_literal(source, match.end() - 1)
            call_count += 1
            if key not in catalog_keys:
                errors.append(f'{path.relative_to(root)}: missing key: {key}')
print(f'Checked {call_count} localized UI call sites.')

if errors:
    raise SystemExit('\n'.join(errors[:40]) + f'\n{len(errors)} errors')
print('All nine locales have complete strings and matching placeholders.')
