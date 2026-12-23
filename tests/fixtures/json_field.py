#!/usr/bin/env python3
# Prints one top-level field of the JSON object on stdin (tests): json_field.py NAME
import json, sys
try:
    v = json.load(sys.stdin).get(sys.argv[1])
except Exception:
    v = None
print(json.dumps(v) if isinstance(v, (bool, dict, list)) or v is None else v)
