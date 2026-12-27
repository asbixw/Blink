#!/bin/sh
cd "$(dirname "$0")" && swift run BlinkTests 2>&1 | grep -E 'error:|FAIL|ok  |passed|rror: ' | cut -c1-260
