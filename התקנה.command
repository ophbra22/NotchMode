#!/bin/bash
cd "$(dirname "$0")"
xattr -dr com.apple.quarantine . 2>/dev/null || true
./build.sh
echo
read -n 1 -s -r -p "Press any key to close…"
